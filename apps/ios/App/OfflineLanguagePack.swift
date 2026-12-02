import SwiftUI
import UIKit
import Translation
import MuralCore

struct OfflineCaptionDirection: Hashable {
    let source: Locale.Language
    let target: Locale.Language
    let microphone: Locale

    init?(configuration: TranslationConfiguration, microphone: Locale) {
        guard let pair = DeviceLanguagePair(configuration: configuration, previewLocale: microphone), let source = pair.source else { return nil }
        self.init(source: source, target: pair.target, microphone: microphone)
    }

    private init(source: Locale.Language, target: Locale.Language, microphone: Locale) {
        self.source = source
        self.target = target
        self.microphone = microphone
    }

    var reply: Self? {
        guard let spoken = source.languageCode.flatMap({ ConversationLanguage(rawValue: $0.identifier) }),
              let heard = target.languageCode.flatMap({ ConversationLanguage(rawValue: $0.identifier) }), spoken != heard else { return nil }
        return Self(source: Locale.Language(identifier: heard.translationLocaleIdentifier), target: Locale.Language(identifier: spoken.translationLocaleIdentifier),
                    microphone: Locale(identifier: heard.speechLocaleIdentifier))
    }

    var title: String {
        func name(_ language: Locale.Language) -> String {
            if language.languageCode?.identifier == "zh", Locale.Language(identifier: language.maximalIdentifier).script?.identifier == "Hant" { return "中文（繁体）" }
            return ConversationLanguage.displayName(for: Locale(identifier: language.minimalIdentifier))
        }
        return "\(name(source)) → \(name(target))"
    }
}

@MainActor
final class OfflineLanguagePack: ObservableObject {
    enum Availability { case installed, supported, unsupported, unknown }
    enum PreparationIssue: Error, Equatable {
        case stopped, offline, storage, other

        init(_ error: Error) {
            if DeviceTranslationFeedback(error: error) == .cancelled { self = .stopped }
            else if (error as? URLError)?.code == .notConnectedToInternet { self = .offline }
            else if (error as? CocoaError)?.code == .fileWriteOutOfSpace { self = .storage }
            else { self = .other }
        }

        var message: String {
            switch self {
            case .stopped: "已停止等待。可重新检查系统是否已装好语言包，不会自动再次请求下载。"
            case .offline: "设备未连接网络。联网后重新检查语言包，再决定是否下载。"
            case .storage: "设备可用空间不足。腾出空间后重新检查语言包。"
            case .other: "系统未完成语言包准备。请重新检查状态后再试。"
            }
        }
    }
    enum Phase: Equatable {
        case checking, installed, downloadable, unsupported, unknown, awaitingInstallation
        case notPrepared(PreparationIssue)
        case preparing(UUID)
    }

    @Published private(set) var phase = Phase.checking
    private var revision = UUID()
    private let lookup: @MainActor () async -> Availability

    init(lookup: @escaping @MainActor () async -> Availability) { self.lookup = lookup }

    func refresh() async {
        if case .preparing = phase { return }
        invalidate()
        let revision = self.revision
        let availability = await lookup()
        guard revision == self.revision, !Task.isCancelled else { return }
        apply(availability, ifMissing: .downloadable)
    }

    func requestPreparation() {
        guard phase == .downloadable else { return }
        revision = UUID()
        phase = .preparing(revision)
    }

    func stopWaiting(for id: UUID) {
        guard phase == .preparing(id) else { return }
        phase = .notPrepared(.stopped)
    }

    func finishPreparation(_ id: UUID, issue: PreparationIssue?) async {
        guard phase == .preparing(id) else { return }
        if Task.isCancelled { stopWaiting(for: id); return }
        let availability = await lookup()
        guard phase == .preparing(id) else { return }
        if Task.isCancelled { stopWaiting(for: id); return }
        if case .unknown = availability, let issue { phase = .notPrepared(issue); return }
        apply(availability, ifMissing: issue.map(Phase.notPrepared) ?? .awaitingInstallation)
    }

    func invalidate() { revision = UUID(); phase = .checking }

    private func apply(_ availability: Availability, ifMissing: Phase) {
        switch availability {
        case .installed: phase = .installed
        case .supported: phase = ifMissing
        case .unsupported: phase = .unsupported
        case .unknown: phase = .unknown
        }
    }
}

@available(iOS 18, *)
@MainActor
struct OfflineLanguageSection: View {
    let direction: OfflineCaptionDirection

