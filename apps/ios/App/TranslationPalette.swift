import SwiftUI
import UIKit

enum MuralColor {
    static let cream = adaptive(0xFFF9EE, 0x1A1512)
    static let paper = adaptive(0xFFFFFF, 0x261F1B)
    static let ink = adaptive(0x362A22, 0xF7EFE6)
    static let secondary = adaptive(0x6A5243, 0xC2B0A2)
    static let alert = adaptive(0xB02A2A, 0xFF7B72)
    static let orange = adaptive(0xC65314, 0xFF8A4D)
    static let actionText = adaptive(0xFFFFFF, 0x24140B)
    static let butter = adaptive(0xFFF1C7, 0x33281E)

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
        let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
        let fill: Color = switch emphasis {
        case .primary: MuralColor.orange
        case .quiet: MuralColor.butter
        case .recording: MuralColor.alert
        }
        let foreground: Color = switch emphasis {
        case .primary, .recording: MuralColor.actionText
        case .quiet: MuralColor.ink
        }
        let borderColor: Color = emphasis == .quiet ? MuralColor.orange.opacity(0.22) : .clear
        return configuration.label
            .font(.subheadline.weight(.semibold))
            .multilineTextAlignment(.center)
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(foreground)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(borderColor, lineWidth: 0.75))
            .scaleEffect(!reduceMotion && configuration.isPressed ? 0.985 : 1)
            .opacity(isEnabled ? (configuration.isPressed ? 0.86 : 1) : 0.42)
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

    func muralCard(_ fill: Color, border: Color? = nil, borderWidth: CGFloat = 0.75, horizontalPadding: CGFloat = 16, verticalPadding: CGFloat = 14) -> some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return padding(.horizontal, horizontalPadding)
            .padding(.vertical, verticalPadding)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(border ?? MuralColor.secondary.opacity(0.14), lineWidth: borderWidth))
    }
}
