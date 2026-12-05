import SwiftUI
import UIKit

/// Armenian Voice's own palette and type. Change the app's look here.
enum Brand {
    static let paper = dynamic(light: (1, 0.976, 0.945), dark: (0.078, 0.055, 0.059))
    static let card = dynamic(light: (1, 1, 1), dark: (0.133, 0.094, 0.102))
    static let ink = dynamic(light: (0.129, 0.082, 0.102), dark: (1, 0.969, 0.925))
    static let muted = dynamic(light: (0.443, 0.380, 0.396), dark: (0.722, 0.659, 0.671))
    static let line = dynamic(light: (0.945, 0.898, 0.855), dark: (0.216, 0.165, 0.176))
    static let onAccent = dynamic(light: (1, 1, 1), dark: (0.165, 0.047, 0.075))

    static let pomegranate = Color(red: 0.847, green: 0.196, blue: 0.290)
    static let wine = Color(red: 0.494, green: 0.059, blue: 0.188)
    static let apricot = Color(red: 1, green: 0.753, blue: 0.471)
    static let glow = Color(red: 1, green: 0.616, blue: 0.361)
    static let cream = Color(red: 1, green: 0.969, blue: 0.925)

    private static func dynamic(
        light: (CGFloat, CGFloat, CGFloat),
        dark: (CGFloat, CGFloat, CGFloat)
    ) -> Color {
        Color(UIColor { traits in
            let value = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: value.0, green: value.1, blue: value.2, alpha: 1)
        })
    }
}

extension Font {
    static let brandTitle = Font.system(size: 30, weight: .bold)
    static let brandHero = Font.system(size: 35, weight: .bold)
}

/// The pomegranate surface used by the logo and hero panels.
struct BrandSurface: View {
    var glowRadius: CGFloat = 420

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Brand.pomegranate, Brand.wine],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            RadialGradient(
                colors: [Brand.glow.opacity(0.46), Brand.glow.opacity(0)],
                center: UnitPoint(x: 0.22, y: 0.12),
                startRadius: 0,
                endRadius: glowRadius
            )
        }
    }
}

/// The app logo: the Armenian letter Ա holding a voice bar. Matches the app icon.
struct BrandLogo: View {
    var size: CGFloat = 64

    var body: some View {
        ZStack {
            BrandSurface(glowRadius: size * 0.7)
            LogoLetter()
                .stroke(Brand.cream, style: StrokeStyle(lineWidth: size * 100 / 1024, lineCap: .round, lineJoin: .round))
            LogoBar()
                .stroke(Brand.apricot, style: StrokeStyle(lineWidth: size * 84 / 1024, lineCap: .round))
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous))
        .accessibilityHidden(true)
    }
}

private struct LogoLetter: Shape {
    func path(in rect: CGRect) -> Path {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 261, y: 282))
        path.addLine(to: CGPoint(x: 261, y: 506))
        path.addArc(center: CGPoint(x: 473, y: 506), radius: 212, startAngle: .pi, endAngle: 0, clockwise: true)
        path.move(to: CGPoint(x: 685, y: 282))
        path.addLine(to: CGPoint(x: 685, y: 672))
        path.addQuadCurve(to: CGPoint(x: 763, y: 742), control: CGPoint(x: 685, y: 734))
        let scale = rect.width / 1024
        return Path(path).applying(CGAffineTransform(scaleX: scale, y: scale))
    }
}

private struct LogoBar: Shape {
    func path(in rect: CGRect) -> Path {
        let scale = rect.width / 1024
        var path = Path()
        path.move(to: CGPoint(x: 473 * scale, y: 342 * scale))
        path.addLine(to: CGPoint(x: 473 * scale, y: 550 * scale))
        return path
    }
}

struct BrandButton: View {
    enum Kind { case primary, quiet, onSurface }

    let title: String
    var kind = Kind.primary
    var isEnabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: kind == .quiet ? 42 : 56)
                .foregroundStyle(foreground)
                .background(background, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(PressScaleStyle())
        .disabled(!isEnabled)
    }

    private var foreground: Color {
        switch kind {
        case .primary: return isEnabled ? Brand.onAccent : Brand.muted
        case .quiet: return Brand.muted
        case .onSurface: return Brand.wine
        }
    }

    private var background: Color {
        switch kind {
        case .primary: return isEnabled ? Color.accentColor : Brand.line
        case .quiet: return .clear
        case .onSurface: return Brand.cream
        }
    }
}

struct PressScaleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .opacity(configuration.isPressed ? 0.88 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension View {
    func brandCard(padding: CGFloat = 18) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Brand.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .strokeBorder(Brand.line, lineWidth: 1)
            )
    }

    func brandPanel(padding: CGFloat = 22) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(BrandSurface())
            .clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
    }
}

/// Decorative bars. They show state only, not the real input level.
struct WaveformMark: View {
    var color = Color.accentColor
    var barCount = 9
    var height: CGFloat = 44
    var isAnimating = true

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: !isAnimating || reduceMotion)) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: height * 0.11) {
                ForEach(0..<barCount, id: \.self) { index in
                    Capsule()
                        .fill(color)
                        .frame(width: height * 0.09, height: height * level(index, time))
                }
            }
            .frame(height: height)
        }
        .accessibilityHidden(true)
    }

    private func level(_ index: Int, _ time: TimeInterval) -> CGFloat {
        let center = Double(barCount - 1) / 2
        let envelope = 1 - abs(Double(index) - center) / (center + 1)
        let motion = isAnimating && !reduceMotion
            ? 0.5 + 0.5 * sin(time * 3.4 + Double(index) * 0.9)
            : 0.6
        return CGFloat(0.18 + 0.82 * envelope * motion)
    }
}
