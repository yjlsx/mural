@preconcurrency import AVFoundation
import SwiftUI
import MuralCore

@MainActor
private final class VoiceAuditionPlayer: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var isPlaying = false
    @Published private(set) var errorMessage: String?
    private var synthesizer: AVSpeechSynthesizer?
    private var ownsAudioSession = false

    func toggle(language: ConversationLanguage, preferences: SpeechPreferences) {
        if isPlaying {
            stop()
            return
        }
        errorMessage = nil
        guard let voice = SpeechVoiceCatalog.voice(for: language.title, preferences: preferences) else {
            errorMessage = TurnSpeechError.missingVoice(language.title).localizedDescription
            return
        }
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try session.setActive(true)
            ownsAudioSession = true
        } catch {
            errorMessage = TurnSpeechError.unavailableOutput.localizedDescription
            return
        }
        if synthesizer == nil {
            let player = AVSpeechSynthesizer()
            player.usesApplicationAudioSession = true
            player.delegate = self
            synthesizer = player
        }
        let utterance = AVSpeechUtterance(string: language.auditionSample)
        utterance.voice = voice
        utterance.rate = Float(preferences.rate.value)
        isPlaying = true
        synthesizer?.speak(utterance)
    }

    func stop() {
        synthesizer?.stopSpeaking(at: .immediate)
        isPlaying = false
        releaseAudio()
    }

    private func releaseAudio() {
        guard ownsAudioSession else { return }
        ownsAudioSession = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.isPlaying = false
            self?.releaseAudio()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor [weak self] in
            self?.isPlaying = false
            self?.releaseAudio()
        }
    }
}

private extension ConversationLanguage {
    var auditionSample: String {
        switch self {
        case .zh: "你好，这是当前选择的朗读声音。"
        case .en: "Hello, this is the selected voice."
        case .ja: "こんにちは、選択した音声のサンプルです。"
        case .ko: "안녕하세요, 선택하신 음성입니다."
        case .fr: "Bonjour, voici la voix sélectionnée."
        case .de: "Hallo, dies ist die ausgewählte Stimme."
        case .es: "Hola, esta es la voz seleccionada."
        case .ru: "Здравствуйте, это выбранный голос."
        case .pt: "Olá, esta é a voz selecionada."
        case .it: "Ciao, questa è la voce selezionata."
        case .ar: "مرحبًا، هذا هو الصوت المحدد."
        case .hi: "नमस्ते, यह चुनी हुई आवाज़ है।"
        case .th: "สวัสดี นี่คือเสียงอ่านที่เลือกไว้"
        case .vi: "Xin chào, đây là giọng đọc đã chọn."
        }
    }
}

struct TurnVoiceSettings: View {
    @ObservedObject var model: TranslationViewModel
    @State private var language: ConversationLanguage
    @State private var catalog: (language: ConversationLanguage, options: [SpeechVoiceOption])?
    @StateObject private var audition = VoiceAuditionPlayer()
    @Environment(\.scenePhase) private var scenePhase

    init(model: TranslationViewModel) {
        self.model = model
        _language = State(initialValue: ConversationLanguage.allCases.first { $0.title == model.configuration.targetLanguage } ?? .zh)
    }

    private var quickLanguages: [ConversationLanguage] {
        var result: [ConversationLanguage] = []
        for title in [model.configuration.targetLanguage, model.configuration.sourceLanguage] {
            if let item = ConversationLanguage.allCases.first(where: { $0.title == title }), !result.contains(item) {
                result.append(item)
            }
        }
        for fallback in [ConversationLanguage.zh, .en, .ja, .ko] where !result.contains(fallback) {
            result.append(fallback)
        }
        return result
    }

