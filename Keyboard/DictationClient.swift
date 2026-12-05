import UIKit

/// `UITextDocumentProxy` adapter for live dictation.
struct ProxyTextTarget: LiveTextTarget {
    let proxy: UITextDocumentProxy

    var contextBeforeCursor: String? { proxy.documentContextBeforeInput }
    func insert(_ text: String) { proxy.insertText(text) }
    func deleteBackward() { proxy.deleteBackward() }
}

/// Runs dictation from the keyboard. It records in the keyboard when it can, and otherwise
/// sends commands to the containing app and writes the transcript the app publishes.
@MainActor
final class DictationClient {
    enum UIState: Equatable {
        case idle
        case needsFullAccess
        /// The user has not allowed their voice to be sent to the speech services.
        case needsConsent
        case needsApp
        case connecting
        case recording(String)
        case finalizing(String)
        /// The dictated text is in the field, and AI editing is cleaning it.
        case editing
        case finished
        case error(String)
    }

    var onStateChange: ((UIState) -> Void)?
    var textTarget: (() -> LiveTextTarget)?
    var hasFullAccess: (() -> Bool)?
    /// Reports `false` on a device, where the keyboard tells the user to open the app themselves.
    /// Only the Simulator opens it, for automated tests.
    var openContainingApp: ((URL, @escaping (Bool) -> Void) -> Void)?
    /// The view that holds the hidden microphone capture.
    var captureHost: (() -> UIView?)?
    /// The live microphone level for the waveform.
    var onAudioLevel: ((Float) -> Void)? {
        didSet { engine.onLevel = onAudioLevel }
    }

    /// A tap that opened the app resumes as a dictation if the user returns within this time.
    private static let pendingStartWindow: TimeInterval = 20
    private static let pendingStartKey = "dictation.pendingStartUntil"

    private(set) var state = UIState.idle {
        didSet { if state != oldValue { onStateChange?(state) } }
    }

    private let writer = LiveTextWriter()
    private var channel: SharedChannel?
    private var observation: DarwinObservation?
    private var pollTimer: Timer?
    private var resetTask: Task<Void, Never>?
    private var dictationID: UUID?
    private var responseDeadline: Date?
    private var lastRevision = -1

    private let responseTimeout: TimeInterval = 2
    private let engine = KeyboardSpeechEngine()
    private var usesEngine = false
    private var settings = DictationSettings()
    private var editTask: Task<Void, Never>?

    init() {
        engine.onEvent = { [weak self] in self?.handleEngine($0) }
    }

    func activate() {
        channel = SharedChannel()
        observation = DarwinNotifier.shared.observe(AppIdentifiers.stateNotification) { [weak self] in
            MainActor.assumeIsolated { self?.readHostState() }
        }
        if state == .needsFullAccess, hasFullAccess?() == true { state = .idle }
        if hasFullAccess?() == true { engine.wakeTokenService() }
    }

    func deactivate() {
        if isDictating { SpeechDiagnostics.record("keyboard closed during dictation") }
        if isDictating, !usesEngine { send(.cancel) }
        editTask?.cancel()
        editTask = nil
        engine.tearDown()
        endTracking()
        observation = nil
        resetTask?.cancel()
        state = .idle
    }

    func primaryAction() {
        switch state {
        case .connecting, .recording:
            stop()
        case .finalizing, .editing:
            break
        case .idle, .needsApp, .needsConsent, .needsFullAccess, .finished, .error:
            start()
        }
    }

    /// The panel's X: stops listening and removes what this dictation wrote. During an AI edit
    /// the dictation is already finished, so X cancels only the edit and keeps the text.
    func cancel() {
        resetTask?.cancel()
        editTask?.cancel()
        editTask = nil
        UserDefaults.standard.removeObject(forKey: Self.pendingStartKey)
        if isDictating, state != .editing {
            if usesEngine { engine.cancel() } else { send(.cancel) }
            if let target = textTarget?() { writer.discard(target: target) }
        }
        endTracking()
        state = .idle
    }

    /// Picks up the tap that sent the user to the app to turn on voice mode.
    func resumePendingStart() {
        let defaults = UserDefaults.standard
        let until = defaults.double(forKey: Self.pendingStartKey)
        guard until > 0 else { return }
        defaults.removeObject(forKey: Self.pendingStartKey)
        guard Date().timeIntervalSince1970 < until,
              state == .idle,
              hasFullAccess?() == true,
              SharedChannel()?.read(DictationHostState.self, from: .hostState)?.isHostAlive() == true
        else { return }
        start()
    }

