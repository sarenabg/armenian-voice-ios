import SwiftUI
import UIKit

/// Armenian Voice's own palette and type. Change the app's look here.
enum Brand {
    static let paper = dynamic(light: (0.996, 0.996, 0.941), dark: (0.078, 0.078, 0.063))
    static let card = dynamic(light: (1, 1, 1), dark: (0.133, 0.133, 0.114))
    static let ink = dynamic(light: (0.102, 0.102, 0.090), dark: (0.996, 0.996, 0.941))
    static let muted = dynamic(light: (0.431, 0.427, 0.384), dark: (0.663, 0.659, 0.608))
    static let line = dynamic(light: (0.914, 0.910, 0.839), dark: (0.200, 0.200, 0.169))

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
    // iOS has no Armenian serif, so these fall back to its Armenian face at a light, editorial weight.
    static let brandTitle = Font.system(size: 33, weight: .regular, design: .serif)
    static let brandHero = Font.system(size: 42, weight: .regular, design: .serif)
}

struct BrandButton: View {
    enum Kind { case primary, quiet }

    let title: String
    var kind = Kind.primary
    var isEnabled = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 17, weight: .semibold))
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity, minHeight: kind == .primary ? 54 : 40)
                .foregroundStyle(foreground)
                .background(background, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(PressScaleStyle())
        .disabled(!isEnabled)
    }

    private var foreground: Color {
        switch kind {
        case .primary: return isEnabled ? Brand.paper : Brand.muted
        case .quiet: return Brand.muted
        }
    }

    private var background: Color {
        switch kind {
        case .primary: return isEnabled ? Color.accentColor : Brand.line
        case .quiet: return .clear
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
    func brandCard(padding: CGFloat = 16) -> some View {
        self
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Brand.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Brand.line, lineWidth: 1)
            )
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
