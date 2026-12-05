import UIKit

/// Runs a whole dictation inside the keyboard: microphone, live speech, and final text.
@MainActor
final class KeyboardSpeechEngine {
    enum Event: Equatable {
        case listening
        case transcript(committed: String, partial: String)
        case finished(String, rejectedFinal: Bool)
        case failed(committed: String)
        /// In-keyboard dictation cannot run, so the caller should use the app.
        case unavailable
    }

    /// Keyboards have a small memory limit, and failover keeps all unconfirmed audio.
    /// Five minutes is about 10 MB.
    private static let maxSeconds: TimeInterval = 300
    private static let finalizeSeconds: TimeInterval = 15

    var onEvent: ((Event) -> Void)?
    /// The live microphone level, from 0 to 1, for the waveform.
    var onLevel: ((Float) -> Void)?

    private var levelMeter = AudioLevelMeter()
    private var peakLevel: Float = 0
    private let capture = WebAudioCapture()
    private let backend = KeyboardSpeechBackend.shared
    private var audio: AsyncStream<PCMAudioChunk>.Continuation?
    private var position: TimeInterval = 0
    private var recognition: Task<Void, Never>?
    private var durationLimit: Task<Void, Never>?
    private var finalizeTimeout: Task<Void, Never>?
    private var connectDeadline: Task<Void, Never>?
    private var isConnected = false
    private var isFinalizing = false
    private var committed = ""
    private var didRejectFinal = false
    private var isActive = false
    private var isBlocked = false
    private var didMarkAudio = false
    private var didMarkPartial = false
    private var didMarkFinal = false
    private var lastServiceWake: Date?

    init() {
        capture.onStarted = { [weak self] in self?.beginRecognition() }
        capture.onAudio = { [weak self] in self?.push($0) }
        capture.onLevel = { [weak self] in self?.updateLevel(rms: $0) }
        capture.onEnded = { [weak self] in self?.captureEnded($0) }
    }

    var canStart: Bool {
        #if targetEnvironment(simulator)
        return false
        #else
        return !isBlocked && backend?.isReady == true
        #endif
    }

    /// Called when the keyboard appears. It only wakes the token service: no microphone,
    /// no token, and no speech session.
    func wakeTokenService() {
        guard canStart, let backend else { return }
        if let lastServiceWake, Date().timeIntervalSince(lastServiceWake) < 120 { return }
        lastServiceWake = Date()
        Task { await backend.wakeTokenService() }
    }

    func start(in host: UIView) {
        guard !isActive else { return }
        isActive = true
        committed = ""
        didRejectFinal = false
        isConnected = false
        isFinalizing = false
        position = 0
        didMarkAudio = false
        didMarkPartial = false
        didMarkFinal = false
        levelMeter = AudioLevelMeter()
        peakLevel = 0
        if let backend {
            Task { await backend.tokens.prepare(.elevenLabs) }
        }
        capture.attach(to: host)
        capture.start()
    }

    func stop() {
        guard isActive else { return }
        SpeechDiagnostics.mark("stop tapped")
        durationLimit?.cancel()
        durationLimit = nil
        capture.stop()
    }

    func cancel() {
        guard isActive else { return }
        isActive = false
        cleanUp()
        capture.stop()
    }

    /// Called when the keyboard leaves the screen.
    func tearDown() {
        cancel()
        capture.tearDown()
    }