    private var isDictating: Bool {
        switch state {
        case .connecting, .recording, .finalizing, .editing: return true
        default: return false
        }
    }

    // MARK: - Commands

    private func start() {
        SpeechDiagnostics.beginTimeline()
        resetTask?.cancel()
        guard hasFullAccess?() == true else {
            state = .needsFullAccess
            return
        }
        // Checked before the microphone opens or any token is requested.
        guard VoiceConsent.isGranted() else {
            state = .needsConsent
            return
        }
        if channel == nil { channel = SharedChannel() }
        guard let channel else {
            state = .needsFullAccess
            return
        }

        let id = UUID()
        dictationID = id
        lastRevision = -1
        settings = DictationSettings.load()
        writer.begin(contextBefore: textTarget?().contextBeforeCursor)
        state = .connecting

        // A live app session already holds the microphone, so it must keep this dictation.
        if channel.read(DictationHostState.self, from: .hostState)?.isHostAlive() == true {
            SpeechDiagnostics.mark("route: live app session")
            responseDeadline = Date().addingTimeInterval(responseTimeout)
            startPolling()
            send(.start)
        } else if engine.canStart, let host = captureHost?() {
            SpeechDiagnostics.mark("route: in keyboard")
            usesEngine = true
            engine.start(in: host)
        } else {
            SpeechDiagnostics.mark("route: open app")
            openAppForDictation(id: id)
        }
    }

    /// The backup path, for when the keyboard cannot record by itself.
    private func openAppForDictation(id: UUID) {
        responseDeadline = Date().addingTimeInterval(responseTimeout)
        startPolling()
        UserDefaults.standard.set(
            Date().timeIntervalSince1970 + Self.pendingStartWindow,
            forKey: Self.pendingStartKey
        )
        // The app turns the microphone on only for a link this tap asked for.
        try? channel?.write(DictationOpenRequest(id: id, sentAt: Date()), to: .openRequest)
        openContainingApp?(AppIdentifiers.dictationURL(requestID: id)) { [weak self] opened in
            DispatchQueue.main.async {
                guard !opened else { return }
                UserDefaults.standard.removeObject(forKey: Self.pendingStartKey)
                guard let self, self.dictationID == id else { return }
                self.endTracking()
                self.state = .needsApp
            }
        }
    }

    private func handleEngine(_ event: KeyboardSpeechEngine.Event) {
        guard usesEngine else { return }
        let target = textTarget?()
        switch event {
        case .listening:
            if state == .connecting { state = .recording("") }
        case .transcript(let committed, let partial):
            // Only final text reaches the field. Partials are never shown.
            if let target { writer.update(to: styled(committed), target: target) }
            if case .finalizing = state {
                state = .finalizing(partial)
            } else {
                state = .recording(partial)
            }
        case .finished(let text, let rejectedFinal):
            if rejectedFinal {
                if let target { writer.finish(with: styled(text), target: target) }
                endTracking()
                state = Self.state(for: .wrongAlphabet)
            } else {
                complete(with: text, target: target)
            }
        case .failed(let committed):
            if let target { writer.finish(with: styled(committed), target: target) }
            endTracking()
            state = Self.state(for: .providersFailed)
        case .unavailable:
            usesEngine = false
            guard let dictationID else {
                state = .needsApp
                return
            }
            openAppForDictation(id: dictationID)
        }
    }

    private func styled(_ text: String) -> String {
        settings.punctuation.apply(to: text)
    }

    /// Writes the dictated text first, so a slow or failed AI edit can never lose it.
    private func complete(with text: String, target: LiveTextTarget?) {
        let dictated = styled(text)
        if let target { writer.finish(with: dictated, target: target) }
        endTracking()

        guard settings.usesAIEditing, !dictated.isEmpty, let editor = KeyboardSpeechBackend.shared?.editor else {
            SpeechDiagnostics.recordLastDictation(dictated: dictated, edited: nil, outcome: "AI editing off")
            state = .finished
            scheduleReset()
            return
        }

        state = .editing
        SpeechDiagnostics.mark("AI edit requested")
        let punctuation = settings.punctuation
        editTask = Task { [weak self] in
            let result: Result<String, Error>
            do {
                result = .success(try await editor.edit(dictated, punctuation: punctuation))
            } catch {
                result = .failure(error)
            }
            guard !Task.isCancelled, let self, self.state == .editing else { return }
            self.finishEditing(result, dictated: dictated, punctuation: punctuation)
        }
    }