    var body: some View {
        Form {
            Group {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(quickLanguages, id: \.self) { item in
                                let active = item == language
                                Button { language = item } label: {
                                    Text(item.title)
                                        .font(.caption.weight(active ? .semibold : .medium))
                                        .foregroundStyle(active ? MuralColor.actionText : MuralColor.ink)
                                        .padding(.horizontal, 11)
                                        .frame(minHeight: 30)
                                        .background(active ? MuralColor.orange : MuralColor.cream, in: Capsule())
                                        .overlay(Capsule().strokeBorder(MuralColor.secondary.opacity(active ? 0 : 0.16), lineWidth: 0.75))
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(active ? .isSelected : [])
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    Picker("全部语种", selection: $language) {
                        ForEach(ConversationLanguage.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    if let catalog, catalog.language == language, !catalog.options.isEmpty {
                        Button {
                            model.stopSpeaking()
                            audition.toggle(language: language, preferences: model.speechPreferences)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: audition.isPlaying ? "stop.circle.fill" : "play.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(audition.isPlaying ? MuralColor.alert : MuralColor.orange)
                                    .accessibilityHidden(true)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(audition.isPlaying ? "停止试听" : "试听当前声音")
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(MuralColor.ink)
                                    Text("按当前语速（\(model.speechPreferences.rate.title)）朗读一句\(language.title)示例")
                                        .font(.caption)
                                        .foregroundStyle(MuralColor.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                        .accessibilityIdentifier("audition-voice-button")
                    }
                    if let error = audition.errorMessage {
                        SettingsStatus(notice: .failure(error))
                    }
                }
                if let catalog, catalog.language == language { voiceList(catalog.options) }
                else { ProgressView("正在读取本机声音…") }
            }
            .muralListRows()
        }
        .muralListSurface()
        .navigationTitle("朗读声音")
        .onChange(of: language, initial: true) { _, new in
            audition.stop()
            reload(for: new)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { reload(for: language) }
            else { audition.stop() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main)) { notification in
            if let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               type == AVAudioSession.InterruptionType.began.rawValue { audition.stop() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main)) { notification in
            let reason = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            if reason == .oldDeviceUnavailable { audition.stop() }
        }
        .onDisappear { audition.stop() }
    }

    private func reload(for target: ConversationLanguage) {
        catalog = (target, SpeechVoiceCatalog.options(for: target))
    }

    private func voiceList(_ options: [SpeechVoiceOption]) -> some View {
        let preferred = model.speechPreferences.preferredVoice(for: language)
        let selected = options.first { $0.id == preferred }?.id
        let missing = selected == nil && model.speechPreferences.hasChosenVoice(for: language)
        return Section {
            if missing {
                let fallback = model.speechPreferences.preferredVoiceLocale(for: language).map { locale in
                    let region = Locale(identifier: "zh-Hans").localizedString(forIdentifier: locale) ?? locale
                    return "会先尝试其他「\(region)」声音，再尝试其他\(language.title)声音。"
                } ?? "会尝试其他\(language.title)声音。"
                Label("已选声音暂不可用。\(fallback)重新安装原声音后会继续使用。", systemImage: "speaker.slash")
                    .font(.footnote).foregroundStyle(MuralColor.secondary)
            }
            choice("系统自动选择", subtitle: "由 iOS 自动挑选可用声音", badge: nil, option: nil, selected: selected == nil && !missing)
            ForEach(options) { option in
                choice(option.name, subtitle: option.regionName, badge: option.qualityBadge, option: option, selected: selected == option.id)
            }
        } header: { Text("\(language.title)声音") } footer: {
            Text(options.isEmpty ? "未列出这个语种的声音。可到 iPhone「设置 → 辅助功能」下载，再回到这里查看。" : "只影响这个语种的译文，包括历史记录。选择时不会出声；需要对比效果时可点上方「试听当前声音」。")
        }
    }

    private func choice(_ title: String, subtitle: String, badge: String?, option: SpeechVoiceOption?, selected: Bool) -> some View {
        Button {
            audition.stop()
            model.updateSpeechPreferences { $0.selectVoice(option?.id, for: language, locale: option?.language) }
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(verbatim: title)
                            .font(.body.weight(selected ? .semibold : .regular))
                            .foregroundStyle(MuralColor.ink)
                        if let badge {
                            Text(badge)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(MuralColor.orange)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(MuralColor.orange.opacity(0.12), in: Capsule())
                        }
                    }
                    Text(verbatim: subtitle)
                        .font(.caption)
                        .foregroundStyle(MuralColor.secondary)
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MuralColor.orange)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(option?.title ?? title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
