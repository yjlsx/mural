@preconcurrency import AVFoundation
import SwiftUI
import UIKit
import MuralCore

@MainActor
private final class VoiceAuditionPlayer: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var isPlaying = false
    @Published private(set) var isLoading = false
    @Published private(set) var activeID: String?
    @Published private(set) var errorMessage: String?
    private var synthesizer: AVSpeechSynthesizer?
    private var activeUtteranceID: ObjectIdentifier?
    private var ownsAudioSession = false
    private let providerPlayer = ProviderAudioPlayer()
    private var providerTask: Task<Void, Never>?
    private var activeProviderToken: UUID?

    override init() {
        super.init()
        providerPlayer.onEnd = { [weak self] token, _ in
            guard let self, self.activeProviderToken == token else { return }
            self.activeProviderToken = nil
            self.activeID = nil
            self.isPlaying = false
            self.providerPlayer.releaseAudio()
        }
    }

    func toggleSystem(id: String, language: ConversationLanguage, preferences: SpeechPreferences) {
        if activeID == id && (isPlaying || isLoading) {
            stop()
            return
        }
        stop()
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
        utterance.pitchMultiplier = Float(preferences.pitch.multiplier)
        activeUtteranceID = ObjectIdentifier(utterance)
        activeID = id
        isPlaying = true
        synthesizer?.speak(utterance)
    }

    func toggleProvider(
        id: String,
        language: ConversationLanguage,
        preferences: SpeechPreferences,
        synthesize: @escaping @MainActor (String, SpeechPreferences) async throws -> Data
    ) {
        if activeID == id && (isPlaying || isLoading) {
            stop()
            return
        }
        stop()
        errorMessage = nil
        activeID = id
        isLoading = true
        let token = UUID()
        activeProviderToken = token
        providerTask = Task { [weak self] in
            do {
                let data = try await synthesize(language.auditionSample, preferences)
                guard let self, !Task.isCancelled, self.activeProviderToken == token else { return }
                self.providerTask = nil
                self.isLoading = false
                try self.providerPlayer.play(data: data, token: token)
                self.isPlaying = true
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled, self.activeProviderToken == token else { return }
                self.providerTask = nil
                self.activeProviderToken = nil
                self.activeID = nil
                self.isLoading = false
                self.isPlaying = false
                self.errorMessage = TranslationAPIError.feedback(for: error)
            }
        }
    }

    func stop() {
        providerTask?.cancel()
        providerTask = nil
        activeProviderToken = nil
        activeUtteranceID = nil
        activeID = nil
        providerPlayer.stop()
        providerPlayer.releaseAudio()
        synthesizer?.stopSpeaking(at: .immediate)
        isLoading = false
        isPlaying = false
        releaseAudio()
    }

    private func releaseAudio() {
        guard ownsAudioSession else { return }
        ownsAudioSession = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let finishedID = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.activeUtteranceID == finishedID else { return }
            self.activeUtteranceID = nil
            self.activeID = nil
            self.isPlaying = false
            self.releaseAudio()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let cancelledID = ObjectIdentifier(utterance)
        Task { @MainActor [weak self] in
            guard let self, self.activeUtteranceID == cancelledID else { return }
            self.activeUtteranceID = nil
            self.activeID = nil
            self.isPlaying = false
            self.releaseAudio()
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
    @State private var catalogLoadTask: Task<Void, Never>?
    @State private var searchText = ""
    @State private var customModelText: String
    @State private var customVoiceText: String
    @StateObject private var audition = VoiceAuditionPlayer()
    @Environment(\.scenePhase) private var scenePhase

    init(model: TranslationViewModel) {
        self.model = model
        _language = State(initialValue: ConversationLanguage.allCases.first { $0.title == model.configuration.targetLanguage } ?? .zh)
        _customModelText = State(initialValue: model.speechPreferences.providerSpeechModel)
        _customVoiceText = State(initialValue: model.speechPreferences.providerVoice)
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

    private var engineBinding: Binding<SpeechEngine> {
        Binding(
            get: { model.speechPreferences.engine },
            set: { next in
                audition.stop()
                searchText = ""
                model.updateSpeechPreferences { $0.engine = next }
            }
        )
    }

    private var availableProviderModels: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for item in ProviderSpeechVoice.recommendedModels where seen.insert(item.lowercased()).inserted {
            result.append(item)
        }
        if case .loaded(let names) = model.modelCatalog {
            let keywords = ["tts", "speech", "kokoro", "cosyvoice", "fish-audio", "fish-speech"]
            for name in names {
                let lower = name.lowercased()
                guard !lower.contains("whisper"), !lower.contains("transcribe"),
                      keywords.contains(where: { lower.contains($0) }),
                      seen.insert(lower).inserted else { continue }
                result.append(name)
                if result.count >= 12 { break }
            }
        }
        return result
    }

    private var pitchBinding: Binding<SpeechPitch> {
        Binding(
            get: { model.speechPreferences.pitch },
            set: { next in
                audition.stop()
                model.updateSpeechPreferences { $0.pitch = next }
            }
        )
    }

    private var providerVoiceBinding: Binding<String> {
        Binding(
            get: { customVoiceText },
            set: { next in
                customVoiceText = next
                audition.stop()
                model.updateSpeechPreferences { $0.providerVoice = next }
            }
        )
    }

    private var providerModelBinding: Binding<String> {
        Binding(
            get: { customModelText },
            set: { next in
                customModelText = next
                audition.stop()
                model.updateSpeechPreferences { $0.providerSpeechModel = next }
            }
        )
    }

    private var filteredSystemOptions: [SpeechVoiceOption] {
        guard let catalog, catalog.language == language else { return [] }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return catalog.options }
        return catalog.options.filter { option in
            option.name.lowercased().contains(query) ||
            option.accentSummary.lowercased().contains(query) ||
            option.language.lowercased().contains(query) ||
            (option.qualityBadge?.lowercased().contains(query) ?? false)
        }
    }

    var body: some View {
        Form {
            Group {
                Section {
                    Picker("朗读方式", selection: engineBinding) {
                        ForEach(SpeechEngine.allCases, id: \.self) { engine in
                            Text(engine.title).tag(engine)
                        }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("speech-engine-picker")
                } header: { Text("朗读引擎") } footer: {
                    if model.speechPreferences.engine == .provider {
                        if model.canUseProviderSpeech {
                            Text("通过当前自选接口的 /audio/speech 合成更自然的 AI 音色，同一句重听直接秒播；若接口不支持会自动切回本机声音。")
                        } else {
                            Text("需先在「设置」中配置并保存自选接口，才能使用 AI 拟真声音；当前未配置时会自动使用本机声音。")
                        }
                    } else {
                        Text("本机声音免费离线、零延迟。可按语种挑选声音、微调音调，或到 iPhone 系统设置下载更多免费高品质人声。")
                    }
                }

                if model.speechPreferences.engine == .provider {
                    providerVoiceSections
                } else {
                    systemVoiceSections
                }
            }
            .muralListRows()
        }
        .muralListSurface()
        .searchable(text: $searchText, prompt: model.speechPreferences.engine == .provider ? "搜索 AI 音色或风格" : "搜索声音名称、口音或性别")
        .navigationTitle("朗读声音")
        .onChange(of: language, initial: true) { _, new in
            audition.stop()
            reload(for: new)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { reload(for: language, forceRefresh: true) }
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
        .onDisappear {
            catalogLoadTask?.cancel()
            catalogLoadTask = nil
            audition.stop()
        }
    }

    @ViewBuilder
    private var providerVoiceSections: some View {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let matchingPresets = query.isEmpty ? ProviderSpeechVoice.presets : ProviderSpeechVoice.presets.filter { voice in
            voice.id.lowercased().contains(query) ||
            voice.title.lowercased().contains(query) ||
            voice.subtitle.lowercased().contains(query)
        }
        Section {
            quickLanguageStrip
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Text("模型")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(MuralColor.secondary)
                    ForEach(availableProviderModels, id: \.self) { modelName in
                        let active = model.speechPreferences.providerSpeechModel == modelName
                        Button {
                            audition.stop()
                            customModelText = modelName
                            model.updateSpeechPreferences { $0.providerSpeechModel = modelName }
                        } label: {
                            Text(verbatim: modelName)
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
            LabeledContent("TTS 模型") {
                TextField("如 tts-1", text: providerModelBinding)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("provider-tts-model")
            }
            LabeledContent("音色名称") {
                TextField("如 nova 或自定义音色", text: providerVoiceBinding)
                    .multilineTextAlignment(.trailing)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .accessibilityIdentifier("provider-tts-voice")
            }
            auditionButton(
                id: "provider-current",
                subtitle: "用「\(ProviderSpeechVoice.displayName(for: model.speechPreferences.providerVoice))」朗读一句\(language.title)示例",
                enabled: model.canUseProviderSpeech
            ) {
                model.stopSpeaking()
                audition.toggleProvider(id: "provider-current", language: language, preferences: model.speechPreferences) { sample, preferences in
                    try await model.synthesizeAuditionSpeech(text: sample, preferences: preferences)
                }
            }
            if let error = audition.errorMessage {
                SettingsStatus(notice: .failure(error))
            }
        } header: { Text("AI 语音配置与试听") } footer: {
            Text("上方 11 种预设音色支持 OpenAI 及多数兼容中转站；若使用 Edge-TTS、CosyVoice、Kokoro 等兼容接口，也可直接在输入框填写对应模型与音色名。")
        }

        Section {
            if matchingPresets.isEmpty {
                Text("未找到匹配的预设音色，可直接在上方手动输入音色名。")
                    .font(.footnote)
                    .foregroundStyle(MuralColor.secondary)
            } else {
                ForEach(matchingPresets) { voice in
                    let selected = model.speechPreferences.providerVoice.caseInsensitiveCompare(voice.id) == .orderedSame
                    let rowAuditionID = "provider-\(voice.id)"
                    let rowLoading = audition.activeID == rowAuditionID && audition.isLoading
                    let rowPlaying = audition.activeID == rowAuditionID && audition.isPlaying
                    HStack(spacing: 8) {
                        Button {
                            audition.stop()
                            customVoiceText = voice.id
                            model.updateSpeechPreferences { $0.providerVoice = voice.id }
                        } label: {
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(verbatim: voice.title)
                                        .font(.body.weight(selected ? .semibold : .regular))
                                        .foregroundStyle(MuralColor.ink)
                                    Text(verbatim: voice.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(MuralColor.secondary)
                                }
                                Spacer(minLength: 4)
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
                        .buttonStyle(.borderless)
                        .accessibilityLabel("\(voice.title)，\(voice.subtitle)")
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        if model.canUseProviderSpeech {
                            Button {
                                model.stopSpeaking()
                                var previewPrefs = model.speechPreferences
                                previewPrefs.providerVoice = voice.id
                                audition.toggleProvider(id: rowAuditionID, language: language, preferences: previewPrefs) { sample, preferences in
                                    try await model.synthesizeAuditionSpeech(text: sample, preferences: preferences)
                                }
                            } label: {
                                Group {
                                    if rowLoading {
                                        ProgressView()
                                            .controlSize(.small)
                                            .tint(MuralColor.orange)
                                    } else {
                                        Image(systemName: rowPlaying ? "stop.circle.fill" : "play.circle")
                                            .font(.title3)
                                            .foregroundStyle(rowPlaying ? MuralColor.alert : MuralColor.orange)
                                    }
                                }
                                .muralIconTarget()
                            }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(rowPlaying ? "停止试听 \(voice.title)" : "试听 \(voice.title)")
                        }
                    }
                }
            }
        } header: { Text("预设 AI 音色（\(ProviderSpeechVoice.presets.count) 种 · 全语种通用）") }
    }

    @ViewBuilder
    private var systemVoiceSections: some View {
        Section {
            quickLanguageStrip
            Picker("全部语种", selection: $language) {
                ForEach(ConversationLanguage.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            Picker("音调", selection: pitchBinding) {
                ForEach(SpeechPitch.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .accessibilityIdentifier("speech-pitch-picker")
            if let catalog, catalog.language == language, !catalog.options.isEmpty {
                auditionButton(
                    id: "system-current",
                    subtitle: "按当前语速（\(model.speechPreferences.rate.title)）与音调（\(model.speechPreferences.pitch.title)）试听\(language.title)",
                    enabled: true
                ) {
                    model.stopSpeaking()
                    audition.toggleSystem(id: "system-current", language: language, preferences: model.speechPreferences)
                }
            }
            if let error = audition.errorMessage {
                SettingsStatus(notice: .failure(error))
            }
        }
        if let catalog, catalog.language == language { voiceList(catalog.options) }
        else { ProgressView("正在读取本机声音…") }

        Section {
            Text("前往 iPhone「设置 → 辅助功能 → 朗读内容 → 声音」可免费下载更多苹果增强与高品质人声（如中文 Tingting / Lili / Yue / Zoe、英文 Ava / Zoe / Samantha / Daniel、日文 Kyoko / Otoya）。下载完成后回到这里即可直接选用。")
                .font(.footnote)
                .foregroundStyle(MuralColor.secondary)
                .lineSpacing(2)
            if let settings = URL(string: UIApplication.openSettingsURLString) {
                Link("打开系统设置", destination: settings)
                    .foregroundStyle(MuralColor.orange)
            }
        } header: { Text("获取更多免费本机高品质声音") }
    }

    private var quickLanguageStrip: some View {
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
    }

    private func auditionButton(id: String, subtitle: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        let isThisLoading = audition.activeID == id && audition.isLoading
        let isThisPlaying = audition.activeID == id && audition.isPlaying
        return Button(action: action) {
            HStack(spacing: 10) {
                if isThisLoading {
                    ProgressView()
                        .tint(MuralColor.orange)
                        .frame(width: 24, height: 24)
                        .accessibilityHidden(true)
                } else {
                    Image(systemName: isThisPlaying ? "stop.circle.fill" : "play.circle.fill")
                        .font(.title3)
                        .foregroundStyle(isThisPlaying ? MuralColor.alert : (enabled ? MuralColor.orange : MuralColor.secondary))
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(isThisLoading ? "正在生成试听…" : (isThisPlaying ? "停止试听" : "试听当前声音"))
                        .font(.body.weight(.semibold))
                        .foregroundStyle(enabled ? MuralColor.ink : MuralColor.secondary)
                    Text(verbatim: subtitle)
                        .font(.caption)
                        .foregroundStyle(MuralColor.secondary)
                }
            }
            .padding(.vertical, 2)
        }
        .disabled(!enabled && !isThisPlaying && !isThisLoading)
        .accessibilityIdentifier("audition-voice-button")
    }

    private func reload(for target: ConversationLanguage, forceRefresh: Bool = false) {
        catalogLoadTask?.cancel()
        catalogLoadTask = nil
        if !forceRefresh, let cached = SpeechVoiceCatalog.cachedOptions(for: target) {
            catalog = (target, cached)
            return
        }
        if forceRefresh { SpeechVoiceCatalog.invalidateCache() }
        catalogLoadTask = Task {
            let loaded = await Task.detached(priority: .userInitiated) {
                SpeechVoiceCatalog.options(for: target)
            }.value
            guard !Task.isCancelled else { return }
            catalog = (target, loaded)
        }
    }

    private func voiceList(_ options: [SpeechVoiceOption]) -> some View {
        let preferred = model.speechPreferences.preferredVoice(for: language)
        let selected = options.first { $0.id == preferred }?.id
        let missing = selected == nil && model.speechPreferences.hasChosenVoice(for: language)
        let displayed = filteredSystemOptions
        let isSearching = !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return Section {
            if missing {
                let fallback = model.speechPreferences.preferredVoiceLocale(for: language).map { locale in
                    let region = Locale(identifier: "zh-Hans").localizedString(forIdentifier: locale) ?? locale
                    return "会先尝试其他「\(region)」声音，再尝试其他\(language.title)声音。"
                } ?? "会尝试其他\(language.title)声音。"
                Label("已选声音暂不可用。\(fallback)重新安装原声音后会继续使用。", systemImage: "speaker.slash")
                    .font(.footnote).foregroundStyle(MuralColor.secondary)
            }
            if !isSearching {
                choice("系统自动选择", subtitle: "由 iOS 自动挑选可用声音", badge: nil, option: nil, selected: selected == nil && !missing)
            }
            if displayed.isEmpty && isSearching {
                Text("未找到匹配的\(language.title)声音")
                    .font(.footnote)
                    .foregroundStyle(MuralColor.secondary)
            } else {
                ForEach(displayed) { option in
                    choice(option.name, subtitle: option.accentSummary, badge: option.qualityBadge, option: option, selected: selected == option.id)
                }
            }
        } header: { Text("\(language.title)本机声音（\(options.count)）") } footer: {
            Text(options.isEmpty ? "未列出这个语种的声音。可到 iPhone「设置 → 辅助功能」下载，再回到这里查看。" : "只影响这个语种的译文，包括历史记录。选择时不会出声；需要对比效果时可点上方「试听当前声音」。")
        }
    }

    private func choice(_ title: String, subtitle: String, badge: String?, option: SpeechVoiceOption?, selected: Bool) -> some View {
        let rowAuditionID = option.map { "system-\($0.id)" }
        let rowPlaying = rowAuditionID != nil && audition.activeID == rowAuditionID && audition.isPlaying
        return HStack(spacing: 8) {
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
                    Spacer(minLength: 4)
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
            .buttonStyle(.borderless)
            .accessibilityLabel(option?.title ?? title)
            .accessibilityAddTraits(selected ? .isSelected : [])
            if let option, let rowAuditionID {
                Button {
                    model.stopSpeaking()
                    var previewPrefs = model.speechPreferences
                    previewPrefs.selectVoice(option.id, for: language, locale: option.language)
                    audition.toggleSystem(id: rowAuditionID, language: language, preferences: previewPrefs)
                } label: {
                    Image(systemName: rowPlaying ? "stop.circle.fill" : "play.circle")
                        .font(.title3)
                        .foregroundStyle(rowPlaying ? MuralColor.alert : MuralColor.orange)
                        .muralIconTarget()
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(rowPlaying ? "停止试听 \(option.name)" : "试听 \(option.name)")
            }
        }
    }
}