    private func finishEditing(
        _ result: Result<String, Error>,
        dictated: String,
        punctuation: PunctuationStyle
    ) {
        editTask = nil
        switch result {
        case .success(let text):
            let edited = punctuation.apply(to: text.trimmingCharacters(in: .whitespacesAndNewlines))
            let outcome: String
            if !EditSafety.accepts(edited: edited, original: dictated, punctuation: punctuation) {
                outcome = "AI edit rejected, kept dictated text"
            } else if let target = textTarget?(), writer.replaceFinished(with: edited, target: target) {
                outcome = "AI edit applied"
            } else {
                outcome = "field changed, kept dictated text"
            }
            SpeechDiagnostics.mark(outcome)
            SpeechDiagnostics.recordLastDictation(dictated: dictated, edited: edited, outcome: outcome)
        case .failure(let error):
            let outcome = "AI edit failed: \(type(of: error)) \((error as NSError).code)"
            SpeechDiagnostics.mark(outcome)
            SpeechDiagnostics.recordLastDictation(dictated: dictated, edited: nil, outcome: outcome)
        }
        state = .finished
        scheduleReset()
    }

    private func stop() {
        if usesEngine {
            if case .recording(let text) = state {
                state = .finalizing(text)
            } else {
                state = .finalizing("")
            }
            engine.stop()
            return
        }
        send(.stop)
        responseDeadline = Date().addingTimeInterval(responseTimeout)
        if case .recording(let text) = state {
            state = .finalizing(text)
        } else {
            state = .finalizing("")
        }
    }

    private func send(_ kind: DictationCommandKind) {
        guard let channel, let dictationID else { return }
        let command = DictationCommand(
            id: kind == .start ? dictationID : UUID(),
            dictationID: dictationID,
            kind: kind,
            sentAt: Date()
        )
        try? channel.write(command, to: .command)
        DarwinNotifier.shared.post(AppIdentifiers.commandNotification)
    }

    // MARK: - Host state

    private func startPolling() {
        pollTimer?.invalidate()
        // Darwin signals are the fast path. Polling covers a coalesced or missed signal.
        let timer = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.readHostState() }
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    private func endTracking() {
        pollTimer?.invalidate()
        pollTimer = nil
        dictationID = nil
        responseDeadline = nil
        usesEngine = false
    }

    private func readHostState() {
        guard !usesEngine, let dictationID else { return }
        let hostState = channel?.read(DictationHostState.self, from: .hostState)

        if let hostState, hostState.dictationID == dictationID, hostState.revision != lastRevision {
            lastRevision = hostState.revision
            responseDeadline = nil
            apply(hostState)
            return
        }
        checkForLostHost(hostState)
    }

    private func checkForLostHost(_ hostState: DictationHostState?) {
        if let deadline = responseDeadline {
            guard Date() > deadline else { return }
            finishWithLostHost()
        } else if hostState?.isHostAlive() != true {
            finishWithLostHost()
        }
    }

    private func finishWithLostHost() {
        let wasWaitingToStart = state == .connecting
        endTracking()
        state = wasWaitingToStart ? .needsApp : .error("Կապը հավելվածի հետ կորավ")
    }

    private func apply(_ hostState: DictationHostState) {
        let target = textTarget?()
        switch hostState.phase {
        case .idle:
            endTracking()
            state = .idle
        case .connecting:
            state = .connecting
        case .recording:
            // Only final text reaches the field. Partials are never shown.
            if let target { writer.update(to: styled(hostState.committedText), target: target) }
            state = .recording(hostState.partialText)
        case .finalizing:
            if let target { writer.update(to: styled(hostState.committedText), target: target) }
            state = .finalizing(hostState.partialText)
        case .finished:
            complete(with: hostState.committedText, target: target)
        case .failed:
            if let target { writer.finish(with: styled(hostState.committedText), target: target) }
            endTracking()
            state = Self.state(for: hostState.errorCode)
        }
    }

    private func scheduleReset() {
        resetTask?.cancel()
        resetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.8))
            guard !Task.isCancelled, let self, self.state == .finished else { return }
            self.state = .idle
        }
    }

    private static func state(for code: DictationErrorCode?) -> UIState {
        switch code {
        case .sessionNotLive: return .needsApp
        case .microphoneDenied: return .error("Թույլատրեք խոսափողը հավելվածում")
        case .interrupted: return .error("Ձայնագրումն ընդհատվեց")
        case .audioFailed: return .error("Խոսափողը չաշխատեց")
        case .wrongAlphabet: return .error("Խոսքի մի մասը չճանաչվեց, կրկնեք")
        case .providersFailed, .none: return .error("Ճանաչումը ձախողվեց")
        }
    }
}
