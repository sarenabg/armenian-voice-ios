import AVFoundation
import SwiftUI
import UIKit

/// Stamps PCM with its position in the current dictation and forwards it.
/// Audio that arrives while no dictation is active is dropped immediately.
private final class AudioGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: AsyncStream<PCMAudioChunk>.Continuation?
    private var position: TimeInterval = 0

    func open() -> AsyncStream<PCMAudioChunk> {
        let (stream, continuation) = AsyncStream.makeStream(of: PCMAudioChunk.self)
        lock.lock()
        self.continuation?.finish()
        self.continuation = continuation
        position = 0
        lock.unlock()
        return stream
    }

    func close() {
        lock.lock()
        continuation?.finish()
        continuation = nil
        lock.unlock()
    }

    func push(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        guard let continuation else { return }
        let chunk = PCMAudioChunk(startTime: position, data: data)
        position = chunk.endTime
        continuation.yield(chunk)
    }
}

/// Owns the microphone session and runs dictation on behalf of the keyboard.
@MainActor
final class DictationHost: ObservableObject {
    @Published private(set) var state = DictationHostState()
    @Published private(set) var keyboardStatus: KeyboardStatus?
    @Published private(set) var microphonePermission = AVAudioApplication.shared.recordPermission
    @Published private(set) var lastAudioError: String?
    /// True after the keyboard opened the app to turn on voice mode.
    @Published var showsSessionReturn = false
    /// The keyboard could not record by itself, so it asked the user to turn on voice mode here.
    @Published private(set) var keyboardNeedsVoiceMode = false

    /// The mic turns off after this long without a dictation.
    private let idleTimeout: TimeInterval = 5 * 60
    /// Stops in time for the final text to arrive inside Gemini's 10-minute session cap.
    private let maxDictationSeconds: TimeInterval = GeminiSpeechProvider.maxSessionSeconds - 30
    /// Long enough for the primary to time out and the fallback to replay the speech.
    private let finalizeSeconds: TimeInterval = 15

    private let channel = SharedChannel()
    private let audio: AudioSource = AudioSourceFactory.make()
    private let gate = AudioGate()
    private var observations: [DarwinObservation] = []
    private var heartbeatTimer: Timer?
    private var dictationTask: Task<Void, Never>?
    private var finalizeTimeout: Task<Void, Never>?
    private var durationLimit: Task<Void, Never>?
    private var didRejectFinal = false
    private var lastHandledCommandID: UUID?
    private var lastActivity = Date()
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var passRefresh: Task<Void, Never>?

    init() {
        let gate = self.gate
        audio.onPCM = { gate.push($0) }
        audio.onInterrupted = { [weak self] in
            Task { @MainActor in self?.handleInterruption() }
        }

        observations.append(DarwinNotifier.shared.observe(AppIdentifiers.commandNotification) { [weak self] in
            MainActor.assumeIsolated { self?.processPendingCommand() }
        })
        observations.append(DarwinNotifier.shared.observe(AppIdentifiers.keyboardStatusNotification) { [weak self] in
            MainActor.assumeIsolated { self?.refreshKeyboardStatus() }
        })

        // Never inherit a stale "live" state from a previous run.
        if let saved = channel?.read(DictationHostState.self, from: .hostState) {
            state.revision = saved.revision
        }
        publish()
        refreshKeyboardStatus()
    }

    var isSessionLive: Bool { state.isSessionLive }

    // MARK: - Session

    func refreshKeyboardStatus() {
        keyboardStatus = channel?.read(KeyboardStatus.self, from: .keyboardStatus)
        microphonePermission = AVAudioApplication.shared.recordPermission
        // With a missing pass, opening the app is the whole fix, so no extra step is shown.
        keyboardNeedsVoiceMode = !state.isSessionLive
            && KeyboardSpeechBackend.shared?.isReady == true
            && channel?.read(DictationOpenRequest.self, from: .openRequest)?.isRecent() == true
    }

    /// Stops voice input at once. Typing keeps working.
    func withdrawVoiceConsent() {
        VoiceConsent.revoke()
        endSession()
        keyboardNeedsVoiceMode = false
    }

    func requestMicrophonePermission() async -> Bool {
        let granted = await AVAudioApplication.requestRecordPermission()
        microphonePermission = AVAudioApplication.shared.recordPermission
        return granted
    }

