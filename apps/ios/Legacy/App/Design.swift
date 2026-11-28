import SwiftUI

enum MuralColor {
    static let cream = Color(red: 1, green: 0.975, blue: 0.933)
    static let ink = Color(red: 0.212, green: 0.165, blue: 0.133)
    static let secondary = Color(red: 0.45, green: 0.355, blue: 0.29)
    static let orange = Color(red: 1, green: 0.54, blue: 0.30)
    static let peach = Color(red: 1, green: 0.89, blue: 0.81)
    static let lilac = Color(red: 0.932, green: 0.902, blue: 0.98)
    static let sage = Color(red: 0.917, green: 0.937, blue: 0.84)
    static let butter = Color(red: 1, green: 0.944, blue: 0.78)
    static let panels = [peach, lilac, sage, butter]
}

struct Brand: View {
    var body: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [MuralColor.butter, MuralColor.orange],
                        center: .topLeading,
                        startRadius: 0,
                        endRadius: 18
                    )
                )
                .frame(width: 17, height: 17)

            Text("mural")
                .font(.system(size: 30, weight: .bold, design: .rounded))
                .tracking(-1.6)
        }
        .foregroundStyle(MuralColor.ink)
        .accessibilityLabel("Mural")
    }
}

struct SoftGlass: ViewModifier {
    @Environment(\.accessibilityReduceTransparency)
    private var reduceTransparency

    var tint: Color = .white.opacity(0.45)

    func body(content: Content) -> some View {
        if reduceTransparency {
            content.background(.white, in: Capsule())
        } else if #available(iOS 26.0, *) {
            content.glassEffect(
                .regular.tint(tint).interactive(),
                in: .capsule
            )
        } else {
            content
                .background(.regularMaterial, in: Capsule())
                .overlay(
                    Capsule()
                        .fill(tint.opacity(0.3))
                        .allowsHitTesting(false)
                )
        }
    }
}

struct OrbShape: Shape {
    var phase: Double
    var energy: Double

    func path(in rect: CGRect) -> Path {
        var points: [CGPoint] = []
        points.reserveCapacity(12)

        let side: CGFloat = min(rect.width, rect.height)

        for index in 0..<12 {
            let angle: Double =
                Double(index) / 12.0 * Double.pi * 2.0

            let primaryWave: Double =
                sin(angle * 3.0 + phase) * 0.021

            let secondaryAmplitude: Double =
                0.012 + energy * 0.025

            let secondaryWave: Double =
                cos(angle * 2.0 - phase * 0.7) * secondaryAmplitude

            let radius: CGFloat =
                side * CGFloat(0.47 + primaryWave + secondaryWave)

            let x: CGFloat =
                rect.midX + CGFloat(cos(angle)) * radius

            let y: CGFloat =
                rect.midY + CGFloat(sin(angle)) * radius

            points.append(CGPoint(x: x, y: y))
        }

        var path = Path()

        for index in 0..<12 {
            let current = points[index]
            let next = points[(index + 1) % 12]

            let midpoint = CGPoint(
                x: (current.x + next.x) / 2,
                y: (current.y + next.y) / 2
            )

            if index == 0 {
                let previous = points[11]

                path.move(
                    to: CGPoint(
                        x: (previous.x + current.x) / 2,
                        y: (previous.y + current.y) / 2
                    )
                )
            }

            path.addQuadCurve(
                to: midpoint,
                control: current
            )
        }

        path.closeSubpath()
        return path
    }
}

struct MuralOrb: View {
    var energy: Double = 0
    var listening = false
    var active = true

    @Environment(\.accessibilityReduceMotion)
    private var reduceMotion

    @Environment(\.scenePhase)
    private var scenePhase

