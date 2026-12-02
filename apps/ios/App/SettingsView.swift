import SwiftUI
import MuralCore

struct SettingsView: View {
    @ObservedObject var model: TranslationViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft: ProviderSettingsDraft
    @State private var saveNotice: SettingsStatusNotice?
    @State private var keyNotice: SettingsStatusNotice?
    private enum Departure: Hashable { case close, switchToSystem }
    private enum Confirmation: Hashable, Identifiable {
        case models(URL), translation(URL, useSavedKey: Bool, closeAfterSave: Bool), discard(Departure), removeKey
        var id: Self { self }
    }
    @State private var confirmation: Confirmation?
    @State private var showingModelPicker = false
    @State private var openPickerAfterFetch = false

    private var loadedModelNames: [String] {
        if case .loaded(let names) = model.modelCatalog { return names }
        return []
    }

    init(model: TranslationViewModel) {
        self.model = model
        _draft = State(initialValue: ProviderSettingsDraft(model.configuration))
    }

    private var canReuseSavedKey: Bool {
        draft.canReuseKey(from: model.configuration, hasBoundKey: model.hasProviderKey)
    }
    private var hasMatchingKey: Bool { draft.matchesSavedEndpoint(model.configuration, hasBoundKey: model.hasProviderKey) }
    private var hasUnsavedProvider: Bool { !model.usesSystemTranslation && draft.hasChanges(from: model.configuration) }
    private var saveAction: ProviderSettingsDraft.SaveAction? {
        model.keychainUnavailable ? nil : draft.saveAction(from: model.configuration, hasBoundKey: model.hasProviderKey)
    }
    private var canFetchModels: Bool {
        !model.keychainUnavailable && model.modelCatalog != .loading && draft.canFetchModels(from: model.configuration, hasBoundKey: model.hasProviderKey)
    }

    private var reauthorizingSavedKey: Bool {
        if case .reauthorize = saveAction { return true }
        return false
    }

