import UIKit

/// Replaces the keys during dictation and whenever voice needs the user's attention.
final class DictationPanelView: UIView {
    var onCancel: (() -> Void)?
    var onConfirm: (() -> Void)?
    var onAction: (() -> Void)?
    let globeButton = UIButton(type: .system)

    private let closeButton = UIButton(type: .system)
    private let confirmButton = UIButton(type: .system)
    private let actionButton = UIButton(type: .system)
    private let waveform = PanelWaveformView()
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let iconView = UIImageView()
    private let titleLabel = UILabel()
    private let detailLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)

        configureRound(closeButton, symbol: "xmark", label: "Չեղարկել", action: #selector(cancelTapped))
        configureRound(confirmButton, symbol: "checkmark", label: "Ավարտել", action: #selector(confirmTapped))
        configureRound(globeButton, symbol: "globe", label: "Հաջորդ ստեղնաշարը", action: nil)
        closeButton.accessibilityIdentifier = "dictationCancel"
        confirmButton.accessibilityIdentifier = "dictationConfirm"

        actionButton.addTarget(self, action: #selector(actionTapped), for: .touchUpInside)
        actionButton.accessibilityIdentifier = "dictationAction"

        titleLabel.font = .systemFont(ofSize: 14, weight: .medium)
        titleLabel.textAlignment = .center
        titleLabel.adjustsFontSizeToFitWidth = true
        titleLabel.minimumScaleFactor = 0.8

        detailLabel.font = .systemFont(ofSize: 13)
        detailLabel.textAlignment = .center
        detailLabel.numberOfLines = 2

        iconView.contentMode = .scaleAspectFit
        iconView.preferredSymbolConfiguration = UIImage.SymbolConfiguration(pointSize: 26, weight: .semibold)

        let indicator = UIView()
        [waveform, spinner, iconView].forEach { view in
            view.translatesAutoresizingMaskIntoConstraints = false
            indicator.addSubview(view)
            NSLayoutConstraint.activate([
                view.centerXAnchor.constraint(equalTo: indicator.centerXAnchor),
                view.centerYAnchor.constraint(equalTo: indicator.centerYAnchor)
            ])
        }

        let stack = UIStackView(arrangedSubviews: [indicator, titleLabel, detailLabel, actionButton])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 7
        stack.setCustomSpacing(12, after: detailLabel)
        stack.translatesAutoresizingMaskIntoConstraints = false

        [stack, closeButton, confirmButton, globeButton].forEach {
            $0.translatesAutoresizingMaskIntoConstraints = false
            addSubview($0)
        }

        // Wide on most phones, and it gives way to the buttons on the smallest ones.
        let indicatorWidth = indicator.widthAnchor.constraint(equalToConstant: 232)
        indicatorWidth.priority = .defaultHigh

        let margins = safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            indicatorWidth,
            closeButton.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            closeButton.leadingAnchor.constraint(equalTo: margins.leadingAnchor, constant: 10),
            confirmButton.topAnchor.constraint(equalTo: topAnchor, constant: 8),
            confirmButton.trailingAnchor.constraint(equalTo: margins.trailingAnchor, constant: -10),
            globeButton.leadingAnchor.constraint(equalTo: margins.leadingAnchor, constant: 10),
            globeButton.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: closeButton.trailingAnchor, constant: 8),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: confirmButton.leadingAnchor, constant: -8),
            indicator.heightAnchor.constraint(equalToConstant: 56),
            waveform.widthAnchor.constraint(equalTo: indicator.widthAnchor),
            waveform.heightAnchor.constraint(equalToConstant: 54),
            actionButton.heightAnchor.constraint(equalToConstant: 40)
        ] + [closeButton, confirmButton, globeButton].flatMap { button in
            [button.widthAnchor.constraint(equalToConstant: 40), button.heightAnchor.constraint(equalToConstant: 40)]
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private func configureRound(_ button: UIButton, symbol: String, label: String, action: Selector?) {
        var configuration = UIButton.Configuration.filled()
        configuration.cornerStyle = .capsule
        configuration.image = UIImage(
            systemName: symbol,
            withConfiguration: UIImage.SymbolConfiguration(pointSize: 15, weight: .bold)
        )
        button.configuration = configuration
        button.accessibilityLabel = label
        if let action { button.addTarget(self, action: action, for: .touchUpInside) }
    }

    private func paint(_ button: UIButton, background: UIColor, foreground: UIColor) {
        button.configuration?.baseBackgroundColor = background
        button.configuration?.baseForegroundColor = foreground
    }

    func render(_ state: DictationClient.UIState, theme: KeyboardTheme, showsGlobe: Bool) {
        var title = ""
        var detail: String?
        var icon: String?
        var iconColor = theme.secondaryText
        var isListening = false
        var isBusy = false
        var showsCancel = true
        var showsConfirm = false
        var action: String?

        switch state {
        case .idle:
            showsCancel = false
        case .connecting:
            title = "Միանում է…"
            isBusy = true
            showsConfirm = true
        case .recording:
            // Live guesses can be wrong, so only the final text is ever shown.
            title = "Լսում եմ…"
            isListening = true
            showsConfirm = true
        case .finalizing:
            title = "Մշակում եմ…"
            isBusy = true
        case .editing:
            title = "Խմբագրում եմ…"
            isBusy = true
        case .finished:
            title = "Պատրաստ է"
            icon = "checkmark.circle.fill"
            iconColor = .systemGreen
            showsCancel = false
        case .needsFullAccess:
            title = "Մի քայլ է մնացել"
            detail = "Կարգավորումներ › Ընդհանուր › Ստեղնաշար › Ստեղնաշարեր բաժնում միացրեք Full Access-ը"
            icon = "lock.fill"
            action = "Կրկին փորձել"
        case .needsConsent:
            title = "Մի քայլ է մնացել"
            detail = "Բացեք Armenian Voice Typing-ը և թույլատրեք ձայնի մշակումը"
            icon = "hand.raised.fill"
            action = "Կրկին փորձել"
        case .needsApp:
            title = "Միացրեք ձայնային ռեժիմը"
            detail = "Բացեք Armenian Voice Typing-ը, հետո վերադարձեք այստեղ"
            icon = "arrow.up.forward.app"
            action = "Կրկին փորձել"
        case .error(let message):
            title = message
            icon = "exclamationmark.triangle.fill"
            iconColor = .systemOrange
            action = "Կրկնել"
        }

        titleLabel.text = title
        titleLabel.textColor = theme.text
        detailLabel.text = detail
        detailLabel.textColor = theme.secondaryText
        detailLabel.isHidden = detail == nil

        iconView.isHidden = icon == nil
        iconView.image = icon.flatMap { UIImage(systemName: $0) }
        iconView.tintColor = iconColor

        waveform.isAnimating = isListening
        spinner.color = theme.secondaryText
        if isBusy { spinner.startAnimating() } else { spinner.stopAnimating() }

        closeButton.isHidden = !showsCancel
        paint(closeButton, background: theme.functionKey, foreground: theme.text)

        confirmButton.isHidden = !showsConfirm
        paint(confirmButton, background: theme.accent, foreground: theme.onAccent)

        globeButton.isHidden = !showsGlobe
        paint(globeButton, background: .clear, foreground: theme.text)

        actionButton.isHidden = action == nil
        if let action {
            var configuration = UIButton.Configuration.filled()
            configuration.cornerStyle = .capsule
            configuration.baseBackgroundColor = theme.accent
            configuration.baseForegroundColor = theme.onAccent
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20)
            var attributes = AttributeContainer()
            attributes.font = UIFont.systemFont(ofSize: 15, weight: .semibold)
            configuration.attributedTitle = AttributedString(action, attributes: attributes)
            actionButton.configuration = configuration
        }
    }

    /// The message on screen, for VoiceOver.
    var statusText: String {
        [titleLabel.text, detailLabel.isHidden ? nil : detailLabel.text]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
            .joined(separator: ". ")
    }

    func setAudioLevel(_ level: Float) {
        waveform.push(level: level)
    }

    @objc private func cancelTapped() { onCancel?() }
    @objc private func confirmTapped() { onConfirm?() }
    @objc private func actionTapped() { onAction?() }
}

