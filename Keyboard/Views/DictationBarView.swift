import UIKit

/// The strip above the keys: a voice pill that fills the row, and makes room for word
/// suggestions while the user types.
final class DictationBarView: UIView {
    var onPrimaryTap: (() -> Void)?
    var onSuggestionTap: ((String) -> Void)?

    private enum Metrics {
        static let side: CGFloat = 6
        static let verticalInset: CGFloat = 3
        static let compactPillShare: CGFloat = 0.44
        static let compactPillMaxWidth: CGFloat = 190
        static let pillGap: CGFloat = 6
    }

    private let button = UIButton(type: .custom)
    private let mark = VoiceMarkView()
    private let titleLabel = UILabel()
    private let suggestionButtons = [UIButton(type: .custom), UIButton(type: .custom)]
    private let divider = UIView()
    private var suggestions: [String] = []

    override init(frame: CGRect) {
        super.init(frame: frame)

        for (index, suggestion) in suggestionButtons.enumerated() {
            suggestion.tag = index
            suggestion.alpha = 0
            suggestion.isHidden = true
            suggestion.accessibilityIdentifier = "suggestion\(index)"
            suggestion.titleLabel?.font = UIFont.systemFont(ofSize: 16)
            suggestion.titleLabel?.adjustsFontSizeToFitWidth = true
            suggestion.titleLabel?.minimumScaleFactor = 0.7
            suggestion.titleLabel?.lineBreakMode = .byTruncatingTail
            suggestion.addTarget(self, action: #selector(suggestionTapped(_:)), for: .touchUpInside)
            addSubview(suggestion)
        }
        divider.alpha = 0
        divider.isUserInteractionEnabled = false
        addSubview(divider)

        button.layer.cornerCurve = .continuous
        button.layer.shadowOpacity = 1
        button.layer.shadowRadius = 0
        button.layer.shadowOffset = CGSize(width: 0, height: 1)
        button.addTarget(self, action: #selector(primaryTapped), for: .touchUpInside)
        button.addTarget(self, action: #selector(pressBegan), for: [.touchDown, .touchDragEnter])
        button.addTarget(
            self,
            action: #selector(pressEnded),
            for: [.touchUpInside, .touchUpOutside, .touchDragExit, .touchCancel]
        )
        button.accessibilityIdentifier = "dictationButton"
        button.accessibilityLabel = "Սկսել թելադրումը"
        addSubview(button)

        titleLabel.text = "Խոսել"
        titleLabel.font = UIFont.systemFont(ofSize: 16, weight: .semibold)

        let content = UIStackView(arrangedSubviews: [mark, titleLabel])
        content.axis = .horizontal
        content.alignment = .center
        content.spacing = 8
        content.isUserInteractionEnabled = false
        content.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(content)

        NSLayoutConstraint.activate([
            content.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            content.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            mark.widthAnchor.constraint(equalToConstant: 24),
            mark.heightAnchor.constraint(equalToConstant: 24)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutRow()
    }

    func render(theme: KeyboardTheme) {
        button.backgroundColor = theme.characterKey
        button.layer.shadowColor = theme.keyShadow.resolvedColor(with: traitCollection).cgColor
        titleLabel.textColor = theme.text
        mark.render(background: theme.accent, bars: theme.onAccent)
        divider.backgroundColor = theme.secondaryText.withAlphaComponent(0.3)
        suggestionButtons.forEach { $0.setTitleColor(theme.text, for: .normal) }
    }

    /// Shows up to two suggestions. An empty list returns the pill to full width.
    func setSuggestions(_ words: [String]) {
        let next = Array(words.prefix(suggestionButtons.count))
        guard next != suggestions else { return }
        suggestions = next

        for (index, suggestion) in suggestionButtons.enumerated() {
            let word = index < next.count ? next[index] : nil
            if let word {
                suggestion.setTitle(word, for: .normal)
                suggestion.accessibilityLabel = word
                suggestion.isHidden = false
            }
            suggestion.isEnabled = word != nil
        }

        let changes = { [self] in
            layoutRow()
            for (index, suggestion) in suggestionButtons.enumerated() {
                suggestion.alpha = index < next.count ? 1 : 0
            }
            divider.alpha = next.count > 1 ? 1 : 0
        }
        let completion: (Bool) -> Void = { [weak self] _ in
            guard let self else { return }
            for (index, suggestion) in self.suggestionButtons.enumerated() {
                suggestion.isHidden = index >= self.suggestions.count
            }
        }
        guard window != nil, !UIAccessibility.isReduceMotionEnabled else {
            changes()
            completion(true)
            return
        }
        UIView.animate(
            withDuration: 0.26,
            delay: 0,
            usingSpringWithDamping: 0.9,
            initialSpringVelocity: 0,
            options: [.beginFromCurrentState, .allowUserInteraction],
            animations: changes,
            completion: completion
        )
    }

    private func layoutRow() {
        let area = bounds
            .inset(by: safeAreaInsets)
            .insetBy(dx: Metrics.side, dy: Metrics.verticalInset)
        guard area.width > 0, area.height > 0 else { return }

        let compactWidth = min(area.width * Metrics.compactPillShare, Metrics.compactPillMaxWidth)
        let pillWidth = suggestions.isEmpty ? area.width : compactWidth
        // Uses bounds and center because the press animation transforms the button.
        button.bounds = CGRect(x: 0, y: 0, width: pillWidth, height: area.height)
        button.center = CGPoint(x: area.maxX - pillWidth / 2, y: area.midY)
        button.layer.cornerRadius = area.height / 2

        let wordsWidth = area.width - compactWidth - Metrics.pillGap
        let slots = max(suggestions.count, 1)
        let slotWidth = wordsWidth / CGFloat(slots)
        for (index, suggestion) in suggestionButtons.enumerated() {
            let slot = min(index, slots - 1)
            suggestion.frame = CGRect(
                x: area.minX + CGFloat(slot) * slotWidth + 2,
                y: area.minY,
                width: slotWidth - 4,
                height: area.height
            )
        }
        divider.frame = CGRect(
            x: area.minX + slotWidth - 0.5,
            y: area.midY - 10,
            width: 1,
            height: 20
        )
    }

    @objc private func primaryTapped() {
        onPrimaryTap?()
    }

    @objc private func suggestionTapped(_ sender: UIButton) {
        guard sender.tag < suggestions.count else { return }
        onSuggestionTap?(suggestions[sender.tag])
    }

    @objc private func pressBegan() {
        setPressed(true)
    }

    @objc private func pressEnded() {
        setPressed(false)
    }

    private func setPressed(_ pressed: Bool) {
        let changes = { [button] in
            button.alpha = pressed ? 0.86 : 1
            if !UIAccessibility.isReduceMotionEnabled {
                button.transform = pressed ? CGAffineTransform(scaleX: 0.985, y: 0.94) : .identity
            }
        }
        UIView.animate(
            withDuration: pressed ? 0.08 : 0.18,
            delay: 0,
            options: [.beginFromCurrentState, .allowUserInteraction, .curveEaseOut],
            animations: changes
        )
    }
}

/// The app's voice mark: rounded sound bars inside a solid circle.
private final class VoiceMarkView: UIView {
    private let heights: [CGFloat] = [0.36, 0.72, 1, 0.72, 0.36]
    private let barWidth: CGFloat = 2.2
    private let barGap: CGFloat = 1.8
    private let maxBarHeight: CGFloat = 12
    private var bars: [CALayer] = []

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        bars = heights.map { _ in
            let bar = CALayer()
            bar.cornerRadius = barWidth / 2
            layer.addSublayer(bar)
            return bar
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = bounds.height / 2

        let count = CGFloat(bars.count)
        let totalWidth = count * barWidth + (count - 1) * barGap
        let startX = bounds.midX - totalWidth / 2 + barWidth / 2

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, bar) in bars.enumerated() {
            bar.bounds = CGRect(x: 0, y: 0, width: barWidth, height: maxBarHeight * heights[index])
            bar.position = CGPoint(x: startX + CGFloat(index) * (barWidth + barGap), y: bounds.midY)
        }
        CATransaction.commit()
    }

    func render(background: UIColor, bars barColor: UIColor) {
        backgroundColor = background
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bars.forEach { $0.backgroundColor = barColor.resolvedColor(with: traitCollection).cgColor }
        CATransaction.commit()
    }
}
