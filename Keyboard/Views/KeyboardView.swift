import UIKit

/// Lays out the key grid and turns touches into key events.
/// Every point maps to the nearest key, so there are no dead zones between keys.
final class KeyboardView: UIView {
    var onKeyDown: ((KeySpec) -> Void)?
    var onKeyUp: ((KeySpec) -> Void)?
    var onKeyCancelled: ((KeySpec) -> Void)?
    /// The system next-keyboard control must be a real UIControl.
    let globeButton = UIButton(type: .custom)
    /// How far above this view the key popups may extend.
    var popupTopAllowance: CGFloat = 0

    private var rows: [[KeyCapView]] = []
    private var activeTouches: [UITouch: KeyCapView] = [:]
    private let popup = KeyPopupView()
    private var theme = KeyboardTheme.light
    private var isCompact = false
    private var faceProvider: ((KeySpec) -> KeyFace)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .clear
        clipsToBounds = false
        addSubview(globeButton)
        addSubview(popup)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func configure(page: KeyboardPage, showsGlobe: Bool, theme: KeyboardTheme, isCompact: Bool, face: @escaping (KeySpec) -> KeyFace) {
        rows.flatMap { $0 }.forEach { $0.removeFromSuperview() }
        activeTouches.removeAll()
        popup.hide()
        faceProvider = face

        rows = page.rows.map { row in
            row.filter { showsGlobe || $0.action != .globe }.map { spec in
                let key = KeyCapView(spec: spec)
                insertSubview(key, belowSubview: globeButton)
                return key
            }
        }
        globeButton.isHidden = !showsGlobe
        apply(theme: theme, isCompact: isCompact)
        setNeedsLayout()
    }

    func apply(theme: KeyboardTheme, isCompact: Bool) {
        self.theme = theme
        self.isCompact = isCompact
        refreshFaces()
        setNeedsLayout()
    }

    func refreshFaces() {
        guard let faceProvider else { return }
        for key in rows.flatMap({ $0 }) {
            key.apply(face: faceProvider(key.spec), theme: theme, isCompact: isCompact)
        }
    }

    // MARK: - Layout

    override func layoutSubviews() {
        super.layoutSubviews()
        guard !rows.isEmpty else { return }

        let horizontalGap: CGFloat = isCompact ? 5 : 5
        let verticalGap: CGFloat = isCompact ? 5 : 10
        let insets = safeAreaInsets
        let side = 3 + insets.left
        let contentWidth = bounds.width - insets.left - insets.right - 6
        let rowHeight = (bounds.height - 4 - verticalGap * CGFloat(rows.count - 1)) / CGFloat(rows.count)

        let maxUnits = rows
            .filter { row in !row.contains { $0.spec.isFlexible } }
            .map { row in row.reduce(0) { $0 + $1.spec.width } }
            .max() ?? 10
        let unit = contentWidth / maxUnits

        for (rowIndex, row) in rows.enumerated() {
            let fixed = row.filter { !$0.spec.isFlexible }.reduce(CGFloat(0)) { $0 + $1.spec.width }
            let flexCount = CGFloat(row.filter(\.spec.isFlexible).count)
            let flexWidth = flexCount > 0 ? max(1, maxUnits - fixed) / flexCount : 0
            let total = fixed + flexWidth * flexCount

            var x = side + (contentWidth - total * unit) / 2
            let y = 2 + CGFloat(rowIndex) * (rowHeight + verticalGap)
            for key in row {
                let width = (key.spec.isFlexible ? flexWidth : key.spec.width) * unit
                key.frame = CGRect(x: x + horizontalGap / 2, y: y, width: width - horizontalGap, height: rowHeight)
                if key.spec.action == .globe { globeButton.frame = key.frame }
                x += width
            }
        }
    }

    // MARK: - Touches

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let key = key(at: touch.location(in: self)) else { continue }
            activeTouches[touch] = key
            press(key)
            onKeyDown?(key.spec)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let current = activeTouches[touch],
                  let next = key(at: touch.location(in: self)),
                  next !== current,
                  isSlidable(current.spec), isSlidable(next.spec)
            else { continue }
            current.isPressed = false
            activeTouches[touch] = next
            press(next)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let key = activeTouches.removeValue(forKey: touch) else { continue }
            release(key)
            onKeyUp?(key.spec)
        }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let key = activeTouches.removeValue(forKey: touch) else { continue }
            release(key)
            onKeyCancelled?(key.spec)
        }
    }

    private func press(_ key: KeyCapView) {
        key.isPressed = true
        guard case .character = key.spec.action, let title = faceProvider?(key.spec).title else {
            popup.hide()
            return
        }
        popup.show(
            title: title,
            keyFrame: key.frame,
            limits: CGRect(x: 0, y: -popupTopAllowance, width: bounds.width, height: bounds.height + popupTopAllowance),
            theme: theme
        )
    }

    private func release(_ key: KeyCapView) {
        key.isPressed = false
        if activeTouches.isEmpty {
            popup.hide()
        } else if let latest = activeTouches.values.first(where: { if case .character = $0.spec.action { return true } else { return false } }) {
            press(latest)
        } else {
            popup.hide()
        }
    }

    private func isSlidable(_ spec: KeySpec) -> Bool {
        if case .character = spec.action { return true }
        return false
    }

    private func key(at point: CGPoint) -> KeyCapView? {
        let row = rows.min { lhs, rhs in
            distance(point.y, to: lhs.first?.frame ?? .zero, vertical: true) <
                distance(point.y, to: rhs.first?.frame ?? .zero, vertical: true)
        }
        return row?.min { lhs, rhs in
            distance(point.x, to: lhs.frame, vertical: false) < distance(point.x, to: rhs.frame, vertical: false)
        }
    }

    private func distance(_ value: CGFloat, to frame: CGRect, vertical: Bool) -> CGFloat {
        let low = vertical ? frame.minY : frame.minX
        let high = vertical ? frame.maxY : frame.maxX
        if value < low { return low - value }
        if value > high { return value - high }
        return 0
    }
}
