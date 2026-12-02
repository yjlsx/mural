import SwiftUI
import UIKit

enum MuralColor {
    static let cream = adaptive(0xF5F6FA, 0x0E1117)
    static let paper = adaptive(0xFFFFFF, 0x1A1F2B)
    static let ink = adaptive(0x111827, 0xF3F5F9)
    static let secondary = adaptive(0x525C6E, 0xA8B3C5)
    static let alert = adaptive(0xC62828, 0xFF8A85)
    static let orange = adaptive(0x2558D4, 0x7AA7FF)
    static let actionText = adaptive(0xFFFFFF, 0x0B1324)
    static let butter = adaptive(0xEEF2FF, 0x20293D)

    static let hairline = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.white.withAlphaComponent(0.08)
            : UIColor(red: 0.07, green: 0.10, blue: 0.18, alpha: 0.08)
    })

    static let cardShadow = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.black.withAlphaComponent(0.35)
            : UIColor(red: 0.07, green: 0.10, blue: 0.22, alpha: 0.07)
    })

    static let dockShadow = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor.black.withAlphaComponent(0.45)
            : UIColor(red: 0.07, green: 0.10, blue: 0.22, alpha: 0.08)
    })

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat((rgb >> 16) & 255) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        })
    }
}

struct MuralActionButtonStyle: ButtonStyle {
    enum Emphasis { case primary, quiet, recording }
    var emphasis = Emphasis.primary
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let shape = Capsule()
        let fill: Color = switch emphasis {
        case .primary: MuralColor.orange
        case .quiet: MuralColor.butter
        case .recording: MuralColor.alert
        }
        let foreground: Color = switch emphasis {
        case .primary, .recording: MuralColor.actionText
        case .quiet: MuralColor.ink
        }
        let border: Color = emphasis == .quiet ? MuralColor.orange.opacity(0.22) : Color.clear
        let shadowColor: Color = switch emphasis {
        case .primary where isEnabled: MuralColor.orange.opacity(0.24)
        case .recording where isEnabled: MuralColor.alert.opacity(0.28)
        default: Color.clear
        }

        return configuration.label
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.78)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(foreground)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(border, lineWidth: 1))
            .shadow(color: shadowColor, radius: 10, x: 0, y: 4)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .opacity(isEnabled ? (configuration.isPressed ? 0.84 : 1) : 0.45)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.14), value: configuration.isPressed)
            .contentShape(shape)
    }
}

extension View {
    func muralProminentButton() -> some View {
        buttonStyle(.borderedProminent).tint(MuralColor.orange).foregroundStyle(MuralColor.actionText)
    }

    func muralIconTarget() -> some View {
        frame(minWidth: 44, minHeight: 44).contentShape(Rectangle())
    }

    func muralDestructiveAction() -> some View {
        tint(MuralColor.alert)
    }

    func muralListSurface() -> some View {
        scrollContentBackground(.hidden).background(MuralColor.cream)
    }

    func muralListRows(_ fill: Color = MuralColor.paper) -> some View {
        listRowBackground(fill)
    }

    func muralCard(_ fill: Color, border: Color = MuralColor.hairline, borderWidth: CGFloat = 1, cornerRadius: CGFloat = 18, elevated: Bool = true, verticalPadding: CGFloat = 14) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        return padding(.horizontal, 16)
            .padding(.vertical, verticalPadding)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(border, lineWidth: borderWidth))
            .shadow(color: elevated ? MuralColor.cardShadow : Color.clear, radius: 10, x: 0, y: 3)
    }
}
