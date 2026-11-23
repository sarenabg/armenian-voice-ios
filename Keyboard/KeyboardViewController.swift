import UIKit

/// Root input view. Adopting `UIInputViewAudioFeedback` enables the system key click.
final class KeyboardRootView: UIInputView, UIInputViewAudioFeedback {
    var enableInputClicksWhenVisible: Bool { true }
}

final class KeyboardViewController: UIInputViewController {
    private enum ShiftState {
        case off, once, locked
    }

    private enum Metrics {
        static let portraitBar: CGFloat = 46
        static let landscapeBar: CGFloat = 36
        static let portraitRow: CGFloat = 45
        static let landscapeRow: CGFloat = 33
        static let portraitGap: CGFloat = 10
        static let landscapeGap: CGFloat = 5
    }

    private static let lettersPageKey = "keyboard.lettersPage"

    /// Lets the mic jump to the containing app to turn on voice mode. App Store Guideline
    /// 4.4.1 restricts keyboards launching apps, so see `docs/HANDOFF.md` before shipping.
    /// With `false`, the keyboard asks the user to open the app instead.
    private static let opensContainingApp = true

    private let bar = DictationBarView()
    private let panel = DictationPanelView()
    private let keyboardView = KeyboardView()
    private let dictation = DictationClient()
    private let haptics = UIImpactFeedbackGenerator(style: .light)

    private var layoutFile: KeyboardLayoutFile?
    private var pageID = "armenian"
    private var lettersPageID = "armenian"
    private var shift = ShiftState.off
    private var lastShiftTap = Date.distantPast
    private var lastSpaceTap = Date.distantPast
    private var deleteTimer: Timer?
    private var deleteCount = 0
    private var heightConstraint: NSLayoutConstraint?
    private var barHeightConstraint: NSLayoutConstraint?
    private var renderedGlobe: Bool?

    private var isCompact: Bool { traitCollection.verticalSizeClass == .compact }

    private var theme: KeyboardTheme {
        if textDocumentProxy.keyboardAppearance == .dark { return .dark }
        return traitCollection.userInterfaceStyle == .dark ? .dark : .light
    }

    override var preferredScreenEdgesDeferringSystemGestures: UIRectEdge { .bottom }

    // MARK: - Lifecycle

    override func loadView() {
        let root = KeyboardRootView(frame: .zero, inputViewStyle: .keyboard)
        root.allowsSelfSizing = true
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()

        do {
            let file = try KeyboardLayoutFile.load(from: .main)
            layoutFile = file
            let saved = UserDefaults.standard.string(forKey: Self.lettersPageKey)
            lettersPageID = saved.flatMap { file.letterPages.contains($0) ? $0 : nil } ?? file.defaultLetters
            pageID = lettersPageID
        } catch {
            assertionFailure("Keyboard layout failed to load: \(error)")
        }

        bar.translatesAutoresizingMaskIntoConstraints = false
        keyboardView.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bar)
        view.addSubview(keyboardView)
        panel.translatesAutoresizingMaskIntoConstraints = false
        panel.isHidden = true
        view.addSubview(panel)

        let barHeight = bar.heightAnchor.constraint(equalToConstant: Metrics.portraitBar)
        let height = view.heightAnchor.constraint(equalToConstant: keyboardHeight)
        height.priority = UILayoutPriority(999)
        barHeightConstraint = barHeight
        heightConstraint = height

        NSLayoutConstraint.activate([
            bar.topAnchor.constraint(equalTo: view.topAnchor),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            barHeight,
            keyboardView.topAnchor.constraint(equalTo: bar.bottomAnchor),
            keyboardView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            keyboardView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            keyboardView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            panel.topAnchor.constraint(equalTo: view.topAnchor),
            panel.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            panel.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            panel.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            height
        ])

        panel.globeButton.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        panel.onCancel = { [weak self] in
            self?.playFeedback()
            self?.dictation.cancel()
        }
        panel.onConfirm = { [weak self] in
            self?.playFeedback()
            self?.dictation.primaryAction()
        }
        panel.onAction = { [weak self] in
            guard let self else { return }
            self.playFeedback()
            if self.dictation.state == .needsFullAccess, !self.hasFullAccess {
                self.openSettings()
            } else {
                self.dictation.primaryAction()
            }
        }