/// A row of bars driven by the real microphone level. Silence stays low and calm, and the
/// bars jump as soon as the user speaks. The motion runs at the screen's frame rate, so it
/// stays fluid between loudness updates.
private final class PanelWaveformView: UIView {
    private static let barCount = 31
    private static let barWidth: CGFloat = 3
    private static let restHeight: CGFloat = 0.07
    /// Used on the app route, which sends no level, to show that voice is on.
    private static let activeWithoutLevel: CGFloat = 0.3

    private let gradient = CAGradientLayer()
    private let barMask = CALayer()
    private var bars: [CALayer] = []
    private var shownHeights = [CGFloat](repeating: PanelWaveformView.restHeight, count: PanelWaveformView.barCount)
    private var heardLevel: CGFloat = 0
    private var level: CGFloat = 0
    private var phase: CGFloat = 0
    private var lastFrame: CFTimeInterval = 0
    private var hasLiveLevel = false
    private var displayLink: CADisplayLink?

    var isAnimating = false {
        didSet {
            guard isAnimating != oldValue else { return }
            isHidden = !isAnimating
            if !isAnimating { reset() }
            updateDisplayLink()
        }
    }

    func push(level newLevel: Float) {
        guard isAnimating else { return }
        hasLiveLevel = true
        // Lifts quiet speech so normal talking fills the bars.
        heardLevel = pow(CGFloat(max(0, min(newLevel, 1))), 0.7)
    }

