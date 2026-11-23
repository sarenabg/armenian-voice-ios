import UIKit

/// The strip above the keys: one wide voice button.
final class DictationBarView: UIView {
    var onPrimaryTap: (() -> Void)?

    private let button = UIButton(type: .custom)
    private let mark = VoiceMarkView()
    private let titleLabel = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)

        button.layer.cornerCurve = .circular
        button.addTarget(self, action: #selector(primaryTapped), for: .touchUpInside)
        button.addTarget(self, action: #selector(pressBegan), for: [.touchDown, .touchDragEnter])
        button.addTarget(
            self,
            action: #selector(pressEnded),
            for: [.touchUpInside, .touchUpOutside, .touchDragExit, .touchCancel]
        )
        button.accessibilityIdentifier = "dictationButton"
        button.accessibilityLabel = "Սկսել թելադրումը"
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)

        titleLabel.text = "Խոսել"
        titleLabel.font = UIFont.systemFont(ofSize: 16, weight: .semibold)

        let content = UIStackView(arrangedSubviews: [mark, titleLabel])
        content.axis = .horizontal
        content.alignment = .center
        content.spacing = 9
        content.isUserInteractionEnabled = false
        content.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(content)

        NSLayoutConstraint.activate([
            button.leadingAnchor.constraint(equalTo: safeAreaLayoutGuide.leadingAnchor, constant: 8),
            button.trailingAnchor.constraint(equalTo: safeAreaLayoutGuide.trailingAnchor, constant: -8),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
            button.heightAnchor.constraint(equalTo: heightAnchor, constant: -8),
            content.centerXAnchor.constraint(equalTo: button.centerXAnchor),
            content.centerYAnchor.constraint(equalTo: button.centerYAnchor),
            mark.widthAnchor.constraint(equalToConstant: 28),
            mark.heightAnchor.constraint(equalToConstant: 28)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func layoutSubviews() {
        super.layoutSubviews()
        button.layer.cornerRadius = button.bounds.height / 2
    }

    func render(theme: KeyboardTheme) {
        button.backgroundColor = theme.accent
        titleLabel.textColor = theme.onAccent
        mark.render(background: theme.onAccent, bars: theme.accent)
    }

    @objc private func primaryTapped() {
        onPrimaryTap?()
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
    private let barWidth: CGFloat = 2.5
    private let barGap: CGFloat = 2
    private let maxBarHeight: CGFloat = 14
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
