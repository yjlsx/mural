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

@MainActor
final class AudioLevelMeterModel: ObservableObject {
    @Published var level: Double = 0
}

struct LiveAudioMeter: View {
    @ObservedObject var meter: AudioLevelMeterModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private static let weights: [Double] = [0.45, 0.8, 1.0, 0.72, 0.4]

    var body: some View {
        let active = !reduceMotion && MotionPolicy.allowsRepeatingEffects
        let clamped = active ? min(1, max(0, meter.level)) : 0
        HStack(spacing: 3) {
            ForEach(0..<Self.weights.count, id: \.self) { index in
                let scale = (4.0 + clamped * Self.weights[index] * 14.0) / 18.0
                Capsule()
                    .fill(MuralColor.orange)
                    .frame(width: 3, height: 18)
                    .scaleEffect(y: CGFloat(scale), anchor: .center)
            }
        }
        .frame(height: 18)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.09), value: clamped)
        .accessibilityHidden(true)
    }
}

struct RecordingPulseDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulsing = false

    var body: some View {
        let animated = !reduceMotion && MotionPolicy.allowsRepeatingEffects
        ZStack {
            if animated {
                Circle()
                    .fill(MuralColor.alert.opacity(pulsing ? 0.08 : 0.34))
                    .frame(width: 14, height: 14)
                    .scaleEffect(pulsing ? 1.35 : 0.85)
            }
            Circle()
                .fill(MuralColor.alert)
                .frame(width: 8, height: 8)
        }
        .frame(width: 16, height: 16)
        .onAppear {
            guard animated else { return }
            withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) {
                pulsing = true
            }
        }
        .onDisappear { pulsing = false }
        .accessibilityHidden(true)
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