    /// Keeps the keyboard able to dictate by itself, without coming back to the app.
    func refreshKeyboardPass() {
        #if !targetEnvironment(simulator)
        SpeechDiagnostics.recent().suffix(45).forEach { logSpeech("recent: \($0)") }
        guard passRefresh == nil else { return }
        guard let backend = SpeechBackend.shared, let keyboard = KeyboardSpeechBackend.shared else {
            logSpeech("backend unavailable, appAttest=\(SystemAppAttestDevice().isSupported)")
            return
        }
        if let current = keyboard.passes.load(), !current.needsRefresh() {
            logSpeech("keyboard pass is current")
            return
        }
        passRefresh = Task { [weak self] in
            do {
                keyboard.passes.save(try await backend.tokens.keyboardPass())
                self?.logSpeech("keyboard pass renewed")
            } catch {
                self?.logSpeech("keyboard pass failed: \(error)")
            }
            self?.passRefresh = nil
        }
        #endif
    }

    private func logSpeech(_ message: String) {
        #if DEBUG
        print("[speech] \(message)")
        #endif
    }

    /// Starts the audio session. On a real device this must happen in the foreground.
    @discardableResult
    func startSession() -> Bool {
        guard !state.isSessionLive else { return true }
        guard VoiceConsent.isGranted() else { return false }
        #if !targetEnvironment(simulator)
        guard AVAudioApplication.shared.recordPermission == .granted else {
            lastAudioError = "microphone"
            return false
        }
        #endif
        do {
            try audio.start()
        } catch {
            lastAudioError = String(describing: error)
            return false
        }
        lastAudioError = nil
        lastActivity = Date()
        state.isSessionLive = true
        keyboardNeedsVoiceMode = false
        if let tokens = SpeechBackend.shared?.tokens {
            Task { await tokens.prepare() }
        }
        beginSimulatorBackgroundTask()
        startHeartbeat()
        publish()
        return true
    }

    func endSession() {
        cancelDictation()
        audio.stop()
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        endSimulatorBackgroundTask()
        state.isSessionLive = false
        state.phase = .idle
        publish()
    }

    private func startHeartbeat() {
        heartbeatTimer?.invalidate()
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.heartbeatTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        heartbeatTimer = timer
    }

    private func heartbeatTick() {
        if dictationTask == nil, Date().timeIntervalSince(lastActivity) > idleTimeout {
            endSession()
            return
        }
        writeState()
    }

