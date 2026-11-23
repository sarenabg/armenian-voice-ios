import UIKit

/// `UITextDocumentProxy` adapter for live dictation.
struct ProxyTextTarget: LiveTextTarget {
    let proxy: UITextDocumentProxy

    var contextBeforeCursor: String? { proxy.documentContextBeforeInput }
    func insert(_ text: String) { proxy.insertText(text) }
    func deleteBackward() { proxy.deleteBackward() }
}

/// The keyboard's side of the handoff. It never touches audio. It sends commands to the
/// containing app and writes the transcript the app publishes into the text field.
@MainActor
final class DictationClient {
    enum UIState: Equatable {
        case idle
        case needsFullAccess
        case needsApp
        case connecting
        case recording(String)
        case finalizing(String)
        case finished
        case error(String)
    }

    var onStateChange: ((UIState) -> Void)?
    var textTarget: (() -> LiveTextTarget)?
    var hasFullAccess: (() -> Bool)?
    /// Opens the containing app to turn on voice mode. If it reports `false`, the keyboard
    /// tells the user to open the app themselves.
    var openContainingApp: ((URL, @escaping (Bool) -> Void) -> Void)?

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

    func activate() {
        channel = SharedChannel()
        observation = DarwinNotifier.shared.observe(AppIdentifiers.stateNotification) { [weak self] in
            MainActor.assumeIsolated { self?.readHostState() }
        }
        if state == .needsFullAccess, hasFullAccess?() == true { state = .idle }
    }

    func deactivate() {
        if isDictating { send(.cancel) }
        endTracking()
        observation = nil
        resetTask?.cancel()
        state = .idle
    }

    func primaryAction() {
        switch state {
        case .connecting, .recording:
            stop()
        case .finalizing:
            break
        case .idle, .needsApp, .needsFullAccess, .finished, .error:
            start()
        }
    }

    /// The panel's X: stops listening and removes what this dictation wrote.
    func cancel() {
        resetTask?.cancel()
        UserDefaults.standard.removeObject(forKey: Self.pendingStartKey)
        if isDictating {
            send(.cancel)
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
        case .connecting, .recording, .finalizing: return true
        default: return false
        }
    }

    // MARK: - Commands

    private func start() {
        resetTask?.cancel()
        guard hasFullAccess?() == true else {
            state = .needsFullAccess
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
        writer.begin(contextBefore: textTarget?().contextBeforeCursor)
        responseDeadline = Date().addingTimeInterval(responseTimeout)
        state = .connecting
        startPolling()

        if channel.read(DictationHostState.self, from: .hostState)?.isHostAlive() == true {
            send(.start)
        } else {
            UserDefaults.standard.set(
                Date().timeIntervalSince1970 + Self.pendingStartWindow,
                forKey: Self.pendingStartKey
            )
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
    }

    private func stop() {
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
    }

    private func readHostState() {
        guard let dictationID else { return }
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
            // Only final text reaches the field. Partials are shown in the panel as a preview.
            if let target { writer.update(to: hostState.committedText, target: target) }
            state = .recording(hostState.partialText)
        case .finalizing:
            if let target { writer.update(to: hostState.committedText, target: target) }
            state = .finalizing(hostState.partialText)
        case .finished:
            if let target { writer.finish(with: hostState.committedText, target: target) }
            endTracking()
            state = .finished
            scheduleReset()
        case .failed:
            if let target { writer.finish(with: hostState.committedText, target: target) }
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
