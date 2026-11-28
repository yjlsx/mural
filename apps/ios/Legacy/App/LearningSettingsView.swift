import SwiftUI
import MuralCore

struct LearningSettingsView: View {
    let store: LearningSettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var draft: LearningAPIConfiguration
    @State private var key = ""
    @State private var hasKey = false
    @State private var error: String?
    @State private var confirmingDelete = false
    @State private var confirmingCredentialReuse = false

    init(store: LearningSettingsStore) {
        self.store = store
        _draft = State(initialValue: store.configuration)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("学习 API") {
                    TextField("Base URL", text: $draft.baseURL)
                        .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("评估模型", text: $draft.assessmentModel)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    TextField("实时学习模型", text: $draft.liveModel)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                }
                Section {
                    SecureField(hasKey ? "留空保留现有密钥" : "API Key", text: $key)
                        .textInputAutocapitalization(.never).autocorrectionDisabled()
                    Text(hasKey ? "本机已保存学习密钥" : "尚未保存学习密钥").font(.footnote)
                    if hasKey {
                        Button("删除学习密钥", role: .destructive) { confirmingDelete = true }
                    }
                } header: { Text("独立密钥") } footer: {
                    Text("只保存在本机 Keychain，不修改翻译或多人识别的密钥。")
                }
                Section("接口兼容性") {
                    Text("原版学习需要 Responses 结构化评估及 live/sessions WebRTC 会话。只支持 Chat Completions 的翻译接口不能直接用于学习。默认模型名称沿用原版，请按服务实际支持的模型修改。")
                    Text("保存配置不代表接口已连通。")
                }
                if let error { Section { Text(error).foregroundStyle(.red) } }
                if let message = store.loadError { Section { Text(message).foregroundStyle(.red) } }
            }
            .navigationTitle("学习接口设置")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("保存") { requestSave() }.disabled(!draft.isValid) }
            }
            .onAppear { hasKey = TranslationKeychain.read(credential: .learning) != nil }
            .alert("将现有密钥用于新地址？", isPresented: $confirmingCredentialReuse) {
                Button("确认使用并保存", role: .destructive) { save() }
                Button("取消", role: .cancel) {}
            } message: {
                Text("学习 API 地址已更改，但没有填写新密钥。继续后，现有密钥及学习数据将发送到：" + (draft.normalizedBaseURL?.absoluteString ?? ""))
            }
            .confirmationDialog("删除本机学习密钥？不会影响其他接口。", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("删除", role: .destructive) {
                    do { try TranslationKeychain.remove(credential: .learning); hasKey = false; key = "" }
                    catch { self.error = error.localizedDescription }
                }
            }
        }
    }

    private func requestSave() {
        if draft.requiresCredentialReuseConfirmation(from: store.configuration, hasStoredKey: hasKey, replacementKey: key) {
            confirmingCredentialReuse = true
        } else { save() }
    }

    private func save() {
        do {
            guard draft.isValid else { throw LearningAPIClient.APIError.invalidConfiguration }
            let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedKey.isEmpty { try TranslationKeychain.save(trimmedKey, credential: .learning) }
            try store.save(draft)
            key = ""
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