        keyboardView.globeButton.addTarget(self, action: #selector(handleInputModeList(from:with:)), for: .allTouchEvents)
        keyboardView.globeButton.accessibilityLabel = "Հաջորդ ստեղնաշարը"
        keyboardView.onKeyDown = { [weak self] in self?.keyDown($0) }
        keyboardView.onKeyUp = { [weak self] in self?.keyUp($0) }
        keyboardView.onKeyCancelled = { [weak self] _ in self?.stopDeleteRepeat() }

        bar.onPrimaryTap = { [weak self] in
            self?.playFeedback()
            self?.dictation.primaryAction()
        }

        dictation.textTarget = { [weak self] in
            guard let self else { return NoTextTarget() }
            return ProxyTextTarget(proxy: self.textDocumentProxy)
        }
        dictation.hasFullAccess = { [weak self] in self?.hasFullAccess ?? false }
        dictation.openContainingApp = { [weak self] url, completion in
            guard let self, Self.opensContainingApp else {
                completion(false)
                return
            }
            self.open(url, completion: completion)
        }
        dictation.onStateChange = { [weak self] state in
            self?.renderDictation(state)
        }

        registerForTraitChanges([UITraitUserInterfaceStyle.self, UITraitVerticalSizeClass.self]) {
            (controller: KeyboardViewController, _: UITraitCollection) in
            controller.applyAppearance()
        }

        reloadPage()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        dictation.activate()
        reportStatus()
        applyAppearance()
        updateAutoShift()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if hasFullAccess { haptics.prepare() }
        // needsInputModeSwitchKey is reliable only once the view is on screen.
        if renderedGlobe != needsInputModeSwitchKey { reloadPage() }
        dictation.resumePendingStart()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        stopDeleteRepeat()
        dictation.deactivate()
    }

    override func viewWillLayoutSubviews() {
        super.viewWillLayoutSubviews()
        updateMetrics()
    }

    override func textDidChange(_ textInput: UITextInput?) {
        super.textDidChange(textInput)
        applyAppearance()
        updateAutoShift()
    }

    override func selectionDidChange(_ textInput: UITextInput?) {
        super.selectionDidChange(textInput)
        updateAutoShift()
    }

    // MARK: - Appearance

    private var keyboardHeight: CGFloat {
        // Every page uses the tallest page's height, so switching layouts never moves the app.
        let rows = CGFloat(layoutFile?.pages.values.map(\.rows.count).max() ?? 5)
        if isCompact {
            return Metrics.landscapeBar + rows * Metrics.landscapeRow + (rows - 1) * Metrics.landscapeGap + 8
        }
        return Metrics.portraitBar + rows * Metrics.portraitRow + (rows - 1) * Metrics.portraitGap + 8
    }

    private func updateMetrics() {
        let barHeight = isCompact ? Metrics.landscapeBar : Metrics.portraitBar
        if barHeightConstraint?.constant != barHeight { barHeightConstraint?.constant = barHeight }
        if heightConstraint?.constant != keyboardHeight { heightConstraint?.constant = keyboardHeight }
        keyboardView.popupTopAllowance = barHeight
    }

    private func applyAppearance() {
        updateMetrics()
        keyboardView.apply(theme: theme, isCompact: isCompact)
        renderDictation(dictation.state, animated: false)
    }

    private func renderDictation(_ state: DictationClient.UIState, animated: Bool = true) {
        bar.render(theme: theme)
        panel.render(state, theme: theme, showsGlobe: needsInputModeSwitchKey)

        let showsPanel = state != .idle
        keyboardView.isUserInteractionEnabled = !showsPanel
        bar.isUserInteractionEnabled = !showsPanel
        if showsPanel { stopDeleteRepeat() }
        if showsPanel { panel.isHidden = false }

        let changes = {
            self.panel.alpha = showsPanel ? 1 : 0
            self.bar.alpha = showsPanel ? 0 : 1
            self.keyboardView.alpha = showsPanel ? 0 : 1
        }
        let completion: (Bool) -> Void = { [weak self] _ in
            guard let self, self.dictation.state == .idle else { return }
            self.panel.isHidden = true
        }
        if animated {
            UIView.animate(withDuration: 0.18, delay: 0, options: .beginFromCurrentState, animations: changes, completion: completion)
        } else {
            changes()
            completion(true)
        }
    }

