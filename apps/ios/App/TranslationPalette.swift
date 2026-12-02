import SwiftUI
import UIKit

enum MuralColor {
    static let cream = adaptive(0xF3F6F4, 0x151B19)
    static let paper = adaptive(0xFFFFFF, 0x232B28)
    static let ink = adaptive(0x1E2B26, 0xF0F4F1)
    static let secondary = adaptive(0x596A62, 0xB0BDB6)
    static let alert = adaptive(0xAD3329, 0xF08A80)
    static let orange = adaptive(0x236B5E, 0x78B9A7)
    static let actionText = adaptive(0xFFFFFF, 0x14231E)
    static let butter = adaptive(0xE8EFF5, 0x29343D)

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

    func makeBody(configuration: Configuration) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10)
        let fill: Color = switch emphasis {
        case .primary: MuralColor.orange
        case .quiet: MuralColor.butter
        case .recording: MuralColor.alert
        }
        let foreground: Color = switch emphasis {
        case .primary, .recording: MuralColor.actionText
        case .quiet: MuralColor.ink
        }
        return configuration.label
            .fontWeight(.semibold)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 50)
            .foregroundStyle(foreground)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(MuralColor.secondary.opacity(emphasis == .quiet ? 0.3 : 0)))
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.45)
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

    func muralCard(_ fill: Color) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12)
        return padding(12)
            .background(fill, in: shape)
            .overlay(shape.strokeBorder(MuralColor.secondary.opacity(0.18)))
    }
}
