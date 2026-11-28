import SwiftUI

enum MotionPolicy {
    @MainActor static var allowsRepeatingEffects: Bool {
        #if DEBUG && targetEnvironment(simulator)
        return !SimulatorConversation.enabled
        #else
        return true
        #endif
    }
}

struct ListeningStatusLabel: View {
    let text: String
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let animated = !reduceMotion && MotionPolicy.allowsRepeatingEffects
        Label {
            Text(text)
        } icon: {
            Image(systemName: "waveform").symbolEffect(.variableColor.iterative, isActive: animated).accessibilityHidden(true)
        }
    }
}

private struct SymbolSwap<Value: Equatable>: ViewModifier {
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
            .animation(reduceMotion ? nil : .default, value: value)
    }
}

extension View {
    func muralSymbolSwap<Value: Equatable>(_ value: Value) -> some View {
        modifier(SymbolSwap(value: value))
    }
}