    private func openSettings() {
        guard let url = URL(string: UIApplication.openSettingsURLString) else { return }
        open(url) { _ in }
    }

    /// iOS supports `NSExtensionContext.open` only for some extension types, so this walks
    /// the responder chain first. See the App Store note in `docs/HANDOFF.md`.
    private func open(_ url: URL, completion: @escaping (Bool) -> Void) {
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                application.open(url, options: [:], completionHandler: completion)
                return
            }
            responder = current.next
        }
        guard let context = extensionContext else {
            completion(false)
            return
        }
        context.open(url, completionHandler: completion)
    }

    private func reloadPage() {
        guard let page = layoutFile?.pages[pageID] else { return }
        let showsGlobe = needsInputModeSwitchKey
        renderedGlobe = showsGlobe
        keyboardView.configure(page: page, showsGlobe: showsGlobe, theme: theme, isCompact: isCompact) { [weak self] spec in
            self?.face(for: spec) ?? KeyFace(title: nil, symbol: nil, style: .function, accessibilityLabel: "")
        }
        updateMetrics()
    }

    private func face(for spec: KeySpec) -> KeyFace {
        switch spec.action {
        case .character(let output, let shifted, let caps):
            let title: String
            switch shift {
            case .off: title = output
            case .once: title = isLettersPage ? shifted : output
            case .locked: title = isLettersPage ? caps : output
            }
            return KeyFace(title: title, symbol: nil, style: .character, accessibilityLabel: title)
        case .shift:
            let symbol = shift == .locked ? "capslock.fill" : (shift == .once ? "shift.fill" : "shift")
            return KeyFace(title: nil, symbol: symbol, style: shift == .off ? .function : .functionActive, accessibilityLabel: "Shift")
        case .delete:
            return KeyFace(title: nil, symbol: "delete.left", style: .function, accessibilityLabel: "Ջնջել")
        case .space:
            let label = layoutFile?.pages[pageID]?.spaceLabel ?? ""
            return KeyFace(title: label, symbol: nil, style: .character, accessibilityLabel: label)
        case .globe:
            return KeyFace(title: nil, symbol: "globe", style: .function, accessibilityLabel: "Հաջորդ ստեղնաշարը")
        case .returnKey:
            return returnFace
        case .page:
            let title = resolvedLabel(spec.label)
            return KeyFace(title: title, symbol: nil, style: .function, accessibilityLabel: title)
        }
    }

    private func resolvedLabel(_ label: String?) -> String {
        guard label == "@letters" else { return label ?? "" }
        return lettersPageID == "armenian" ? "ԱԲԳ" : "ABC"
    }

    private var returnFace: KeyFace {
        let title: String?
        switch textDocumentProxy.returnKeyType ?? .default {
        case .go: title = "Գնալ"
        case .google, .search, .yahoo: title = "Որոնել"
        case .join: title = "Միանալ"
        case .next: title = "Հաջորդը"
        case .route: title = "Երթուղի"
        case .send: title = "Ուղարկել"
        case .done: title = "Պատրաստ է"
        case .continue: title = "Շարունակել"
        case .emergencyCall: title = "SOS"
        default: title = nil
        }
        if let title {
            return KeyFace(title: title, symbol: nil, style: .primary, accessibilityLabel: title)
        }
        return KeyFace(title: nil, symbol: "return", style: .function, accessibilityLabel: "Նոր տող")
    }

    private var isLettersPage: Bool {
        layoutFile?.letterPages.contains(pageID) ?? false
    }

    // MARK: - Keys

    private func keyDown(_ spec: KeySpec) {
        playFeedback()
        switch spec.action {
        case .delete:
            deleteBackward()
            startDeleteRepeat()
        case .shift:
            tapShift()
        default:
            break
        }
    }

    private func keyUp(_ spec: KeySpec) {
        switch spec.action {
        case .character(let output, let shifted, let caps):
            insert(output: output, shifted: shifted, caps: caps)
        case .space:
            insertSpace()
        case .returnKey:
            textDocumentProxy.insertText("\n")
            updateAutoShift()
        case .page(let target):
            switchPage(to: target)
        case .delete:
            stopDeleteRepeat()
        case .shift, .globe:
            break
        }
    }

    private func insert(output: String, shifted: String, caps: String) {
        guard isLettersPage else {
            textDocumentProxy.insertText(output)
            return
        }
        switch shift {
        case .off:
            textDocumentProxy.insertText(output)
        case .once:
            textDocumentProxy.insertText(shifted)
            setShift(.off)
        case .locked:
            textDocumentProxy.insertText(caps)
        }
    }

    private func insertSpace() {
        let now = Date()
        defer { lastSpaceTap = now }

        // Double-space ends the sentence, with the Armenian full stop on Armenian pages.
        if now.timeIntervalSince(lastSpaceTap) < 0.4,
           let before = textDocumentProxy.documentContextBeforeInput,
           before.hasSuffix(" "),
           let previous = before.dropLast().last,
           previous.isLetter || previous.isNumber || "՛՜՞".contains(previous) {
            // Armenian stress and question marks sit on a word's last vowel, as in «ինչու՞».
            textDocumentProxy.deleteBackward()
            textDocumentProxy.insertText(lettersPageID == "armenian" ? "։ " : ". ")
            lastSpaceTap = .distantPast
        } else {
            textDocumentProxy.insertText(" ")
        }
        updateAutoShift()
    }

    private func switchPage(to target: String) {
        let resolved = target == "@letters" ? lettersPageID : target
        guard layoutFile?.pages[resolved] != nil else { return }
        pageID = resolved
        if layoutFile?.letterPages.contains(resolved) == true {
            lettersPageID = resolved
            UserDefaults.standard.set(resolved, forKey: Self.lettersPageKey)
        }
        shift = .off
        reloadPage()
        updateAutoShift()
    }

    // MARK: - Shift

    private func tapShift() {
        let now = Date()
        defer { lastShiftTap = now }
        switch shift {
        case .off:
            setShift(.once)
        case .once:
            setShift(now.timeIntervalSince(lastShiftTap) < 0.35 ? .locked : .off)
        case .locked:
            setShift(.off)
        }
    }

    private func setShift(_ newValue: ShiftState) {
        guard shift != newValue else { return }
        shift = newValue
        keyboardView.refreshFaces()
    }

    private func updateAutoShift() {
        guard isLettersPage, shift != .locked else { return }
        setShift(shouldAutoCapitalize ? .once : .off)
    }

    private var shouldAutoCapitalize: Bool {
        let before = textDocumentProxy.documentContextBeforeInput ?? ""
        switch textDocumentProxy.autocapitalizationType ?? .sentences {
        case .none:
            return false
        case .allCharacters:
            return true
        case .words:
            return before.isEmpty || before.last?.isWhitespace == true
        case .sentences:
            fallthrough
        @unknown default:
            if before.isEmpty || before.last?.isNewline == true { return true }
            guard before.last == " ",
                  let last = before.trimmingCharacters(in: .whitespaces).last
            else { return false }
            return "։.?!…".contains(last)
        }
    }

    // MARK: - Delete repeat

    private func deleteBackward() {
        textDocumentProxy.deleteBackward()
        updateAutoShift()
    }

    private func startDeleteRepeat() {
        stopDeleteRepeat()
        deleteCount = 0
        let timer = Timer(timeInterval: 0.42, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleDeleteTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        deleteTimer = timer
    }

    private func scheduleDeleteTick() {
        deleteBackward()
        deleteCount += 1
        // Holding longer deletes faster.
        let interval = deleteCount > 18 ? 0.035 : 0.085
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.scheduleDeleteTick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        deleteTimer = timer
    }

    private func stopDeleteRepeat() {
        deleteTimer?.invalidate()
        deleteTimer = nil
    }

    // MARK: - Feedback and status

    private func playFeedback() {
        UIDevice.current.playInputClick()
        // iOS delivers keyboard haptics only with Full Access.
        if hasFullAccess {
            haptics.impactOccurred()
            haptics.prepare()
        }
    }

    private func reportStatus() {
        guard hasFullAccess, let channel = SharedChannel() else { return }
        try? channel.write(KeyboardStatus(hasFullAccess: true, lastSeen: Date()), to: .keyboardStatus)
        DarwinNotifier.shared.post(AppIdentifiers.keyboardStatusNotification)
    }
}

private struct NoTextTarget: LiveTextTarget {
    var contextBeforeCursor: String? { nil }
    func insert(_ text: String) {}
    func deleteBackward() {}
}