    var body: some View {
        TimelineView(
            .animation(
                minimumInterval: 1.0 / 30,
                paused: reduceMotion || !active || scenePhase != .active
            )
        ) { timeline in
            let time = reduceMotion
                ? 0.0
                : timeline.date.timeIntervalSinceReferenceDate

            let phase = time * 0.72
            let level = reduceMotion ? 0.0 : min(1.0, max(0.0, energy))

            GeometryReader { geometry in
                let side = min(
                    geometry.size.width,
                    geometry.size.height
                )

                ZStack {
                    Ellipse()
                        .fill(MuralColor.orange.opacity(0.14))
                        .frame(
                            width: side * 0.57,
                            height: side * 0.075
                        )
                        .blur(radius: 10)
                        .offset(y: side * 0.47)

                    Circle()
                        .stroke(
                            MuralColor.orange.opacity(listening ? 0.18 : 0),
                            lineWidth: 1
                        )
                        .padding(-6)

                    Circle()
                        .stroke(
                            MuralColor.orange.opacity(listening ? 0.10 : 0),
                            lineWidth: 1
                        )
                        .padding(-16)

                    ZStack {
                        if #available(iOS 18.0, *) {
                            MeshGradient(
                                width: 3,
                                height: 3,
                                points: [
                                    [0, 0],
                                    [0.5, 0],
                                    [1, 0],
                                    [0, 0.5],
                                    [
                                        Float(0.5 + sin(phase) * 0.08),
                                        Float(0.5 + cos(phase) * 0.06)
                                    ],
                                    [1, 0.5],
                                    [0, 1],
                                    [0.5, 1],
                                    [1, 1]
                                ],
                                colors: [
                                    Color(red: 1, green: 0.97, blue: 0.82),
                                    MuralColor.butter,
                                    MuralColor.peach,
                                    Color(red: 1, green: 0.70, blue: 0.42),
                                    MuralColor.orange,
                                    Color(red: 0.80, green: 0.68, blue: 0.93),
                                    Color(red: 0.96, green: 0.42, blue: 0.35),
                                    Color(red: 0.99, green: 0.62, blue: 0.46),
                                    Color(red: 0.86, green: 0.75, blue: 0.95)
                                ]
                            )
                        } else {
                            LinearGradient(
                                colors: [
                                    MuralColor.butter,
                                    MuralColor.orange,
                                    MuralColor.lilac
                                ],
                                startPoint: .topLeading,
                                endPoint: .bottomTrailing
                            )
                        }

                        Ellipse()
                            .fill(.white.opacity(0.65))
                            .frame(
                                width: side * 0.48,
                                height: side * 0.15
                            )
                            .blur(radius: 13)
                            .rotationEffect(.degrees(-28))
                            .offset(
                                x: -side * 0.17,
                                y: -side * 0.28
                            )

                        Ellipse()
                            .stroke(
                                MuralColor.butter.opacity(0.48),
                                lineWidth: 16
                            )
                            .frame(
                                width: side * 1.2,
                                height: side * 0.5
                            )
                            .blur(radius: 12)
                            .rotationEffect(.degrees(-15))
                            .offset(y: side * 0.54)
                    }
                    .mask(OrbShape(phase: phase, energy: level))
                    .shadow(
                        color: MuralColor.orange.opacity(0.12),
                        radius: 16,
                        y: 10
                    )
                    .rotationEffect(.degrees(sin(phase * 0.5) * 3))
                    .scaleEffect(1 + level * 0.045)
                    .offset(
                        y: reduceMotion ? 0 : sin(time * 0.9) * 4 - 5
                    )

                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [
                                    .white,
                                    MuralColor.peach,
                                    MuralColor.orange.opacity(0.5)
                                ],
                                center: .topLeading,
                                startRadius: 0,
                                endRadius: 12
                            )
                        )
                        .frame(width: 12, height: 12)
                        .offset(
                            x: side * 0.55,
                            y: -side * 0.24
                        )

                    Circle()
                        .fill(MuralColor.peach)
                        .frame(width: 7, height: 7)
                        .offset(
                            x: -side * 0.54,
                            y: side * 0.26
                        )
                }
                .frame(width: side, height: side)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .accessibilityHidden(true)
    }
}

struct RecallBars: View {
    let count: Int

    var body: some View {
        HStack(spacing: 4) {
            ForEach(0..<3) { index in
                Capsule()
                    .fill(
                        index < count
                            ? MuralColor.orange
                            : MuralColor.peach
                    )
                    .frame(width: 18, height: 6)
            }
        }
        .accessibilityLabel("\(count) 格，共 3 格口语回忆强度")
    }
}

struct PageHeading: View {
    var eyebrow: String
    var title: String
    var subtitle: String = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(eyebrow.uppercased())
                .font(.system(.caption, design: .rounded, weight: .medium))
                .tracking(1.5)
                .foregroundStyle(MuralColor.secondary)

            Text(title)
                .font(.system(.largeTitle, design: .rounded, weight: .semibold))
                .tracking(-1)
                .foregroundStyle(MuralColor.ink)

            if !subtitle.isEmpty {
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(MuralColor.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
