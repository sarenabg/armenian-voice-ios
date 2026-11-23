import UIKit

enum KeyStyle: Equatable {
    case character
    case function
    case functionActive
    case primary
}

struct KeyFace: Equatable {
    var title: String?
    var symbol: String?
    var style: KeyStyle
    var accessibilityLabel: String
}

final class KeyCapView: UIView {
    let spec: KeySpec

    private let label = UILabel()
    private let icon = UIImageView()
    private var face = KeyFace(title: nil, symbol: nil, style: .character, accessibilityLabel: "")
    private var theme = KeyboardTheme.light
    private var isCompact = false

    var isPressed = false {
        didSet { if isPressed != oldValue { applyColors() } }
    }

    init(spec: KeySpec) {
        self.spec = spec
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isAccessibilityElement = true
        accessibilityTraits = .keyboardKey
        layer.cornerRadius = 8
        layer.cornerCurve = .continuous
        layer.shadowOffset = CGSize(width: 0, height: 1)
        layer.shadowRadius = 0
        layer.shadowOpacity = 1

        label.textAlignment = .center
        label.adjustsFontSizeToFitWidth = true
        label.minimumScaleFactor = 0.55
        label.baselineAdjustment = .alignCenters
        icon.contentMode = .center
        addSubview(label)
        addSubview(icon)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func apply(face: KeyFace, theme: KeyboardTheme, isCompact: Bool) {
        self.face = face
        self.theme = theme
        self.isCompact = isCompact
        accessibilityLabel = face.accessibilityLabel

        label.text = face.title
        label.isHidden = face.title == nil
        icon.isHidden = face.symbol == nil
        if let symbol = face.symbol {
            icon.image = UIImage(
                systemName: symbol,
                withConfiguration: UIImage.SymbolConfiguration(pointSize: isCompact ? 15 : 17, weight: .regular)
            )
        }

        let isLetter = face.style == .character && (face.title?.count ?? 0) <= 2
        label.font = isLetter
            ? .systemFont(ofSize: isCompact ? 19 : 23, weight: .regular)
            : .systemFont(ofSize: isCompact ? 13 : 15, weight: .regular)
        applyColors()
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 1.5, dy: 0)
        icon.frame = bounds
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
    }

    private func applyColors() {
        let background: UIColor
        var foreground = theme.text
        switch face.style {
        case .character:
            background = isPressed ? theme.characterKeyPressed : theme.characterKey
        case .function:
            background = isPressed ? theme.functionKeyPressed : theme.functionKey
        case .functionActive:
            background = theme.functionKeyPressed
        case .primary:
            background = isPressed ? theme.accent.withAlphaComponent(0.75) : theme.accent
            foreground = theme.onAccent
        }
        backgroundColor = background
        label.textColor = foreground
        icon.tintColor = foreground
        layer.shadowColor = theme.keyShadow.cgColor
    }
}