    private enum ProviderHint { case invalidKey, reauthorize, needsKey, needsModel }
    private var providerHint: ProviderHint? {
        if draft.hasInvalidKey { return .invalidKey }
        if reauthorizingSavedKey { return .reauthorize }
        guard draft.addressIssue == nil else { return nil }
        if !model.keychainUnavailable && draft.enteredKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !hasMatchingKey { return .needsKey }
        if draft.modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .needsModel }
        return nil
    }

    var body: some View {
        NavigationStack {
            Form {
                Group {
                Section {
                    if #available(iOS 18.0, *) {
                        Picker("翻译方式", selection: Binding(get: { model.usesSystemTranslation ? TranslationService.system : .custom }, set: { service in
                            if service == .system && hasUnsavedProvider { confirmation = .discard(.switchToSystem) }
                            else { selectService(service) }
                        })) {
                            Text("本机翻译").tag(TranslationService.system)
                            Text("自选接口").tag(TranslationService.custom)
                        }
                        .accessibilityIdentifier("translation-service")
                    } else { LabeledContent("翻译方式", value: "自选接口") }
                } footer: {
                    Text(model.usesSystemTranslation ? "无需账号或 Key。首次使用按系统提示下载语言包；语音只使用设备端识别，翻译失败不会转发到外部接口。" : "原文直接发往你授权的服务，可能产生费用。语音识别音频也可能由 Apple 服务器处理。iOS 18 或更新版本可以切换到本机翻译。")
                }
                if model.keychainUnavailable {
                    Section("接口密钥") {
                        Text(TranslationKeychain.KeychainError.unavailable.localizedDescription)
                        KeychainRetryControl(model: model)
                    }
                }
                if !model.usesSystemTranslation { providerSection }
                if #available(iOS 18, *), model.usesSystemTranslation {
                    if model.microphoneMatchesTarget {
                        Section("会话语言包") { Text("麦克风和目标语言都是\(model.configuration.targetLanguage)。请先在会话页更改语音方向，再准备字幕语言包。打字仍按原文语言设置翻译。") }
                    } else if let locale = model.microphoneLocale, let direction = OfflineCaptionDirection(configuration: model.configuration, microphone: locale) {
                        OfflineLanguageSection(direction: direction).id(direction)
                    } else {
                        Section("会话语言包") { Text("先在会话里选择收音语言，再到这里准备字幕语言包。") }
                    }
                }
                Section {
                    Toggle("自动朗读完整译文", isOn: Binding(get: { model.speechPreferences.autoSpeak }, set: { value in model.updateSpeechPreferences { $0.autoSpeak = value } }))
                        .tint(MuralColor.orange)
                        .accessibilityIdentifier("auto-speak-toggle")
                    VStack(alignment: .leading, spacing: 8) {
                        Text("语速")
                            .font(.subheadline)
                            .foregroundStyle(MuralColor.ink)
                        Picker("语速", selection: Binding(get: { model.speechPreferences.rate }, set: { value in model.updateSpeechPreferences { $0.rate = value } })) {
                            ForEach(SpeechRate.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.vertical, 2)
                    NavigationLink("按语言选择声音") { TurnVoiceSettings(model: model) }
                } header: { Text("朗读") } footer: {
                    if model.speechPreferences.autoSpeak { Text("手动点播优先。翻译期间点过喇叭或遇到音频中断，本段只显示译文，不会补播。") }
                }
                Section {
                    Toggle("停顿自动结束本段", isOn: Binding(get: { model.speechPreferences.autoFinishOnPause }, set: { value in model.updateSpeechPreferences { $0.autoFinishOnPause = value } }))
                        .tint(MuralColor.orange)
                        .accessibilityIdentifier("auto-finish-pause-toggle")
                } header: { Text("语音输入") } footer: {
                    Text("说完后停顿约 1.8 秒自动结束收音并翻译，无需每次手动点「结束说话」。也可以随时手动提前结束。")
                }
                if !model.keychainUnavailable && (model.hasTranslationKey || keyNotice != nil) {
                    Section("接口密钥") {
                        if model.hasTranslationKey {
                            Button("删除已保存的 Key") { confirmation = .removeKey }.muralDestructiveAction()
                            Text("删除后不会影响本机翻译；再次使用自选接口时需要重新输入 Key 并授权。")
                                .font(.footnote).foregroundStyle(MuralColor.secondary)
                        }
                        if let keyNotice { SettingsStatus(notice: keyNotice) }
                    }
                }
                Section {
                    NavigationLink("使用帮助") { HelpView() }
                    NavigationLink("隐私与数据") { PrivacyView(store: model.store) }
                    NavigationLink("开源许可") { LicenseView() }
                    LabeledContent("版本", value: versionText)
                        .accessibilityIdentifier("app-version")
                }
                }
                .muralListRows()
            }
            .muralListSurface()
            .navigationTitle("设置").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if hasUnsavedProvider {
                    ToolbarItem(placement: .cancellationAction) { Button("取消") { confirmation = .discard(.close) } }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if hasUnsavedProvider { Button("保存并完成") { requestSave(closeAfterSave: true) }.disabled(saveAction == nil) }
                    else { Button("完成") { dismiss() } }
                }
            }
        }
        .interactiveDismissDisabled(hasUnsavedProvider)
        .onChange(of: model.connectionTest) { _, state in state.notice?.deliver() }
        .onChange(of: model.modelCatalog) { _, state in
            state.announcement(keychainUnavailable: model.keychainUnavailable)?.deliver()
            if case .loaded(let names) = state, !names.isEmpty, openPickerAfterFetch {
                openPickerAfterFetch = false
                showingModelPicker = true
            } else if state != .loading {
                openPickerAfterFetch = false
            }
        }
        .sheet(isPresented: $showingModelPicker) {
            NavigationStack {
                ProviderModelList(names: loadedModelNames, selection: nameBinding)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("完成") { showingModelPicker = false }
                        }
                    }
            }
        }
        .alert(item: $confirmation) { choice in
            switch choice {
            case .models(let url):
                return Alert(title: Text("向这个地址获取模型？"),
                             message: Text("\(url.absoluteString)\n\n只发送 API Key，不发送原文或历史，也不会保存接口设置。" + (url.scheme == "http" ? "\n此局域网连接未加密。" : "")),
                             primaryButton: .default(Text("获取模型")) {
                                 saveNotice = nil
                                 openPickerAfterFetch = true
                                 model.fetchModels(baseURL: draft.address, draftKey: draft.enteredKey, confirmedURL: url)
                             },
                             secondaryButton: .cancel(Text("取消")))
            case .translation(let url, let useSavedKey, let closeAfterSave):
                return Alert(title: Text("允许发送给这个服务？"),
                             message: Text("接收地址：\(url.absoluteString)\n\n" + (useSavedKey ? "将重新授权绑定此地址的已保存 Key；确认本身不会发送草稿。\n" : "") + "原文、翻译方向和 API Key 将发送给这个服务，服务可能保留内容并计费。语音识别音频也可能由 Apple 处理。" + (url.scheme == "http" ? "\n此局域网连接未加密。" : "")),
                             primaryButton: .default(Text("同意并保存")) {
                                 guard saveAction == (useSavedKey ? .reauthorize(url) : .authorize(url)) else { return }
                                 saveProvider(key: useSavedKey ? nil : draft.enteredKey, confirmedSavedEndpoint: useSavedKey ? url : nil, closeAfterSave: closeAfterSave)
                             }, secondaryButton: .cancel(Text("取消")))
            case .discard(let departure):
                return Alert(title: Text("放弃未保存的接口修改？"), message: Text("草稿中的地址、模型和 Key 不会保存，也不会发送原文。"),
                             primaryButton: .destructive(Text(departure == .close ? "放弃并关闭" : "放弃并切换")) {
                                 if departure == .close { dismiss() } else { selectService(.system) }
                             }, secondaryButton: .cancel(Text("继续编辑")))
            case .removeKey:
                return Alert(title: Text("删除已保存的接口 Key？"), message: Text("将从本机钥匙串移除当前 Key 并撤销接口授权。翻译历史和未保存的输入不会改变。"),
                             primaryButton: .destructive(Text("删除 Key")) {
                                 do {
                                     try model.removeTranslationKey()
                                     let removed = SettingsStatusNotice.success("已删除保存的接口 Key。")
                                     saveNotice = nil
                                     keyNotice = removed
                                     removed.deliver()
                                 } catch {
                                     let failure = SettingsStatusNotice.failure(error.localizedDescription)
                                     keyNotice = model.keychainUnavailable ? nil : failure
                                     failure.deliver()
                                 }
                             }, secondaryButton: .cancel(Text("取消")))
            }
        }
    }

    private func selectService(_ service: TranslationService) {
        guard (service == .system) != model.usesSystemTranslation else { return }
        model.updateConfiguration { $0.service = service }
        draft = ProviderSettingsDraft(model.configuration)
        saveNotice = nil
        keyNotice = nil
    }

    private var versionText: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        return AppVersionText.describe(version: version, build: build)
    }

    private func requestSave(closeAfterSave: Bool) {
        switch saveAction {
        case .update: saveProvider(key: nil, closeAfterSave: closeAfterSave)
        case .authorize(let url): confirmation = .translation(url, useSavedKey: false, closeAfterSave: closeAfterSave)
        case .reauthorize(let url): confirmation = .translation(url, useSavedKey: true, closeAfterSave: closeAfterSave)
        case nil: break
        }
    }

    private func saveProvider(key: String?, confirmedSavedEndpoint: URL? = nil, closeAfterSave: Bool) {
        do {
            try model.configureProvider(baseURL: draft.address, model: draft.modelName, key: key, confirmedSavedEndpoint: confirmedSavedEndpoint,
                                        usesModelDefaultTemperature: draft.usesModelDefaultTemperature,
                                        usesConversationContext: draft.usesConversationContext)
            draft = ProviderSettingsDraft(model.configuration)
            let saved = SettingsStatusNotice.success(confirmedSavedEndpoint != nil ? "已重新授权原接口，未发送草稿。" : (key == nil ? "已更新模型配置，继续使用当前授权接口。" : "已保存。现在可以测试接口。"))
            keyNotice = nil
            saveNotice = saved
            if closeAfterSave { dismiss() } else { saved.deliver() }
        } catch {
            let failure = SettingsStatusNotice.failure(error.localizedDescription)
            saveNotice = model.keychainUnavailable ? nil : failure
            failure.deliver()
        }
    }

    private func resetFeedback(resetCatalog: Bool = true) {
        if resetCatalog { model.resetModelCatalog() }
        model.resetConnectionTest()
        saveNotice = nil
        keyNotice = nil
    }

    private var nameBinding: Binding<String> {
        Binding(get: { draft.modelName }, set: { draft.modelName = $0; resetFeedback(resetCatalog: false) })
    }

    private struct ProviderPreset: Identifiable {
        let id: String
        let title: String
        let baseURL: String
        let defaultModel: String
        let recommendedModels: [String]
    }

    private static let providerPresets: [ProviderPreset] = [
        ProviderPreset(id: "deepseek", title: "DeepSeek", baseURL: "https://api.deepseek.com/v1", defaultModel: "deepseek-chat",
                       recommendedModels: ["deepseek-chat", "deepseek-reasoner"]),
        ProviderPreset(id: "qwen", title: "通义千问", baseURL: "https://dashscope.aliyuncs.com/compatible-mode/v1", defaultModel: "qwen-plus",
                       recommendedModels: ["qwen-plus", "qwen-turbo", "qwen-max", "qwen-mt-turbo"]),
        ProviderPreset(id: "siliconflow", title: "硅基流动", baseURL: "https://api.siliconflow.cn/v1", defaultModel: "Qwen/Qwen2.5-7B-Instruct",
                       recommendedModels: ["Qwen/Qwen2.5-7B-Instruct", "Qwen/Qwen2.5-14B-Instruct", "deepseek-ai/DeepSeek-V3"]),
        ProviderPreset(id: "gemini", title: "Gemini", baseURL: "https://generativelanguage.googleapis.com/v1beta/openai", defaultModel: "gemini-2.5-flash",
                       recommendedModels: ["gemini-2.5-flash", "gemini-2.5-flash-lite", "gemini-2.5-pro"]),
        ProviderPreset(id: "openrouter", title: "OpenRouter", baseURL: "https://openrouter.ai/api/v1", defaultModel: "openai/gpt-4o-mini",
                       recommendedModels: ["openai/gpt-4o-mini", "google/gemini-2.5-flash", "anthropic/claude-3.5-haiku"]),
        ProviderPreset(id: "openai", title: "OpenAI", baseURL: "https://api.openai.com/v1", defaultModel: "gpt-4o-mini",
                       recommendedModels: ["gpt-4o-mini", "gpt-4.1-mini", "gpt-4.1-nano"]),
        ProviderPreset(id: "ollama", title: "局域网 Ollama", baseURL: "http://192.168.1.100:11434/v1", defaultModel: "qwen2.5:7b",
                       recommendedModels: ["qwen2.5:7b", "qwen2.5:14b", "llama3.2:latest"])
    ]

    private var matchingPreset: ProviderPreset? {
        let normalized = draft.address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        return Self.providerPresets.first { $0.baseURL.lowercased() == normalized }
    }

    private var quickModelChoices: [String] {
        if !loadedModelNames.isEmpty {
            let presetRecommended = matchingPreset?.recommendedModels.filter { loadedModelNames.contains($0) } ?? []
            var seen = Set<String>()
            var ordered: [String] = []
            for item in presetRecommended + loadedModelNames where seen.insert(item).inserted {
                ordered.append(item)
                if ordered.count >= 6 { break }
            }
            return ordered
        }
        return matchingPreset?.recommendedModels ?? []
    }

    private var modelSuggestionStrip: some View {
        let choices = quickModelChoices
        return VStack(alignment: .leading, spacing: 5) {
            Text(loadedModelNames.isEmpty ? "该服务商常用模型（点按直接填入）" : "已获取模型快捷点选")
                .font(.caption)
                .foregroundStyle(MuralColor.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(choices, id: \.self) { name in
                        let selected = draft.modelName.trimmingCharacters(in: .whitespacesAndNewlines) == name
                        Button {
                            draft.modelName = name
                            resetFeedback(resetCatalog: false)
                        } label: {
                            HStack(spacing: 4) {
                                if selected {
                                    Image(systemName: "checkmark")
                                        .font(.caption2.weight(.bold))
                                        .accessibilityHidden(true)
                                }
                                Text(verbatim: name)
                                    .lineLimit(1)
                            }
                            .font(.caption.weight(selected ? .semibold : .medium))
                            .foregroundStyle(selected ? MuralColor.actionText : MuralColor.ink)
                            .padding(.horizontal, 11)
                            .frame(minHeight: 28)
                            .background(selected ? MuralColor.orange : MuralColor.cream, in: Capsule())
                            .overlay(Capsule().strokeBorder(selected ? Color.clear : MuralColor.hairline, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
        .padding(.vertical, 1)
    }

    private func applyPreset(_ preset: ProviderPreset) {
        draft.changeAddress(to: preset.baseURL)
        draft.modelName = preset.defaultModel
        resetFeedback()
    }

    private var providerStatusRow: some View {
        let ready = !model.needsProviderSetup && !hasUnsavedProvider
        let symbol = hasUnsavedProvider ? "pencil.circle.fill" : (ready ? "checkmark.seal.fill" : "slider.horizontal.3")
        let title: String
        let detail: String
        if hasUnsavedProvider {
            title = "有未保存的接口修改"
            detail = "保存授权后生效，文字与语音共用此接口"
        } else if ready, let host = model.configuration.normalizedBaseURL?.host {
            title = "自选接口已就绪"
            detail = "\(host) · \(model.configuration.model)"
        } else {
            title = "尚未授权外部接口"
            detail = "选择常用服务商或手动填写，文字与语音共用"
        }
        return HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(ready || hasUnsavedProvider ? MuralColor.orange : MuralColor.secondary)
                .frame(width: 32, height: 32)
                .background(ready || hasUnsavedProvider ? MuralColor.butter : MuralColor.cream, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MuralColor.ink)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(MuralColor.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            if ready, let mode = model.providerSpeechMode {
                Text(mode.rawValue)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(MuralColor.orange)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(MuralColor.butter, in: Capsule())
            }
        }
        .padding(.vertical, 2)
    }

    private var providerPresetStrip: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("常用服务商快捷填入")
                .font(.caption)
                .foregroundStyle(MuralColor.secondary)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(Self.providerPresets) { preset in
                        let active = draft.address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == preset.baseURL.lowercased()
                        Button { applyPreset(preset) } label: {
                            HStack(spacing: 4) {
                                if active {
                                    Image(systemName: "checkmark")
                                        .font(.caption2.weight(.bold))
                                        .accessibilityHidden(true)
                                }
                                Text(preset.title)
                            }
                            .font(.caption.weight(active ? .semibold : .medium))
                            .foregroundStyle(active ? MuralColor.actionText : MuralColor.ink)
                            .padding(.horizontal, 11)
                            .frame(minHeight: 28)
                            .background(active ? MuralColor.orange : MuralColor.cream, in: Capsule())
                            .overlay(Capsule().strokeBorder(active ? Color.clear : MuralColor.hairline, lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("填入 \(preset.title) 接口预设")
                        .accessibilityHint("只填入地址和推荐模型，不会保存或发送请求")
                        .accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
            }
        }
        .padding(.vertical, 1)
    }

    private var providerSection: some View {
        let hint = providerHint
        return Group {
            Section {
                providerStatusRow
                providerPresetStrip
                HStack(spacing: 10) {
                    Image(systemName: "link")
                        .font(.subheadline)
                        .foregroundStyle(MuralColor.secondary)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    TextField("接口地址", text: Binding(get: { draft.address }, set: { draft.changeAddress(to: $0); resetFeedback() }))
                        .keyboardType(.URL).accessibilityIdentifier("base-url")
                }
                if let issue = draft.addressIssue {
                    Text(issue.guidance).font(.footnote).foregroundStyle(MuralColor.secondary).accessibilityIdentifier("provider-address-guidance")
                }
                HStack(spacing: 10) {
                    Image(systemName: "key.fill")
                        .font(.subheadline)
                        .foregroundStyle(MuralColor.secondary)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    SecureField(reauthorizingSavedKey ? "已保存 Key，留空可重新授权" : (canReuseSavedKey ? "已保存 Key，留空可继续使用" : "API Key"), text: Binding(
                        get: { draft.enteredKey },
                        set: { draft.enteredKey = $0; resetFeedback() }
                    )).privacySensitive().accessibilityIdentifier("api-key")
                }
            } header: { Text("OpenAI 兼容接口") } footer: {
                SettingsFooter {
                    switch hint {
                    case .invalidKey: Text("API Key 中不能包含空格或换行。请核对后再保存或获取模型。").foregroundStyle(MuralColor.alert)
                    case .reauthorize: Text("本机有绑定此地址的 Key。确认接收地址后才能使用；重新授权不会发送原文。")
                    case .needsKey: Text("请为此地址输入 API Key，再获取模型列表或手动填写模型名称。")
                    case .needsModel, nil: EmptyView()
                    }
                    if draft.modelsURL?.scheme == "http" {
                        Text("局域网接口（如 Ollama、LM Studio）请将地址中的 IP 改为电脑的局域网地址；若服务无需密钥，API Key 可填任意占位词（如 ollama）。")
                    }
                    Text("文字翻译与语音对话共用同一个自选接口。Key 仅存本机钥匙串；更换地址需重新输入 Key。")
                }
            }
            Section {
                if model.modelCatalog == .loading {
                    Button { model.resetModelCatalog(userCancelled: true) } label: {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small).accessibilityHidden(true)
                            Text("停止获取模型列表")
                        }
                    }
                } else {
                    Button {
                        if let url = draft.modelsURL { confirmation = .models(url) }
                    } label: {
                        Label(loadedModelNames.isEmpty ? "获取模型列表" : "重新获取模型列表", systemImage: "square.stack.3d.up")
                            .fontWeight(.semibold)
                            .foregroundStyle(canFetchModels ? MuralColor.orange : MuralColor.secondary)
                    }
                    .disabled(!canFetchModels)
                    .accessibilityIdentifier("fetch-models")
                }
                if case .loaded(let names) = model.modelCatalog {
                    NavigationLink {
                        ProviderModelList(names: names, selection: nameBinding)
                    } label: {
                        HStack {
                            Label("选择模型（\(names.count)）", systemImage: "list.bullet.rectangle.portrait")
                                .fontWeight(.semibold)
                                .foregroundStyle(MuralColor.orange)
                            Spacer(minLength: 8)
                            if !draft.modelName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Text(draft.modelName)
                                    .font(.caption)
                                    .foregroundStyle(MuralColor.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .accessibilityIdentifier("choose-fetched-model")
                } else if let notice = model.modelCatalog.notice(keychainUnavailable: model.keychainUnavailable) {
                    SettingsStatus(notice: notice)
                }
                if !quickModelChoices.isEmpty {
                    modelSuggestionStrip
                }
                HStack(spacing: 10) {
                    Image(systemName: "cpu")
                        .font(.subheadline)
                        .foregroundStyle(MuralColor.secondary)
                        .frame(width: 18)
                        .accessibilityHidden(true)
                    TextField("模型名称（可手动填写）", text: nameBinding).accessibilityIdentifier("model-name")
                }
                Toggle("使用模型默认温度", isOn: Binding(get: { draft.usesModelDefaultTemperature }, set: { draft.usesModelDefaultTemperature = $0; resetFeedback(resetCatalog: false) }))
                    .tint(MuralColor.orange)
                    .accessibilityIdentifier("model-default-temperature")
                Toggle("附带近期对话上下文", isOn: Binding(get: { draft.usesConversationContext }, set: { draft.usesConversationContext = $0; resetFeedback(resetCatalog: false) }))
                    .tint(MuralColor.orange)
                    .accessibilityIdentifier("conversation-context-toggle")
                if !model.needsProviderSetup && !hasUnsavedProvider, let endpoint = model.configuration.endpointURL {
                    Picker("语音字幕模式", selection: Binding(
                        get: { model.providerSpeechMode },
                        set: { chosen in
                            if let chosen { _ = model.selectProviderSpeechMode(chosen, for: endpoint) }
                        }
                    )) {
                        if model.providerSpeechMode == nil {
                            Text("首次说话时选择").tag(Optional<ProviderSpeechMode>.none)
                        }
                        Text(ProviderSpeechMode.finalOnly.rawValue).tag(Optional(ProviderSpeechMode.finalOnly))
                        Text(ProviderSpeechMode.live.rawValue).tag(Optional(ProviderSpeechMode.live))
                    }
                    .accessibilityIdentifier("provider-speech-mode-picker")
                }
            } header: { Text("模型") } footer: {
                SettingsFooter {
                    if hint == .needsModel { Text("请选择一个模型，或填写服务商提供的模型名称，再保存接口。") }
                    Text(draft.usesModelDefaultTemperature ? "请求不带温度参数，由模型自行决定。部分推理模型只接受这种方式。" : "默认以较低温度（0.2）请求，译文更稳定。若模型因此返回 HTTP 400，可打开此项后保存并重试。")
                    if draft.usesConversationContext {
                        Text("开启后，自选接口会附带当前会话最近 3 轮的原文与译文，帮助准确翻译代词和追问；清空会话后重置，连接测试不发送历史。")
                    }
                    if !model.needsProviderSetup && !hasUnsavedProvider {
                        Text("语音字幕模式会为当前接口记住，清空会话或重开应用无需重复选择。「仅翻译定稿」只发完整语句，「边说边译」会在说话时分次发送临时原文。")
                    }
                }
            }
            Section {
                Button { requestSave(closeAfterSave: false) } label: {
                    Label(reauthorizingSavedKey ? "重新授权已保存的 Key" : (saveAction == .update ? "更新接口配置" : "保存并授权接口"),
                          systemImage: reauthorizingSavedKey ? "key.viewfinder" : "checkmark.shield.fill")
                        .fontWeight(.semibold)
                        .foregroundStyle(saveAction == nil ? MuralColor.secondary : MuralColor.orange)
                }
                .disabled(saveAction == nil)
                if canReuseSavedKey && !hasUnsavedProvider {
                    if model.connectionTest == .testing {
                        Button { model.resetConnectionTest(userCancelled: true) } label: {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small).accessibilityHidden(true)
                                Text("停止连接测试")
                            }
                        }
                    } else {
                        Button { saveNotice = nil; model.testConnection() } label: {
                            Label("发送测试请求", systemImage: "antenna.radiowaves.left.and.right")
                        }
                    }
                    if let notice = model.connectionTest.notice { SettingsStatus(notice: notice) }
                }
                if let saveNotice { SettingsStatus(notice: saveNotice) }
            } footer: {
                SettingsFooter {
                    if hasUnsavedProvider { Text(model.keychainUnavailable ? "修改尚未保存。恢复读取后可继续保存，也可点「取消」放弃。" : "接口修改尚未保存。点「保存并完成」应用修改，或点「取消」放弃。") }
                    Text("主动翻译时，原文会发往已授权接口。语音识别音频可能由 Apple 处理。测试会发送一条不含历史内容的请求。")
                }
            }
        }
        .textInputAutocapitalization(.never).autocorrectionDisabled()
    }
}

private struct SettingsFooter<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 6) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct KeychainRetryControl: View {
    @ObservedObject var model: TranslationViewModel
    @State private var checked = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button("重新检查钥匙串") {
                model.refreshCredentialStatus()
                checked = model.keychainUnavailable
            }
            .accessibilityHint("只读取本机状态，不测试接口或发送原文")
            if checked { Text("仍无法读取，请稍后再试。").font(.footnote).foregroundStyle(MuralColor.secondary) }
        }
    }
}

private struct ProviderModelList: View {
    let names: [String]
    @Binding var selection: String
    @State private var query = ""
    @State private var selectedFamily: String?
    @Environment(\.dismiss) private var dismiss

    private static let familyFilters: [(title: String, keywords: [String])] = [
        ("GPT", ["gpt", "o1", "o3", "o4"]),
        ("Gemini", ["gemini"]),
        ("DeepSeek", ["deepseek"]),
        ("Qwen", ["qwen"]),
        ("Claude", ["claude"]),
        ("Llama", ["llama"]),
        ("GLM", ["glm"]),
        ("Mistral", ["mistral"])
    ]

    private var availableFamilies: [String] {
        guard names.count > 12 else { return [] }
        return Self.familyFilters.compactMap { family in
            names.contains { name in
                let lower = name.lowercased()
                return family.keywords.contains { lower.contains($0) }
            } ? family.title : nil
        }
    }

    private var matches: [String] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let byFamily: [String]
        if let selectedFamily, let family = Self.familyFilters.first(where: { $0.title == selectedFamily }) {
            byFamily = names.filter { name in
                let lower = name.lowercased()
                return family.keywords.contains { lower.contains($0) }
            }
        } else {
            byFamily = names
        }
        let filtered = trimmed.isEmpty ? byFamily : byFamily.filter { $0.localizedCaseInsensitiveContains(trimmed) }
        if trimmed.isEmpty && selectedFamily == nil && filtered.contains(selection) {
            return [selection] + filtered.filter { $0 != selection }
        }
        return filtered
    }

    var body: some View {
        List(matches, id: \.self) { name in
            Button { selection = name; dismiss() } label: {
                HStack(spacing: 10) {
                    Text(verbatim: name)
                        .font(.body.weight(name == selection ? .semibold : .regular))
                        .foregroundStyle(MuralColor.ink)
                    Spacer()
                    if name == selection {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(MuralColor.orange)
                            .accessibilityHidden(true)
                    }
                }
                .contentShape(Rectangle())
            }
            .accessibilityAddTraits(name == selection ? .isSelected : [])
            .muralListRows()
        }
        .muralListSurface()
        .safeAreaInset(edge: .top) {
            let families = availableFamilies
            if !families.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        familyChip(title: "全部 · \(names.count)", active: selectedFamily == nil) { selectedFamily = nil }
                        ForEach(families, id: \.self) { family in
                            familyChip(title: family, active: selectedFamily == family) {
                                selectedFamily = (selectedFamily == family) ? nil : family
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
                .background(MuralColor.cream)
                .overlay(alignment: .bottom) { Rectangle().fill(MuralColor.hairline).frame(height: 1) }
            }
        }
        .overlay { if matches.isEmpty { ContentUnavailableView.search(text: query) } }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索模型名称")
        .navigationTitle("选择模型（\(names.count)）")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func familyChip(title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(active ? .semibold : .medium))
                .foregroundStyle(active ? MuralColor.actionText : MuralColor.secondary)
                .padding(.horizontal, 12)
                .frame(minHeight: 30)
                .background(active ? MuralColor.orange : MuralColor.paper, in: Capsule())
                .overlay(Capsule().strokeBorder(active ? Color.clear : MuralColor.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
