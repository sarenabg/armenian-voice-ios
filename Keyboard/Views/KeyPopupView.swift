import UIKit

/// The enlarged letter shown above a pressed key.
final class KeyPopupView: UIView {
    private let shape = CAShapeLayer()
    private let label = UILabel()

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isHidden = true
        layer.addSublayer(shape)
        shape.shadowOffset = CGSize(width: 0, height: 1)
        shape.shadowRadius = 3
        shape.shadowOpacity = 0.3
        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.6
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// `keyFrame` and `limits` use the superview's coordinates.
    func show(title: String, keyFrame: CGRect, limits: CGRect, theme: KeyboardTheme) {
        let bubbleWidth = max(keyFrame.width * 1.5, keyFrame.width + 16)
        let bubbleHeight = min(keyFrame.height * 1.2, 56)
        let overlap: CGFloat = 8

        var bubble = CGRect(
            x: keyFrame.midX - bubbleWidth / 2,
            y: keyFrame.minY - bubbleHeight + overlap - 6,
            width: bubbleWidth,
            height: bubbleHeight
        )
        bubble.origin.x = min(max(bubble.minX, limits.minX), limits.maxX - bubble.width)
        bubble.origin.y = max(bubble.minY, limits.minY)

        let container = bubble.union(keyFrame)
        frame = container

        let localBubble = bubble.offsetBy(dx: -container.minX, dy: -container.minY)
        let localKey = keyFrame.offsetBy(dx: -container.minX, dy: -container.minY)

        let path = UIBezierPath(roundedRect: localBubble, cornerRadius: 11)
        path.append(UIBezierPath(roundedRect: localKey, cornerRadius: 8))
        let neck = UIBezierPath()
        neck.move(to: CGPoint(x: localBubble.minX + 4, y: localBubble.maxY - 6))
        neck.addLine(to: CGPoint(x: localBubble.maxX - 4, y: localBubble.maxY - 6))
        neck.addLine(to: CGPoint(x: localKey.maxX, y: localKey.minY + 8))
        neck.addLine(to: CGPoint(x: localKey.minX, y: localKey.minY + 8))
        neck.close()
        path.append(neck)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.frame = bounds
        shape.path = path.cgPath
        shape.shadowPath = path.cgPath
        shape.fillColor = theme.popup.cgColor
        shape.shadowColor = UIColor.black.cgColor
        CATransaction.commit()

        label.frame = localBubble.insetBy(dx: 3, dy: 2)
        label.font = .systemFont(ofSize: min(34, bubbleHeight * 0.68), weight: .regular)
        label.textColor = theme.text
        label.text = title
        isHidden = false
    }

    func hide() {
        isHidden = true
    }
}