    /// The Simulator has no real audio session to keep the app running in the background, so
    /// it borrows limited background time. A device relies on the `audio` background mode.
    private func beginSimulatorBackgroundTask() {
        #if targetEnvironment(simulator)
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "MockDictationSession") { [weak self] in
            MainActor.assumeIsolated { self?.endSession() }
        }
        #endif
    }

    private func endSimulatorBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    // MARK: - Commands

    func handleOpenURL(_ url: URL) {
        // Any app or web page can open this link, so it must match a tap in our keyboard.
        guard let requestID = AppIdentifiers.requestID(fromDictationURL: url),
              channel?.read(DictationOpenRequest.self, from: .openRequest)?.authorizes(requestID) == true
        else { return }
        // The app only turns on voice mode here. The keyboard starts dictating once the user
        // is back in their app, so the text lands in the right field.
        refreshKeyboardStatus()
        refreshKeyboardPass()
        guard startSession() else { return }
        showsSessionReturn = true
    }

    func processPendingCommand() {
        guard let command = channel?.read(DictationCommand.self, from: .command),
              command.id != lastHandledCommandID
        else { return }
        lastHandledCommandID = command.id

        switch command.kind {
        case .start:
            guard command.isFresh() else { return }
            guard state.isSessionLive, VoiceConsent.isGranted() else {
                fail(dictationID: command.dictationID, code: .sessionNotLive)
                return
            }
            startDictation(id: command.dictationID)
        case .stop:
            if state.dictationID == command.dictationID { stopDictation() }
        case .cancel:
            if state.dictationID == command.dictationID { cancelDictation() }
        }
    }

    // MARK: - Dictation

    /// In-app controls use this. The keyboard goes through `processPendingCommand`.
    func startDictation(id: UUID = UUID()) {
        guard state.dictationID != id || dictationTask == nil else { return }
        // A newer request replaces one whose keyboard went away without cancelling.
        if dictationTask != nil { cancelDictation() }
        lastActivity = Date()
        state.dictationID = id
        state.phase = .connecting
        state.committedText = ""
        state.partialText = ""
        state.providerName = nil
        state.didFailOver = false
        state.errorCode = nil
        didRejectFinal = false
        publish()

        let router = makeRouter()
        let stream = gate.open()
        dictationTask = Task { [weak self] in
            do {
                for try await event in router.stream(audio: stream) {
                    self?.handle(event)
                }
            } catch is CancellationError {
                return
            } catch {
                self?.dictationFailed()
            }
        }

        let limit = maxDictationSeconds
        durationLimit?.cancel()
        durationLimit = Task { [weak self] in
            try? await Task.sleep(for: .seconds(limit))
            guard !Task.isCancelled else { return }
            self?.stopDictation()
        }
    }

    func stopDictation() {
        guard dictationTask != nil, state.phase == .connecting || state.phase == .recording else { return }
        durationLimit?.cancel()
        durationLimit = nil
        state.phase = .finalizing
        publish()
        gate.close()

        // A provider that never finishes must not leave the keyboard waiting forever. Final
        // text is kept, and the user is told that the rest did not arrive.
        let seconds = finalizeSeconds
        finalizeTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.dictationTask?.cancel()
            self?.dictationFailed()
        }
    }

    func cancelDictation() {
        finalizeTimeout?.cancel()
        finalizeTimeout = nil
        durationLimit?.cancel()
        durationLimit = nil
        dictationTask?.cancel()
        dictationTask = nil
        gate.close()
        if state.phase != .idle {
            state.phase = .idle
            state.partialText = ""
            publish()
        }
    }

    private func makeRouter() -> SpeechRouter {
        // Mock speech exists only in the Simulator, so a real phone can never insert fake text.
        #if DEBUG && targetEnvironment(simulator)
        if SpeechBackend.shared == nil {
            let script = MockSpeechProvider.easternArmenianScript
            let primary = MockSpeechProvider(name: "Mock Primary", script: script)
            let fallback = MockSpeechProvider(name: "Mock Fallback", script: script)
            return SpeechRouter(primary: primary, fallback: fallback)
        }
        #endif
        guard let backend = SpeechBackend.shared else {
            return SpeechRouter(primary: UnavailableSpeechProvider())
        }
        return SpeechRouter(primary: backend.primary, fallback: backend.fallback)
    }

    private func handle(_ event: SpeechRouterEvent) {
        lastActivity = Date()
        switch event {
        case .ready(let provider):
            state.providerName = provider
            if state.phase == .connecting { state.phase = .recording }
        case .transcript(let committed, let partial):
            state.committedText = committed
            state.partialText = partial
        case .failedOver(_, let to):
            state.providerName = to
            state.didFailOver = true
        case .rejectedFinal:
            didRejectFinal = true
        case .finished(let text):
            finishDictation(text: text)
            return
        }
        publish()
    }

    private func finishDictation(text: String) {
        guard dictationTask != nil else { return }
        finalizeTimeout?.cancel()
        finalizeTimeout = nil
        durationLimit?.cancel()
        durationLimit = nil
        dictationTask = nil
        gate.close()
        lastActivity = Date()
        state.committedText = text
        state.partialText = ""
        if didRejectFinal {
            state.phase = .failed
            state.errorCode = .wrongAlphabet
        } else {
            state.phase = .finished
        }
        publish()
    }

    private func dictationFailed() {
        finalizeTimeout?.cancel()
        finalizeTimeout = nil
        durationLimit?.cancel()
        durationLimit = nil
        dictationTask = nil
        gate.close()
        state.partialText = ""
        state.phase = .failed
        state.errorCode = .providersFailed
        publish()
    }

    private func handleInterruption() {
        let wasDictating = dictationTask != nil
        let dictationID = state.dictationID
        finalizeTimeout?.cancel()
        finalizeTimeout = nil
        durationLimit?.cancel()
        durationLimit = nil
        dictationTask?.cancel()
        dictationTask = nil
        gate.close()
        audio.stop()
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        state.isSessionLive = false
        if wasDictating, let dictationID {
            fail(dictationID: dictationID, code: .interrupted)
        } else {
            state.phase = .idle
            publish()
        }
    }

    private func fail(dictationID: UUID, code: DictationErrorCode) {
        // A new dictation must never inherit, and re-insert, the previous transcript.
        if state.dictationID != dictationID {
            state.committedText = ""
            state.partialText = ""
        }
        state.dictationID = dictationID
        state.phase = .failed
        state.errorCode = code
        publish()
    }

    // MARK: - Publishing

    private func publish() {
        state.revision += 1
        writeState()
        DarwinNotifier.shared.post(AppIdentifiers.stateNotification)
    }

    private func writeState() {
        state.heartbeat = Date()
        try? channel?.write(state, to: .hostState)
    }
}
