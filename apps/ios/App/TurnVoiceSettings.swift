import SwiftUI
import MuralCore

struct TurnVoiceSettings: View {
    @ObservedObject var model: TranslationViewModel
    @State private var language: ConversationLanguage
    @State private var catalog: (language: ConversationLanguage, options: [SpeechVoiceOption])?
    @Environment(\.scenePhase) private var scenePhase

    init(model: TranslationViewModel) {
        self.model = model
        _language = State(initialValue: ConversationLanguage.allCases.first { $0.title == model.configuration.targetLanguage } ?? .zh)
    }

    var body: some View {
        Form {
            Group {
                Picker("朗读语言", selection: $language) {
                    ForEach(ConversationLanguage.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if let catalog, catalog.language == language { voiceList(catalog.options) }
                else { ProgressView("正在读取本机声音…") }
            }
            .muralListRows()
        }
        .muralListSurface()
        .navigationTitle("朗读声音")
        .onChange(of: language, initial: true) { _, new in reload(for: new) }
        .onChange(of: scenePhase) { _, phase in if phase == .active { reload(for: language) } }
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
            choice("系统自动选择", option: nil, selected: selected == nil && !missing)
            ForEach(options) { option in choice(option.title, option: option, selected: selected == option.id) }
        } header: { Text("\(language.title)声音") } footer: {
            Text(options.isEmpty ? "未列出这个语种的声音。可到 iPhone「设置 → 辅助功能」下载，再回到这里查看。" : "只影响这个语种的译文，包括历史记录。选择时不会出声；声音若被移除，朗读会尝试同语种的可用声音。")
        }
    }

    private func choice(_ title: String, option: SpeechVoiceOption?, selected: Bool) -> some View {
        Button {
            model.updateSpeechPreferences { $0.selectVoice(option?.id, for: language, locale: option?.language) }
        } label: {
            HStack {
                Text(verbatim: title).foregroundStyle(.primary)
                Spacer()
                if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
            }.contentShape(Rectangle())
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
