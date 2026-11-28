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
                    Toggle("自动朗读完整译文", isOn: Binding(get: { model.speechPreferences.autoSpeak }, set: { value in model.updateSpeechPreferences { $0.autoSpeak = value } }))
                        .tint(MuralColor.orange)
                        .accessibilityIdentifier("auto-speak-toggle")
                    Picker("语速", selection: Binding(get: { model.speechPreferences.rate }, set: { value in model.updateSpeechPreferences { $0.rate = value } })) {
                        ForEach(SpeechRate.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                    NavigationLink("按语言选择声音") { TurnVoiceSettings(model: model) }
                } header: { Text("朗读") } footer: {
                    if model.speechPreferences.autoSpeak { Text("手动点播优先。翻译期间点过喇叭或遇到音频中断，本段只显示译文，不会补播。") }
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
        .onChange(of: model.modelCatalog) { _, state in state.announcement(keychainUnavailable: model.keychainUnavailable)?.deliver() }
        .alert(item: $confirmation) { choice in
            switch choice {
            case .models(let url):
                return Alert(title: Text("向这个地址获取模型？"),
                             message: Text("\(url.absoluteString)\n\n只发送 API Key，不发送原文或历史，也不会保存接口设置。" + (url.scheme == "http" ? "\n此局域网连接未加密。" : "")),
                             primaryButton: .default(Text("获取模型")) { saveNotice = nil; model.fetchModels(baseURL: draft.address, draftKey: draft.enteredKey, confirmedURL: url) },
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
                                        usesModelDefaultTemperature: draft.usesModelDefaultTemperature)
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

    private var providerSection: some View {
        let hint = providerHint
        return Group {
            Section {
                TextField("接口地址", text: Binding(get: { draft.address }, set: { draft.changeAddress(to: $0); resetFeedback() }))
                    .keyboardType(.URL).accessibilityIdentifier("base-url")
                if let issue = draft.addressIssue {
                    Text(issue.guidance).font(.footnote).foregroundStyle(MuralColor.secondary).accessibilityIdentifier("provider-address-guidance")
                }
                SecureField(reauthorizingSavedKey ? "已保存 Key，留空可重新授权" : (canReuseSavedKey ? "已保存 Key，留空可继续使用" : "API Key"), text: Binding(
                    get: { draft.enteredKey },
                    set: { draft.enteredKey = $0; resetFeedback() }
                )).privacySensitive().accessibilityIdentifier("api-key")
            } header: { Text("OpenAI 兼容接口") } footer: {
                SettingsFooter {
                    switch hint {
                    case .invalidKey: Text("API Key 中不能包含空格或换行。请核对后再保存或获取模型。").foregroundStyle(MuralColor.alert)
                    case .reauthorize: Text("本机有绑定此地址的 Key。确认接收地址后才能使用；重新授权不会发送原文。")
                    case .needsKey: Text("请为此地址输入 API Key，再获取模型列表或手动填写模型名称。")
                    case .needsModel, nil: EmptyView()
                    }
                    Text("Key 仅存本机钥匙串；更换地址需重新输入 Key。")
                }
            }
            Section {
                if model.modelCatalog == .loading {
                    Button("停止获取模型列表") { model.resetModelCatalog(userCancelled: true) }
                } else {
                    Button("获取模型列表") {
                        if let url = draft.modelsURL { confirmation = .models(url) }
                    }.disabled(!canFetchModels).accessibilityIdentifier("fetch-models")
                }
                if case .loaded(let names) = model.modelCatalog {
                    NavigationLink("选择模型（\(names.count)）") { ProviderModelList(names: names, selection: nameBinding) }
                } else if let notice = model.modelCatalog.notice(keychainUnavailable: model.keychainUnavailable) {
                    SettingsStatus(notice: notice)
                }
                TextField("模型名称（可手动填写）", text: nameBinding).accessibilityIdentifier("model-name")
                Toggle("使用模型默认温度", isOn: Binding(get: { draft.usesModelDefaultTemperature }, set: { draft.usesModelDefaultTemperature = $0; resetFeedback(resetCatalog: false) }))
                    .tint(MuralColor.orange)
                    .accessibilityIdentifier("model-default-temperature")
            } header: { Text("模型") } footer: {
                SettingsFooter {
                    if hint == .needsModel { Text("请选择一个模型，或填写服务商提供的模型名称，再保存接口。") }
                    Text(draft.usesModelDefaultTemperature ? "请求不带温度参数，由模型自行决定。部分推理模型只接受这种方式。" : "默认以较低温度（0.2）请求，译文更稳定。若模型因此返回 HTTP 400，可打开此项后保存并重试。")
                }
            }
            Section {
                Button(reauthorizingSavedKey ? "重新授权已保存的 Key" : (saveAction == .update ? "更新接口配置" : "保存并授权接口")) { requestSave(closeAfterSave: false) }
                    .fontWeight(.semibold)
                    .disabled(saveAction == nil)
                if canReuseSavedKey && !hasUnsavedProvider {
                    if model.connectionTest == .testing {
                        Button("停止连接测试") { model.resetConnectionTest(userCancelled: true) }
                    } else {
                        Button("发送测试请求") { saveNotice = nil; model.testConnection() }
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
    @Environment(\.dismiss) private var dismiss
    private var matches: [String] { query.isEmpty ? names : names.filter { $0.localizedCaseInsensitiveContains(query) } }

    var body: some View {
        List(matches, id: \.self) { name in
            Button { selection = name; dismiss() } label: {
                HStack { Text(name); Spacer(); if name == selection { Image(systemName: "checkmark").accessibilityHidden(true) } }
                    .contentShape(Rectangle())
            }
            .accessibilityAddTraits(name == selection ? .isSelected : [])
            .muralListRows()
        }
        .muralListSurface()
        .overlay { if matches.isEmpty { ContentUnavailableView.search(text: query) } }
        .searchable(text: $query, prompt: "搜索模型名称")
        .navigationTitle("选择模型")
    }
}
