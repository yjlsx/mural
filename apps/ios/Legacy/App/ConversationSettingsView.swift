import SwiftUI
import MuralCore

struct ConversationSettingsView: View {
    @ObservedObject var model: ConversationViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var apiKey = ""
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("完整 WSS 地址", text: realtimeBinding(\.webSocketURL))
                        .keyboardType(.URL)
                        .accessibilityIdentifier("realtime-websocket-url")
                    TextField("实时语音模型", text: realtimeBinding(\.model))
                        .accessibilityIdentifier("realtime-model")
                    Label(model.realtimeConfiguration.isValid ? "地址格式有效" : "请检查 WSS 地址与模型", systemImage: model.realtimeConfiguration.isValid ? "checkmark.circle" : "exclamationmark.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                } header: { Text("实时语音接口") } footer: {
                    Text("此地址必须实现 Soniox 实时 token 协议，普通翻译 Base URL 不能替代。音频发送至该服务；地址格式有效不代表已验证服务兼容性。")
                }

                Section {
                    SecureField("输入实时语音 Key", text: $apiKey)
                        .privacySensitive()
                        .accessibilityIdentifier("realtime-api-key")
                    Button {
                        do { try model.saveRealtimeKey(apiKey); apiKey = ""; message = "已保存实时语音 Key。" }
                        catch { message = error.localizedDescription }
                    } label: { Label(model.hasRealtimeKey ? "更新 Key" : "保存 Key", systemImage: "key") }
                    .disabled(apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if model.hasRealtimeKey {
                        Button(role: .destructive) {
                            do { try model.removeRealtimeKey(); apiKey = ""; message = "已删除实时语音 Key。" }
                            catch { message = error.localizedDescription }
                        } label: { Label("删除 Key", systemImage: "trash") }
                    }
                    if let message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                } header: { Text("实时语音 Key") } footer: {
                    Text("与翻译 Key 分开保存在本机钥匙串。翻译 Base URL、模型和 Key 在翻译页设置中配置；两类服务可能分别计费。")
                }

                Section {
                    Button {
                        model.testRealtimeConnection()
                    } label: {
                        HStack {
                            Label("测试实时语音连接", systemImage: "bolt.horizontal.circle")
                            Spacer()
                            if model.isTestingConnection { ProgressView().controlSize(.small) }
                        }
                    }
                    .disabled(model.isTestingConnection)
                    if let notice = model.noticeMessage {
                        Text(notice).font(.footnote).foregroundStyle(.green)
                    }
                    if let error = model.errorMessage {
                        Text(error).font(.footnote).foregroundStyle(.red)
                    }
                } footer: {
                    Text("只建立连接并发送服务配置，不申请麦克风，也不会发送音频；不代表服务端已确认 Key。")
                }

                Section("接收语言") {
                    ForEach(ConversationLanguage.allCases, id: \.self) { language in
                        Toggle(language.title, isOn: receiverBinding(language))
                    }
                    if !model.conversationPreferences.isValid {
                        Text("请选择两到三种不同的接收语言。")
                            .font(.footnote).foregroundStyle(.red)
                    }
                }

                Section("自动朗读") {
                    Picker("朗读语言", selection: Binding<ConversationLanguage?>(get: { model.conversationPreferences.playbackLanguage }, set: { value in model.updateConversationPreferences { $0.playbackLanguage = value } })) {
                        Text("关闭").tag(ConversationLanguage?.none)
                        ForEach(model.conversationPreferences.distinctReceiverLanguages, id: \.self) { language in
                            Text(language.title).tag(Optional(language))
                        }
                    }
                }

                ForEach(model.conversationPreferences.distinctReceiverLanguages, id: \.self) { language in
                    ConversationVoiceSection(model: model, language: language)
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .navigationTitle("对话设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
        }
    }

    private func realtimeBinding(_ path: WritableKeyPath<RealtimeSpeechConfiguration, String>) -> Binding<String> {
        Binding(get: { model.realtimeConfiguration[keyPath: path] }, set: { value in model.updateRealtimeConfiguration { $0[keyPath: path] = value } })
    }

    private func receiverBinding(_ language: ConversationLanguage) -> Binding<Bool> {
        Binding(get: { model.conversationPreferences.receiverLanguages.contains(language) }, set: { enabled in
            model.updateConversationPreferences {
                $0.receiverLanguages.removeAll { $0 == language }
                if enabled { $0.receiverLanguages.append(language) }
                if !enabled && $0.playbackLanguage == language { $0.playbackLanguage = nil }
            }
        })
    }
}

private struct ConversationVoiceSection: View {
    @ObservedObject var model: ConversationViewModel
    let language: ConversationLanguage
    private let defaultID = "__system_default_voice__"
    private var options: [SpeechVoiceOption] { SpeechVoiceCatalog.options(for: language.title) }
    private var settings: ConversationVoiceSettings { model.conversationPreferences.voices[language.rawValue] ?? ConversationVoiceSettings() }

    var body: some View {
        Section("\(language.title)声音") {
            Picker("声音", selection: Binding(get: {
                guard let id = settings.voiceIdentifier, options.contains(where: { $0.id == id }) else { return defaultID }
                return id
            }, set: { value in update { $0.voiceIdentifier = value == defaultID ? nil : value } })) {
                Text("系统默认").tag(defaultID)
                ForEach(options) { Text($0.title).tag($0.id) }
            }
            Picker("速度", selection: Binding(get: { settings.rate }, set: { rate in update { $0.rate = rate } })) {
                ForEach(SpeechRate.allCases, id: \.self) { Text($0.title).tag($0) }
            }
        }
    }

    private func update(_ change: (inout ConversationVoiceSettings) -> Void) {
        model.updateConversationPreferences { preferences in
            var voice = preferences.voices[language.rawValue] ?? ConversationVoiceSettings()
            change(&voice)
            preferences.voices[language.rawValue] = voice
        }
    }
}
