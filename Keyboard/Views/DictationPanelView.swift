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

        let margins = safeAreaLayoutGuide
        NSLayoutConstraint.activate([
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
            indicator.widthAnchor.constraint(equalToConstant: 132),
            indicator.heightAnchor.constraint(equalToConstant: 42),
            waveform.widthAnchor.constraint(equalToConstant: 118),
            waveform.heightAnchor.constraint(equalToConstant: 40),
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
        case .recording(let preview):
            title = "Լսում եմ…"
            detail = Self.previewTail(preview)
            isListening = true
            showsConfirm = true
        case .finalizing(let preview):
            title = "Մշակում եմ…"
            detail = Self.previewTail(preview)
            isBusy = true
        case .finished:
            title = "Պատրաստ է"
            icon = "checkmark.circle.fill"
            iconColor = .systemGreen
            showsCancel = false
        case .needsFullAccess:
            title = "Մի քայլ է մնացել"
            detail = "Ձայնով գրելու համար միացրեք Full Access-ը"
            icon = "lock.fill"
            action = "Բացել Կարգավորումները"
        case .needsApp:
            title = "Միացրեք ձայնային ռեժիմը"
            detail = "Բացեք Armenian Voice-ը, հետո վերադարձեք այստեղ"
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

        waveform.tintColor = theme.text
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

    /// The end of the live preview, which is the part the user is saying now.
    private static func previewTail(_ text: String, limit: Int = 72) -> String? {
        guard !text.isEmpty else { return nil }
        guard text.count > limit else { return text }
        let tail = text.suffix(limit)
        let wordStart = tail.firstIndex(of: " ").map { tail.index(after: $0) } ?? tail.startIndex
        return "…" + tail[wordStart...]
    }

    @objc private func cancelTapped() { onCancel?() }
    @objc private func confirmTapped() { onConfirm?() }
    @objc private func actionTapped() { onAction?() }
}

/// Pulsing bars while listening. This shows state only, not the real input level.
private final class PanelWaveformView: UIView {
    private let heights: [CGFloat] = [0.3, 0.5, 0.75, 0.55, 0.9, 1, 0.9, 0.55, 0.75, 0.5, 0.3]
    private var bars: [CALayer] = []

    var isAnimating = false {
        didSet {
            guard isAnimating != oldValue else { return }
            isHidden = !isAnimating
            updateAnimation()
        }
    }

    override var tintColor: UIColor! {
        didSet { bars.forEach { $0.backgroundColor = tintColor.cgColor } }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isHidden = true
        bars = heights.map { _ in
            let bar = CALayer()
            bar.cornerRadius = 2
            layer.addSublayer(bar)
            return bar
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width: CGFloat = 4
        let gap = (bounds.width - width * CGFloat(bars.count)) / CGFloat(bars.count - 1)
        for (index, bar) in bars.enumerated() {
            bar.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height * heights[index])
            bar.position = CGPoint(x: width / 2 + CGFloat(index) * (width + gap), y: bounds.midY)
        }
        updateAnimation()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        updateAnimation()
    }

    private func updateAnimation() {
        for (index, bar) in bars.enumerated() {
            bar.removeAnimation(forKey: "pulse")
            guard isAnimating, window != nil, !UIAccessibility.isReduceMotionEnabled else { continue }
            let pulse = CABasicAnimation(keyPath: "transform.scale.y")
            pulse.fromValue = 0.35
            pulse.toValue = 1
            pulse.duration = 0.38 + Double(index % 4) * 0.08
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timeOffset = Double(index) * 0.11
            bar.add(pulse, forKey: "pulse")
        }
    }
}