    var body: some View {
        OfflinePackSection(title: "会话语言包", direction: direction) {
            if let reply = direction.reply {
                NavigationLink {
                    Form {
                        Group {
                            OfflinePackSection(title: "回复语言包", direction: reply) { EmptyView() }
                            Text("这是按当前收音语言准备的回复方向，不会更改会话或打开麦克风。语言包状态只代表文字翻译；离线收音还取决于设备的语音识别支持。")
                                .font(.footnote).foregroundStyle(MuralColor.secondary)
                        }
                        .muralListRows()
                    }
                    .muralListSurface()
                    .navigationTitle("对方回复").navigationBarTitleDisplayMode(.inline)
                } label: {
                    LabeledContent("检查对方回复方向", value: reply.title)
                }
                .accessibilityIdentifier("offline-reply-settings")
            }
        }
    }
}

@available(iOS 18, *)
@MainActor
private struct OfflinePackSection<Accessory: View>: View {
    let title: String
    let direction: OfflineCaptionDirection
    let accessory: Accessory
    @StateObject private var pack: OfflineLanguagePack
    @Environment(\.scenePhase) private var scenePhase
    @State private var refreshID = UUID()
    @State private var speechReadiness: OfflineSpeechReadiness?

    init(title: String, direction: OfflineCaptionDirection, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.direction = direction
        self.accessory = accessory()
        _pack = StateObject(wrappedValue: OfflineLanguagePack {
            let status = await LanguageAvailability().status(from: direction.source, to: direction.target)
            switch status {
            case .installed: return .installed
            case .supported: return .supported
            case .unsupported: return .unsupported
            @unknown default: return .unknown
            }
        })
    }

    var body: some View {
        Section(title) {
            LabeledContent("字幕语言包", value: direction.title)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("字幕语言包").accessibilityValue(direction.title)
                .accessibilityIdentifier("offline-caption-direction")
            switch pack.phase {
            case .checking: ProgressView("正在检查语言包…")
            case .installed:
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(MuralColor.orange)
                        .accessibilityHidden(true)
                    Text("语言包已安装，可在本机翻译这一方向的字幕")
                        .font(.footnote)
                        .foregroundStyle(MuralColor.ink)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(MuralColor.butter, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            case .downloadable:
                Text("这个语言对受支持，需要先联网下载语言包。")
                    .font(.footnote).foregroundStyle(MuralColor.secondary)
                Button { pack.requestPreparation() } label: {
                    Label("准备字幕语言包", systemImage: "arrow.down.circle.fill")
                        .fontWeight(.semibold)
                        .foregroundStyle(MuralColor.orange)
                }
            case .notPrepared(let issue):
                Text(issue.message)
                refreshButton
            case .preparing(let id):
                ProgressView("正在向系统请求准备语言包…")
                    .translationTask(source: direction.source, target: direction.target) { session in
                        do {
                            try Task.checkCancellation()
                            try await session.prepareTranslation()
                            await pack.finishPreparation(id, issue: nil)
                        } catch {
                            await pack.finishPreparation(id, issue: OfflineLanguagePack.PreparationIssue(error))
                        }
                    }.id(id)
                Button("停止等待") { pack.stopWaiting(for: id) }
                    .accessibilityHint("只停止本页等待，不会删除语言包，也不保证系统下载已取消")
            case .awaitingInstallation:
                Text("系统已收到请求，但尚未确认安装完成。请稍后重新检查。")
                refreshButton
            case .unsupported: Text("系统不支持这个翻译方向。请选择其他语言。")
            case .unknown:
                Text("暂时无法确认语言包状态。")
                refreshButton
            }
            Button {
                speechReadiness = SpeechRecognizer.offlineReadiness(for: direction.microphone)
            } label: {
                Label("\(speechReadiness == nil ? "检查离线收音" : "重新检查离线收音") · \(ConversationLanguage.displayName(for: direction.microphone))", systemImage: "mic")
            }
            .accessibilityIdentifier("offline-speech-check")
            .accessibilityHint("只查看系统支持与权限，不会开麦或申请权限")
            if let speechReadiness {
                Text(speechReadiness.message).font(.footnote).accessibilityIdentifier("offline-speech-result")
                if case .blocked(let issue) = speechReadiness, issue.offersSettings, let settings = URL(string: UIApplication.openSettingsURLString) {
                    Link("打开系统设置", destination: settings)
                }
            }
            accessory.disabled(isPreparing)
        }
        .task(id: refreshID) { if scenePhase == .active { await pack.refresh() } }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { refreshID = UUID() }
            if phase == .background { pack.invalidate(); speechReadiness = nil }
        }
        .onDisappear { pack.invalidate(); speechReadiness = nil }
    }

    private var refreshButton: some View {
        Button("重新检查语言包") { refreshID = UUID() }
    }

    private var isPreparing: Bool {
        if case .preparing = pack.phase { return true }
        return false
    }
}

