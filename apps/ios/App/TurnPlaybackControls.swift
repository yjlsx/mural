import SwiftUI
import MuralCore

extension TranslationRecord {
    var playbackExcerpt: String {
        let text = translatedText.drop(while: \.isWhitespace)
        let prefix = text.prefix(40)
        let line = prefix.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return text[prefix.endIndex...].contains(where: { !$0.isWhitespace }) ? line + "…" : line
    }
}

struct CurrentPlaybackControl: View {
    let turn: TranslationRecord
    let slowly: Bool
    let stop: (UUID) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let excerpt = turn.playbackExcerpt
        let animated = !reduceMotion && MotionPolicy.allowsRepeatingEffects
        Button { stop(turn.id) } label: {
            HStack(spacing: 12) {
                Image(systemName: slowly ? "tortoise.fill" : "speaker.wave.2.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MuralColor.orange)
                    .symbolEffect(.variableColor.iterative, isActive: animated && !slowly)
                    .frame(width: 34, height: 34)
                    .background(MuralColor.butter, in: Circle())
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(slowly ? "慢速朗读 · \(turn.targetLanguage)" : "正在朗读 · \(turn.targetLanguage)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(MuralColor.secondary)
                    Text(verbatim: excerpt)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(MuralColor.ink)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Label("停止", systemImage: "stop.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MuralColor.alert)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(MuralColor.alert.opacity(0.12), in: Capsule())
                    .fixedSize()
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 52).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(MuralColor.paper, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(MuralColor.orange.opacity(0.28), lineWidth: 1))
        .shadow(color: MuralColor.cardShadow, radius: 8, x: 0, y: 2)
        .accessibilityLabel("停止当前朗读")
        .accessibilityValue(Text(verbatim: (slowly ? "慢速，" : "") + "\(turn.targetLanguage)，\(excerpt)"))
        .accessibilityIdentifier("stop-current-playback")
    }
}

struct TurnPlaybackButton: View {
    let turn: TranslationRecord
    let playing: Bool
    let replaySlowly: () -> Void
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: playing ? "stop.fill" : "speaker.wave.2.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(playing ? MuralColor.actionText : MuralColor.orange)
                .muralSymbolSwap(playing)
                .muralIconTarget()
                .background(playing ? MuralColor.orange : MuralColor.orange.opacity(0.12), in: Circle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(playing ? "停止朗读" : "朗读本段译文")
        .accessibilityValue(Text(verbatim: "\(turn.targetLanguage)，\(turn.playbackExcerpt)"))
        .accessibilityIdentifier("speak-\(turn.id)")
        .modifier(SlowReplayMenu(replay: replaySlowly))
    }
}

struct SlowReplayAction: View {
    var title: String = "慢速朗读本段"
    let replay: () -> Void

    var body: some View {
        Button(action: replay) { Label(title, systemImage: "tortoise") }
    }
}

struct SlowReplayMenu: ViewModifier {
    var title: String = "慢速朗读本段"
    let replay: () -> Void

    func body(content: Content) -> some View {
        content
            .contextMenu { SlowReplayAction(title: title, replay: replay) }
            .accessibilityAction(named: Text(verbatim: title), replay)
    }
}

struct TurnPlaybackNotice: View {
    let issue: TurnPlaybackIssue
    var reader: ConversationLanguage? = nil

    var body: some View {
        Label(issue.message(for: reader), systemImage: "speaker.slash")
            .font(.footnote)
            .foregroundStyle(MuralColor.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(MuralColor.cream, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("playback-issue-\(issue.turnID)")
    }
}