    private func reset() {
        hasLiveLevel = false
        heardLevel = 0
        level = 0
        lastFrame = 0
        shownHeights = [CGFloat](repeating: Self.restHeight, count: Self.barCount)
        setNeedsLayout()
    }

    private func updateDisplayLink() {
        let shouldRun = isAnimating && window != nil && !UIAccessibility.isReduceMotionEnabled
        if shouldRun, displayLink == nil {
            let link = CADisplayLink(target: self, selector: #selector(step(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.add(to: .main, forMode: .common)
            displayLink = link
        } else if !shouldRun {
            displayLink?.invalidate()
            displayLink = nil
            lastFrame = 0
        }
    }

    /// The share of the gap to close this frame, independent of the frame rate.
    private static func easing(_ rate: CGFloat, _ elapsed: CGFloat) -> CGFloat {
        1 - exp(-rate * elapsed)
    }

    @objc private func step(_ link: CADisplayLink) {
        let elapsed = lastFrame == 0 ? 1 / 60 : CGFloat(min(max(link.targetTimestamp - lastFrame, 1 / 120), 1 / 20))
        lastFrame = link.targetTimestamp

        let input = hasLiveLevel ? heardLevel : Self.activeWithoutLevel
        level += (input - level) * Self.easing(input > level ? 38 : 10, elapsed)
        phase += elapsed * (5 + 15 * level)

        for index in shownHeights.indices {
            let position = CGFloat(index)
            let spread = 2 * position / CGFloat(Self.barCount - 1) - 1
            let bell = 0.2 + 0.8 * pow(max(0, cos(spread * .pi / 2)), 1.5)
            let ripple = 0.5 + 0.5 * (
                0.55 * sin(phase + position * 0.62)
                    + 0.3 * sin(phase * 1.71 - position * 0.97)
                    + 0.15 * sin(phase * 2.63 + position * 1.83)
            )
            let voice = level * bell * (0.28 + 0.72 * ripple)
            let target = Self.restHeight + 0.04 * ripple + (1 - Self.restHeight - 0.04) * voice
            shownHeights[index] += (target - shownHeights[index]) * Self.easing(target > shownHeights[index] ? 50 : 18, elapsed)
        }
        layoutBars()
    }

    private func layoutBars() {
        guard bounds.width > 0 else { return }
        let count = CGFloat(Self.barCount)
        let gap = (bounds.width - Self.barWidth * count) / (count - 1)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        barMask.frame = bounds
        for (index, bar) in bars.enumerated() {
            let height = max(Self.barWidth, bounds.height * shownHeights[index])
            bar.bounds = CGRect(x: 0, y: 0, width: Self.barWidth, height: height)
            bar.position = CGPoint(
                x: Self.barWidth / 2 + CGFloat(index) * (Self.barWidth + gap),
                y: bounds.midY
            )
        }
        CATransaction.commit()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        isUserInteractionEnabled = false

        let rose = UIColor(red: 0.882, green: 0.114, blue: 0.282, alpha: 1)
        let coral = UIColor(red: 0.976, green: 0.325, blue: 0.235, alpha: 1)
        let amber = UIColor(red: 1, green: 0.624, blue: 0.263, alpha: 1)
        gradient.colors = [rose, coral, amber, coral, rose].map(\.cgColor)
        gradient.startPoint = CGPoint(x: 0, y: 0.5)
        gradient.endPoint = CGPoint(x: 1, y: 0.5)
        gradient.mask = barMask
        layer.addSublayer(gradient)

        bars = (0..<Self.barCount).map { _ in
            let bar = CALayer()
            bar.backgroundColor = UIColor.black.cgColor
            bar.cornerRadius = Self.barWidth / 2
            barMask.addSublayer(bar)
            return bar
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutBars()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateDisplayLink()
    }
}