    private func beginRecognition() {
        guard isActive, recognition == nil, let backend else { return }
        let (stream, continuation) = AsyncStream.makeStream(of: PCMAudioChunk.self)
        audio = continuation

        var router = SpeechRouter(primary: backend.primary, fallback: backend.fallback)
        // Includes the trip to our token service, which can be waking up. Speech is buffered
        // during this wait, so a slow connection delays the text but loses nothing.
        router.connectTimeout = .seconds(KeyboardSpeechTiming.providerConnectSeconds)
        router.maxReplaySeconds = Self.maxSeconds + 5
        recognition = Task { [weak self] in
            do {
                for try await event in router.stream(audio: stream) {
                    self?.handle(event)
                }
            } catch is CancellationError {
                return
            } catch {
                SpeechDiagnostics.record("dictation failed: \(error)")
                self?.recognitionFailed()
            }
        }

        let limit = Self.maxSeconds
        durationLimit = Task { [weak self] in
            try? await Task.sleep(for: .seconds(limit))
            guard !Task.isCancelled else { return }
            self?.stop()
        }

        // Stops a failed connection from waiting through both providers' full limits.
        connectDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(KeyboardSpeechTiming.giveUpSeconds))
            guard !Task.isCancelled, let self, !self.isConnected else { return }
            SpeechDiagnostics.record("no speech connection in time")
            self.end(with: .failed(committed: self.committed))
        }

        // The microphone is live and audio is buffered, so the user can start speaking now.
        SpeechDiagnostics.mark("listening shown")
        onEvent?(.listening)
    }

    private func push(_ data: Data) {
        guard let audio else { return }
        if !didMarkAudio {
            didMarkAudio = true
            SpeechDiagnostics.mark("first audio frame")
        }
        let chunk = PCMAudioChunk(startTime: position, data: data)
        position = chunk.endTime
        audio.yield(chunk)
    }

    private func updateLevel(rms: Double) {
        let level = levelMeter.update(rms: rms)
        peakLevel = max(peakLevel, level)
        onLevel?(level)
    }

    private func captureEnded(_ reason: WebAudioCapture.EndReason) {
        guard isActive else { return }
        switch reason {
        case .blocked:
            SpeechDiagnostics.record("microphone capture blocked")
            isBlocked = true
            end(with: .unavailable)
        case .stopped, .interrupted:
            guard recognition != nil else {
                end(with: .finished("", rejectedFinal: false))
                return
            }
            // Keep what was heard, and let the provider finish it.
            audio?.finish()
            audio = nil
            isFinalizing = true
            // While still connecting, the connection limits apply. The time to finish the text
            // starts once a provider is connected, so a slow wake cannot use it up.
            if isConnected { startFinalizeTimeout() }
        }
    }

    private func startFinalizeTimeout() {
        guard finalizeTimeout == nil else { return }
        let seconds = Self.finalizeSeconds
        finalizeTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, let self else { return }
            self.end(with: .failed(committed: self.committed))
        }
    }

    private func handle(_ event: SpeechRouterEvent) {
        guard isActive else { return }
        switch event {
        case .ready(let provider):
            SpeechDiagnostics.mark("connected: \(provider)")
            isConnected = true
            connectDeadline?.cancel()
            connectDeadline = nil
            if isFinalizing { startFinalizeTimeout() }
        case .transcript(let committed, let partial):
            if !didMarkPartial, !partial.isEmpty {
                didMarkPartial = true
                SpeechDiagnostics.mark("first partial text")
            }
            if !didMarkFinal, !committed.isEmpty {
                didMarkFinal = true
                SpeechDiagnostics.mark("first final text")
            }
            self.committed = committed
            onEvent?(.transcript(committed: committed, partial: partial))
        case .failedOver(let from, let to):
            SpeechDiagnostics.record("failover: \(from) to \(to)")
        case .rejectedFinal:
            didRejectFinal = true
        case .finished(let text):
            end(with: .finished(text, rejectedFinal: didRejectFinal))
        }
    }

    private func recognitionFailed() {
        guard isActive else { return }
        // A rejected pass is renewed by the app, so nothing is lost by going there.
        if committed.isEmpty, backend?.isReady != true {
            end(with: .unavailable)
        } else {
            end(with: .failed(committed: committed))
        }
    }

    private func end(with event: Event) {
        guard isActive else { return }
        isActive = false
        cleanUp()
        // Releasing the web view guarantees the microphone is off, whatever state it was in.
        capture.tearDown()
        onEvent?(event)
    }

    private func cleanUp() {
        SpeechDiagnostics.record("voice level peak=\(String(format: "%.2f", peakLevel))")
        durationLimit?.cancel()
        durationLimit = nil
        finalizeTimeout?.cancel()
        finalizeTimeout = nil
        connectDeadline?.cancel()
        connectDeadline = nil
        recognition?.cancel()
        recognition = nil
        audio?.finish()
        audio = nil
        if let backend {
            Task { await backend.tokens.discard() }
        }
    }
}
