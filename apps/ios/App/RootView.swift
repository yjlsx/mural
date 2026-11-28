import SwiftUI
import UIKit
import AVFoundation
import MuralCore

struct RootView<TranslationJob: View>: View {
    @ObservedObject var model: TranslationViewModel
    private let translationJob: (DeviceTranslationRequest) -> TranslationJob
    private enum Tab: Hashable { case translate, history }
    @State private var tab = Tab.translate
    @State private var showingSettings = false
    @State private var showingTextInput = false
    @State private var presentedHistoryTurn: TranslationRecord?
    @StateObject private var display = ConversationDisplay()
    @Environment(\.scenePhase) private var scenePhase

    init(model: TranslationViewModel, @ViewBuilder translationJob: @escaping (DeviceTranslationRequest) -> TranslationJob) {
        self.model = model
        self.translationJob = translationJob
    }

    var body: some View {
        TabView(selection: $tab) {
            NavigationStack {
                TranslationView(model: model, showingSettings: $showingSettings, showingTextInput: $showingTextInput, isSelected: tab == .translate, display: display)
                    .background {
                        if let request = model.activeDeviceRequest { translationJob(request).id(request.id) }
                    }
                    .navigationTitle("即时翻译")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button { showingSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                                .accessibilityLabel("设置")
                        }
                    }
            }
            .tabItem { Label("翻译", systemImage: "waveform") }
            .tag(Tab.translate)

            NavigationStack {
                HistoryView(store: model.store, speakingTurnID: model.speakingTurnID, playbackIssue: model.playbackIssue,
                            toggleSpeech: model.toggleSpeech, replaySlowly: model.replaySlowly, visibleRecordsChanged: { ids in
                    if tab == .history { model.stopPlaybackIfHidden(among: ids) }
                }, presentTranslation: { record in
                    model.stopSpeaking()
                    presentedHistoryTurn = record
                }, copyTranslation: { model.copy($0.translatedText, showsNotice: false) }, startTranslating: { tab = .translate }) { record in
                    guard model.useOriginal(from: record) else { return }
                    showingTextInput = true
                    tab = .translate
                }
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    if let turn = model.speakingTurn { CurrentPlaybackControl(turn: turn, slowly: model.isSlowReplay, stop: model.stopPlayback(of:)) }
                }
            }
                .fullScreenCover(item: $presentedHistoryTurn, onDismiss: model.stopSpeaking) { record in
                    TurnPresentationView(turn: record, model: model)
                        .modifier(ConversationDisplayScope(display: display, surface: .presentedTurn, enabled: true))
                }
                .tabItem { Label("历史", systemImage: "clock.arrow.circlepath") }
                .tag(Tab.history)
        }
        .tint(MuralColor.ink)
        .sheet(isPresented: $showingSettings) { SettingsView(model: model) }
        .onChange(of: tab) { _, _ in model.suspend() }
        .onReceive(model.statusEvents) { $0.deliver() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.protectedDataDidBecomeAvailableNotification)) { _ in
            if scenePhase == .active { model.refreshCredentialStatus() }
            if model.store.historyIssue == .unreadable { model.store.reloadHistory() }
        }
        .onChange(of: showingSettings) { _, _ in model.suspend() }
        .onChange(of: scenePhase, initial: true) { _, phase in model.updateScenePhase(phase) }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.mediaServicesWereResetNotification)) { _ in
            model.mediaServicesWereReset()
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: DispatchQueue.main)) { notification in
            if let type = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
               type == AVAudioSession.InterruptionType.began.rawValue { model.interruptAudio() }
        }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: DispatchQueue.main)) { notification in
            let reason = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init(rawValue:))
            model.audioRouteChanged(reason ?? .unknown)
        }
    }
}

struct TranslationView: View {
    @ObservedObject var model: TranslationViewModel
    @Binding var showingSettings: Bool
    @Binding var showingTextInput: Bool
    let isSelected: Bool
    let display: ConversationDisplay
    @State private var presentedTurn: TranslationRecord?
    @State private var presentedReply: PresentedReply?
    @State private var languageSide: LanguageSide?
    @State private var choosingPreview = false
    @State private var choosingSpeechDirection = false
    @State private var consentRequest: RecordingConsent?
    @State private var confirmingClear = false
    @State private var pendingInputClear: TextTurnControl?
    @State private var showingParkedDrafts = false
    @State private var draftPendingDiscard: ConversationDraft?
    @State private var followsNewest = true
    @FocusState private var editingText: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.scenePhase) private var scenePhase

    private var conversationIsActive: Bool { isSelected && !showingSettings && scenePhase == .active }
    private var compactLanguageControls: Bool { dynamicTypeSize >= .xxLarge || showingTextInput }
    private var languageDirection: String { "\(model.configuration.sourceLanguage) → \(model.configuration.targetLanguage)" }
    private var firstTurnHint: (title: String, symbol: String, text: String) {
        if model.needsProviderSetup && model.keychainUnavailable { return ("暂时读不到已保存的 Key", "lock", "可以先打字留作草稿。解锁后点「重新检查钥匙串」，不会开麦或发送原文。") }
        if model.needsProviderSetup {
            if #unavailable(iOS 18) { return ("先设置翻译接口", "slider.horizontal.3", "iOS 17 需要使用你自己的翻译接口。可以先打字，设置接口后再发送这段草稿。") }
            return ("先设置翻译接口", "slider.horizontal.3", "先点「设置翻译接口」确认接收地址，也可以先用键盘写下草稿。")
        }
        if model.microphoneMatchesTarget { return ("先调整语音方向", "arrow.left.arrow.right", "麦克风和目标语言都是\(model.configuration.targetLanguage)。点「调整语音方向」选择要说或要译成的语言；也可以点键盘打字。") }
        if model.microphoneLocale == nil { return ("先选择收音语言", "globe", "点「选择收音语言」告诉麦克风要听哪种语言，或点键盘打字。") }
        return ("开始第一段", "mic", "点「说话」开始第一段。说完后，点这段右下角的喇叭听译文。不方便开口时，点键盘。")
    }
    private var hasTimelineActivity: Bool {
        !model.turns.isEmpty || model.speechPhase != .idle || model.isTranslating || model.turnRecovery != nil ||
            model.errorMessage != nil || model.noticeMessage != nil || model.speechInputFallback != nil ||
            model.hasUnfinishedSource || !model.parkedDrafts.isEmpty
    }

    var body: some View {
        let needsSetup = model.needsProviderSetup
        VStack(spacing: 8) {
            if !compactLanguageControls {
                HStack(spacing: 12) {
                    languageButton(.source)
                    Button { model.swapLanguages() } label: {
                        Image(systemName: "arrow.2.squarepath")
                            .font(.subheadline.weight(.semibold))
                            .muralIconTarget()
                            .background(MuralColor.butter, in: Circle())
                    }
                    .accessibilityLabel("交换语言")
                    .accessibilityIdentifier("swap-languages")
                    .buttonStyle(.plain)
                    .disabled(model.configuration.sourceLanguage == "自动识别")
                    languageButton(.target)
                }
                .font(.subheadline)
                .foregroundStyle(MuralColor.secondary)
            }

            conversation
            if model.speechPhase == .idle && showingTextInput && !model.isTranslating { sourcePanel }
            HStack(spacing: 12) {
                if model.speechPhase == .idle && !model.isTranslating {
                    Button {
                        if !showingTextInput { model.prepareKeyboardInput() }
                        showingTextInput.toggle()
                    } label: {
                        Image(systemName: showingTextInput ? "keyboard.chevron.compact.down" : "keyboard")
                            .muralSymbolSwap(showingTextInput)
                            .muralIconTarget()
                    }
                    .accessibilityLabel(showingTextInput ? "收起文字输入" : "输入或修改文字")
                    .accessibilityIdentifier("toggle-text-input")
                }
                if needsSetup && model.speechPhase == .idle && !model.isTranslating {
                    if model.keychainUnavailable {
                        KeychainRetryControl(model: model).buttonStyle(MuralActionButtonStyle())
                    } else {
                        Button("设置翻译接口") { showingSettings = true }.buttonStyle(MuralActionButtonStyle())
                    }
                } else if model.isTranslating || (model.speechPhase == .idle && showingTextInput) {
                    translateButton
                } else if model.speechPhase == .finishing {
                    Label(replyControls.finishing, systemImage: "mic.slash")
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .accessibilityIdentifier("speech-finishing")
                } else { listeningButton }
            }
            if !model.usesSystemTranslation, !needsSetup, let destination = model.configuration.endpointURL, let host = destination.host {
                let mode = model.providerSpeechMode?.rawValue ?? "选择字幕模式"
                Button { showRecordingChoice(for: destination, action: .setMode) } label: {
                    Label("\(mode) · 发往 \(host)", systemImage: "chevron.up.chevron.down")
                        .font(.caption).lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1).truncationMode(.middle)
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .accessibilityLabel("查看接收地址和字幕模式").accessibilityValue("\(mode)，\(host)")
                .accessibilityHint("仅更改之后的录音，不会打开麦克风")
                .disabled(model.speechPhase != .idle || model.isTranslating)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .onChange(of: showingTextInput) { _, visible in editingText = visible }
        .onChange(of: model.turns.last?.id) { _, id in if id != nil { showingTextInput = false } }
        .onChange(of: model.configuration.approvedEndpoint) { _, _ in choosingPreview = false }
        .alert(consentRequest?.title ?? "字幕模式", isPresented: $choosingPreview, presenting: consentRequest) { request in
            Button("边说边译") { confirmRecordingChoice(.live, request: request) }
            Button("仅翻译定稿") { confirmRecordingChoice(.finalOnly, request: request) }
            Button("取消", role: .cancel) {}
        } message: { request in
            Text("接收地址：\(request.endpoint.absoluteString)\n\n边说边译会分次发送临时原文，服务商可能逐次计费。仅翻译定稿只发送完整语句。语音识别音频可能由 Apple 处理。")
        }
        .toolbar {
            if compactLanguageControls {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button("原文语言：\(selectedLanguage(.source))") { chooseLanguage(.source) }
                        Button("目标语言：\(selectedLanguage(.target))") { chooseLanguage(.target) }
                        Button("交换语言") { model.swapLanguages() }
                            .disabled(model.configuration.sourceLanguage == "自动识别")
                    } label: { Label("翻译方向", systemImage: "globe") }
                    .accessibilityLabel("翻译方向").accessibilityValue(languageDirection)
                    .accessibilityIdentifier("language-direction")
                }
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button(model.typedReplyLanguage?.keyboardReplyActions.submit ?? "翻译并收起", action: submitTextTurn)
                .disabled(model.isTranslating || !canTranslate)
                .accessibilityIdentifier("keyboard-translate-button")
                Button(model.typedReplyLanguage?.keyboardReplyActions.hide ?? "收起键盘") { editingText = false }
            }
        }
        .background(MuralColor.cream)
        .foregroundStyle(MuralColor.ink)
        .sheet(item: $languageSide) { side in
            LanguageChoiceView(side: side, selection: selectedLanguage(side), microphoneLanguage: Binding(
                get: { model.speechPreferences.automaticMicrophoneLanguage },
                set: { language in model.updateSpeechPreferences { $0.automaticMicrophoneLanguage = language } }
            )) { name in
                model.updateConfiguration { configuration in
                    switch side {
                    case .source: configuration.selectSourceLanguage(name)
                    case .target: configuration.selectTargetLanguage(name)
                    }
                }
                languageSide = nil
            }
        }
        .modifier(ConversationDisplayScope(display: display, surface: .captions, enabled: model.speechPhase.needsCaptionDisplay && !showingSettings))
        .onChange(of: conversationIsActive) { _, active in if !active { presentedReply = nil } }
        .fullScreenCover(item: $presentedTurn, onDismiss: finishPresentation) { turn in
            TurnPresentationView(turn: turn, model: model) { reply in
                guard presentedTurn?.id == turn.id, conversationIsActive, model.speechPhase == .idle, !model.isTranslating else { return }
                model.stopSpeaking()
                presentedReply = reply
                presentedTurn = nil
            }
                .modifier(ConversationDisplayScope(display: display, surface: .presentedTurn, enabled: true))
        }
    }

    private func finishPresentation() {
        model.stopSpeaking()
        let reply = presentedReply
        presentedReply = nil
        guard let reply, conversationIsActive else { return }
        switch reply {
        case .spoken(let direction): if !replyUnavailable { requestRecording(reply: direction) }
        case .typed(let direction): openTypedReply(direction)
        }
    }

    private func selectedLanguage(_ side: LanguageSide) -> String {
        side == .source ? model.configuration.sourceLanguage : model.configuration.targetLanguage
    }

    private func chooseLanguage(_ side: LanguageSide) {
        editingText = false
        model.suspend()
        languageSide = side
    }

    private func languageButton(_ side: LanguageSide) -> some View {
        Button { chooseLanguage(side) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(side.title).font(.caption).foregroundStyle(MuralColor.secondary)
                    Text(selectedLanguage(side))
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(MuralColor.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.down").font(.caption)
            }
            .padding(.horizontal, 14).frame(maxWidth: .infinity, minHeight: 58)
            .background(MuralColor.paper, in: RoundedRectangle(cornerRadius: 14))
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(MuralColor.secondary.opacity(0.16)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(side.title).accessibilityValue(selectedLanguage(side))
        .accessibilityIdentifier(side == .source ? "source-language" : "target-language")
    }

    private var sourcePanel: some View {
        let clipboard = (model.typedReplyLanguage ?? .zh).draftClipboardActions
        let control = model.textTurnControl
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                TextField(model.typedReplyLanguage?.keyboardReplyActions.type ?? "输入或修改原文", text: $model.sourceText, axis: .vertical)
                    .focused($editingText)
                    .lineLimit(1...(dynamicTypeSize.isAccessibilitySize ? 2 : 3))
                    .accessibilityIdentifier("source-text")
                if model.sourceText.isEmpty {
                    PasteButton(payloadType: String.self) { values in
                        guard showingTextInput, !showingSettings, presentedTurn == nil, let text = values.first else { return }
                        model.pasteIntoEmptyDraft(text, for: control)
                    }
                    .id(control)
                    .labelStyle(.iconOnly)
                    .accessibilityIdentifier("paste-text-button")
                    .accessibilityLabel(Text(verbatim: clipboard.paste))
                } else {
                    Button { model.copy(model.sourceText) } label: { Image(systemName: "doc.on.doc").muralIconTarget() }
                        .accessibilityLabel(Text(verbatim: clipboard.copy))
                        .accessibilityHint(Text(verbatim: clipboard.hint))
                        .accessibilityIdentifier("copy-current-input")
                    clearInputButton
                }
            }
            HStack(spacing: 6) {
                if !model.sourceText.isEmpty && model.input.content.isEmpty {
                    Text(verbatim: model.typedReplyLanguage?.keyboardReplyActions.type ?? "请输入可见文字")
                        .font(.caption).foregroundStyle(MuralColor.secondary)
                }
                Spacer(minLength: 0)
                Text("\(model.input.characterCount.formatted()) / \(TranslationConfiguration.maximumInputCharacters.formatted())")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(model.input.exceedsLimit ? MuralColor.alert : MuralColor.secondary)
                    .accessibilityLabel("待翻译字符数：\(model.input.characterCount)，最多 \(TranslationConfiguration.maximumInputCharacters)，不含首尾空白")
                    .accessibilityIdentifier("source-count-label")
                if model.suggestedSplitPoint != nil { splitDraftButton }
                else if model.input.exceedsLimit {
                    Text("请缩短原文")
                        .font(.caption)
                        .foregroundStyle(MuralColor.alert)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 4)
        .background(MuralColor.paper, in: RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(MuralColor.secondary.opacity(0.12)))
    }

    private var clearInputButton: some View {
        let words = (model.typedReplyLanguage ?? .zh).clearDraftActions
        let control = model.textTurnControl
        return Button { pendingInputClear = control } label: {
            Image(systemName: "xmark.circle.fill").muralIconTarget()
        }
        .accessibilityLabel(Text(verbatim: words.clear))
        .accessibilityIdentifier("clear-current-input")
        .alert(Text(verbatim: words.question), isPresented: Binding(get: { pendingInputClear != nil }, set: { if !$0 { pendingInputClear = nil } }), presenting: pendingInputClear) { requested in
            Button(words.keep, role: .cancel) {}
            Button(words.clear, role: .destructive) { model.clearKeyboardDraft(requested) }
        }
        .onDisappear { pendingInputClear = nil }
    }

    private var conversation: some View {
        VStack(spacing: 0) {
            if !showingTextInput || model.isTranslating || model.speechPhase != .idle { conversationHeader }
            let browsingDrafts = showingParkedDrafts && !model.parkedDrafts.isEmpty && model.speechPhase == .idle && !model.isTranslating
            CaptionTimeline(followsNewest: $followsNewest, hasActivity: hasTimelineActivity && !browsingDrafts) { width in
                let laneInset: CGFloat = width >= 320 && dynamicTypeSize < .xxLarge ? 20 : 0
                if compactLanguageControls {
                    Text(languageDirection).font(.subheadline.weight(.semibold))
                }
                Text(model.deliveryDescription).font(.caption).foregroundStyle(MuralColor.secondary)
                if !showingTextInput && model.turns.isEmpty && model.parkedDrafts.isEmpty && !model.hasUnfinishedSource && model.turnRecovery == nil && model.speechInputFallback == nil && model.speechPhase == .idle && !model.isTranslating {
                    let hint = firstTurnHint
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .center, spacing: 12) {
                            Image(systemName: hint.symbol)
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(MuralColor.orange)
                                .frame(width: 48, height: 48)
                                .background(MuralColor.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 15))
                                .accessibilityHidden(true)
                            Text(hint.title)
                                .font(.headline)
                                .accessibilityAddTraits(.isHeader)
                        }
                        .padding(.bottom, 4)
                        Text(hint.text)
                            .font(.subheadline)
                            .foregroundStyle(MuralColor.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .muralCard(MuralColor.paper)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("first-turn-guidance")
                }
                if !model.turns.isEmpty {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(model.turns) { turn in turnCard(turn, laneInset: laneInset) }
                    }
                }
                if !model.parkedDrafts.isEmpty && model.speechPhase == .idle && !model.isTranslating { parkedDraftList }
                if model.speechPhase != .idle || model.isTranslating { draftCard(laneInset: laneInset) }
                else if model.hasUnfinishedSource && !showingTextInput { unfinishedCard(model.turnRecovery) }
                if let fallback = model.speechInputFallback { speechFallbackCard(fallback) }
                if let error = model.errorMessage {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(MuralColor.alert).accessibilityHidden(true)
                        Text(error)
                    }
                    .font(.subheadline)
                }
                if model.speechPhase == .idle && !model.isTranslating {
                    if model.turnRecovery == .chooseSourceLanguage || model.turnRecovery == .changeLanguagePair { languageRecoveryButton(.source) }
                    if model.turnRecovery == .chooseTargetLanguage || model.turnRecovery == .changeLanguagePair { languageRecoveryButton(.target) }
                }
                if model.turnRecovery == .checkProvider && model.speechPhase == .idle && !model.isTranslating && !model.needsProviderSetup {
                    Button("检查翻译接口设置") { showingSettings = true }
                        .muralProminentButton()
                        .accessibilityHint("保留本段原文，不会重新发送")
                }
                if let notice = model.noticeMessage {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Image(systemName: "info.circle").accessibilityHidden(true)
                        Text(notice)
                    }
                    .font(.footnote).foregroundStyle(MuralColor.secondary)
                }
            }
            if let turn = model.speakingTurn { CurrentPlaybackControl(turn: turn, slowly: model.isSlowReplay, stop: model.stopPlayback(of:)) }
        }
    }

    private var conversationHeader: some View {
        HStack {
            Text("本次会话").font(.headline).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if hasTimelineActivity {
                Button { followsNewest.toggle() } label: {
                    let label = Label(followsNewest ? "跟随中" : "回到最新", systemImage: followsNewest ? "pause.circle" : "arrow.down.circle")
                    Group {
                        if dynamicTypeSize >= .xxLarge { label.labelStyle(.iconOnly) } else { label }
                    }
                    .muralIconTarget()
                }
                .accessibilityLabel(followsNewest ? "暂停跟随最新字幕" : "回到最新并继续跟随字幕")
                .accessibilityIdentifier("follow-captions")
            }
            if !model.turns.isEmpty || !model.parkedDrafts.isEmpty || model.hasUnfinishedSource {
                Button { confirmingClear = true } label: {
                    Image(systemName: "trash").muralIconTarget()
                }
                .accessibilityLabel("清空会话")
                .confirmationDialog("清空屏幕上的会话？已保存的历史不受影响。", isPresented: $confirmingClear, titleVisibility: .visible) {
                    Button("清空会话", role: .destructive) { model.clearConversation(); showingParkedDrafts = false; followsNewest = true }
                } message: {
                    Text("未存入历史的译文、待翻译原文和暂存草稿也会清除。")
                }
            }
        }
        .font(.footnote)
    }

    private func speechFallbackCard(_ fallback: SpeechInputFallback) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: fallback.message)
            if let direction = fallback.reply {
                if fallback.canRetryVoice {
                    Button("再用\(direction.source.title)说一次") { requestRecording(reply: direction) }
                        .accessibilityHint("重试这一段回复，译成\(direction.target.title)")
                }
                Button("用\(direction.source.title)打字回复") { openTypedReply(direction) }
                    .accessibilityHint("译成\(direction.target.title)，不会立即发送")
            } else {
                Button("改用键盘输入") {
                    model.prepareKeyboardInput()
                    showingTextInput = true
                    editingText = true
                }
            }
            if case .permission(.blocked(let issue)) = fallback.reason, issue.offersSettings, let settings = URL(string: UIApplication.openSettingsURLString) { Link("打开系统设置", destination: settings) }
        }
        .buttonStyle(.bordered)
        .frame(maxWidth: .infinity, alignment: .leading)
        .muralCard(MuralColor.paper)
    }

    private var parkedDraftList: some View {
        DisclosureGroup(isExpanded: $showingParkedDrafts) {
            ForEach(model.parkedDrafts.reversed()) { draft in
                HStack {
                    Button {
                        guard model.restoreDraft(id: draft.id) else { return }
                        showingParkedDrafts = false
                        showingTextInput = true
                        editingText = true
                    } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(draft.displayTitle).font(.caption)
                            Text(verbatim: draft.text).lineLimit(2)
                        }
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                    .accessibilityHint("恢复到输入框，不会立即翻译")
                    Button { draftPendingDiscard = draft } label: {
                        Image(systemName: "trash").muralIconTarget()
                    }
                    .accessibilityLabel("丢弃这份暂存草稿")
                    .accessibilityValue(Text(verbatim: "\(draft.displayTitle)，\(draft.excerpt)"))
                }
            }
        } label: { Label("暂存草稿（\(model.parkedDrafts.count)）", systemImage: "tray") }
        .alert(item: $draftPendingDiscard) { draft in
            Alert(title: Text("丢弃这份暂存草稿？"),
                  message: Text(verbatim: "\(draft.displayTitle)\n\(draft.excerpt)\n\n仅移除这份草稿，当前输入、其他草稿和历史不变。此操作不能撤销。"),
                  primaryButton: .destructive(Text("丢弃本份")) {
                      model.discardParkedDraft(id: draft.id)
                      if model.parkedDrafts.isEmpty { showingParkedDrafts = false }
                  }, secondaryButton: .cancel(Text("取消")))
        }
        .muralCard(MuralColor.paper)
    }

    private func unfinishedCard(_ recovery: TurnRecovery?) -> some View {
        let title = switch recovery {
        case .reviewSource: "原文待核对"
        case .retryTranslation: "本段尚未译完"
        case .shortenSource: "原文需要分段或缩短"
        case .checkProvider: "请先核对翻译接口"
        case .chooseSourceLanguage, .chooseTargetLanguage, .changeLanguagePair: "请调整本段翻译方向"
        case nil: "待翻译原文"
        }
        return VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: "pencil.line").font(.headline).accessibilityAddTraits(.isHeader)
            Text(verbatim: model.sourceText).lineLimit(3)
            ViewThatFits(in: .horizontal) {
                HStack { recoveryActions(recovery) }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading) { recoveryActions(recovery) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .muralCard(MuralColor.paper)
    }

    private func languageRecoveryButton(_ side: LanguageSide) -> some View {
        Button("选择\(side.title)") { chooseLanguage(side) }
            .buttonStyle(.bordered)
            .accessibilityHint("保留本段原文，不会自动翻译")
            .accessibilityIdentifier("recover-\(side.rawValue)-language")
    }

    @ViewBuilder private func recoveryActions(_ recovery: TurnRecovery?) -> some View {
        if model.suggestedSplitPoint != nil { splitDraftButton }
        if recovery == .retryTranslation && canTranslate {
            Button("重试本段", action: submitTextTurn).muralProminentButton()
        } else if recovery == .checkProvider && canTranslate {
            Button("已核对，重试本段", action: submitTextTurn).buttonStyle(.bordered)
        }
        Button(recovery == nil ? "继续编辑" : "核对原文") {
            model.prepareKeyboardInput()
            showingTextInput = true
        }.buttonStyle(.bordered)
            .accessibilityIdentifier("resume-current-draft")
    }

    private var splitDraftButton: some View {
        Button("拆成两段") {
            if model.splitCurrentDraft() { showingTextInput = true }
        }
        .buttonStyle(.bordered)
        .accessibilityHint("前段放入输入框，后段暂存，不会自动翻译")
        .accessibilityIdentifier("split-source-draft")
    }

    private var listeningStatus: String {
        let source = model.captureSourceLabel.map { "\($0)收音中" } ?? "正在聆听"
        if model.livePreviewsEnabled { return "\(source) · 临时译文可能修订" }
        if model.previewInterruption?.providerFailure != nil { return "\(source) · 已暂停发送" }
        return "\(source) · 说完后翻译"
    }

    private func directionHeading(source: String, target: String) -> some View {
        Text("\(source) → \(Text(verbatim: target).fontWeight(.semibold))")
            .font(.caption).foregroundStyle(MuralColor.secondary)
            .accessibilityLabel(source == "自动识别" ? "自动识别原文，译成\(target)" : "\(source)译成\(target)")
            .accessibilityAddTraits(.isHeader)
    }

    private func lanePadding(for pair: TurnLanguagePair?, inset: CGFloat) -> EdgeInsets {
        let lane = pair?.lane(relativeTo: model.firstTurnPair) ?? .neutral
        return EdgeInsets(top: 0, leading: lane == .reverse ? inset : 0, bottom: 0, trailing: lane == .forward ? inset : 0)
    }

    private func draftCard(laneInset: CGFloat) -> some View {
        let source = model.captureReply?.source.title ?? model.configuration.sourceLanguage
        let target = model.captureReply?.target.title ?? model.configuration.targetLanguage
        let prompts = (model.captureLocale?.language.languageCode.flatMap { ConversationLanguage(rawValue: $0.identifier) } ?? .zh).microphonePrompts
        return VStack(alignment: .leading, spacing: 8) {
            directionHeading(source: model.captureLocale.map(ConversationLanguage.displayName(for:)) ?? source, target: target)
            switch model.speechPhase {
            case .requestingPermission: ProgressView("请在系统弹窗中允许语音识别和麦克风…")
            case .starting, .awaitingAudio: ProgressView(prompts.wait)
            case .listening:
                if !model.receivedPartial {
                    Text(verbatim: prompts.ready).font(.title3.weight(.semibold))
                        .accessibilityIdentifier("microphone-ready")
                }
                ListeningStatusLabel(text: listeningStatus).accessibilityIdentifier("speech-listening-status")
            case .finishing: EmptyView()
            case .idle: ProgressView("正在翻译完整原文…")
            }
            if let issue = model.previewInterruption {
                Text(issue.message).font(.footnote).foregroundStyle(MuralColor.secondary)
            }
            let translation = model.speechPhase == .idle ? model.translatedText : model.previewText
            if !translation.isEmpty {
                TimelineTranslation { Text(verbatim: translation).font(.title3).accessibilityIdentifier("draft-translation") }
                if let excerpt = model.pendingCaptionExcerpt {
                    Text("待译原文：\(excerpt)")
                        .font(.caption).foregroundStyle(MuralColor.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .accessibilityIdentifier("pending-source-excerpt")
                }
            }
            if model.speechPhase == .idle { Text(model.sourceText).foregroundStyle(MuralColor.secondary) }
            else if model.receivedPartial {
                Text("\(Text(verbatim: model.caption.repeated).fontWeight(.semibold))\(Text(verbatim: model.caption.tentative).foregroundStyle(MuralColor.secondary))")
                    .accessibilityLabel(Text(verbatim: model.sourceText))
            }
            if model.speechPhase == .finishing {
                let control = model.recordingControl
                Button { model.performRecordingControl(control) } label: {
                    Label(replyControls.cancelWait, systemImage: "xmark.circle").frame(minHeight: 44)
                }
                .accessibilityIdentifier("cancel-final-wait")
            }
        }
        .font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
        .muralCard(MuralColor.paper)
        .padding(lanePadding(for: TurnLanguagePair(source: source, target: target), inset: laneInset))
    }

    private func turnCard(_ turn: TranslationRecord, laneInset: CGFloat) -> some View {
        let playing = model.speakingTurnID == turn.id
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                directionHeading(source: turn.effectiveSourceLanguage, target: turn.targetLanguage)
                Spacer(minLength: 4)
                TurnHistoryFavorite(store: model.store, id: turn.id)
            }
            Text(turn.translatedText).font(.title3).textSelection(.enabled).accessibilityIdentifier("translated-text")
            TurnOriginalText(text: turn.sourceText) { followsNewest = false }
            TurnHistoryRecovery(store: model.store, turn: turn)
            if let issue = model.playbackIssue, issue.turnID == turn.id { TurnPlaybackNotice(issue: issue) }
            turnActionLayout {
                replyControl(turn)
                HStack(spacing: 2) {
                    Menu {
                        SlowReplayAction { model.replaySlowly(turn) }.disabled(model.speechPhase != .idle)
                        if let direction = ReplyDirection(to: turn) {
                            Button { openTypedReply(direction) } label: { Label("用\(direction.source.title)打字回复", systemImage: "keyboard") }
                                .disabled(model.speechPhase != .idle || model.isTranslating)
                        } else if turn.sourceLanguage == "自动识别" {
                            Menu("用\(turn.targetLanguage)打字回复") {
                                Section("回复要译成哪种语言？") { ReplyLanguageChoices(turn: turn, action: openTypedReply) }
                            }
                            .disabled(model.speechPhase != .idle || model.isTranslating)
                        }
                        Button {
                            guard model.useOriginal(from: turn) else { return }
                            showingTextInput = true
                            editingText = true
                        } label: { Label("编辑本段原文", systemImage: "pencil") }
                        .disabled(model.speechPhase != .idle || model.isTranslating)
                        Button { model.copy(turn.translatedText) } label: { Label("复制本段译文", systemImage: "doc.on.doc") }
                            .accessibilityHint("仅复制到本机，10 分钟内可粘贴")
                        ShareLink(item: turn.translatedText) { Label("分享本段译文", systemImage: "square.and.arrow.up") }
                        if turn.sourceLanguage == "自动识别", ReplyDirection(to: turn) != nil {
                            Menu("选择语音回复的目标语言") { ReplyLanguageChoices(turn: turn) { requestRecording(reply: $0) } }
                                .disabled(replyUnavailable)
                        }
                    } label: { Image(systemName: "ellipsis.circle").muralIconTarget() }
                    .accessibilityLabel("更多本段操作")
                    TurnPresentationButton(turn: turn) {
                        editingText = false
                        model.stopSpeaking()
                        presentedTurn = turn
                    }
                    .disabled(model.speechPhase != .idle || model.isTranslating)
                    TurnPlaybackButton(turn: turn, playing: playing, replaySlowly: { model.replaySlowly(turn) }) { model.toggleSpeech(turn) }
                        .disabled(model.speechPhase != .idle)
                }
                .frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .muralCard(MuralColor.butter)
        .padding(lanePadding(for: TurnLanguagePair(turn: turn), inset: laneInset))
    }

    private var replyUnavailable: Bool { model.speechPhase != .idle || model.isTranslating || model.needsProviderSetup }

    private func openTypedReply(_ direction: ReplyDirection) {
        guard model.prepareTypedReply(direction) else { return }
        showingParkedDrafts = false
        showingTextInput = true
        editingText = true
    }

    @ViewBuilder private func replyControl(_ turn: TranslationRecord) -> some View {
        Group {
            if let direction = ReplyDirection(to: turn) {
                Button { requestRecording(reply: direction) } label: {
                    Label("用\(turn.targetLanguage)回复", systemImage: "arrowshape.turn.up.left")
                }
                .accessibilityHint("开始听\(direction.source.title)，译成\(direction.target.title)")
            } else if turn.sourceLanguage == "自动识别" {
                Menu {
                    Section("回复要译成哪种语言？") { ReplyLanguageChoices(turn: turn) { requestRecording(reply: $0) } }
                } label: { Label("用\(turn.targetLanguage)回复", systemImage: "arrowshape.turn.up.left") }
            }
        }
        .font(.subheadline)
        .frame(minHeight: 44)
        .disabled(replyUnavailable)
    }

    private var listeningButton: some View {
        let control = model.recordingControl
        let symbol = switch control {
        case .start: model.microphoneMatchesTarget ? "arrow.left.arrow.right" : "mic.fill"
        case .finish: "stop.fill"
        case .cancelStart, .cancelWait: "xmark"
        }
        let emphasis: MuralActionButtonStyle.Emphasis = switch control {
        case .start, .finish: .primary
        case .cancelStart, .cancelWait: .quiet
        }
        return Button {
            if case .start = control { requestRecording(using: control) }
            else { model.performRecordingControl(control) }
        } label: {
            Label(microphoneTitle, systemImage: symbol)
        }
        .buttonStyle(MuralActionButtonStyle(emphasis: emphasis))
        .accessibilityLabel(microphoneTitle).accessibilityHint(microphoneHint)
        .accessibilityIdentifier("listen-button")
        .disabled(model.isTranslating)
        .sheet(isPresented: $choosingSpeechDirection) {
            SpeechDirectionChoiceView(sharedLanguage: model.configuration.targetLanguage) { side, language in
                if side == .source, model.configuration.sourceLanguage == "自动识别" {
                    model.updateSpeechPreferences { $0.automaticMicrophoneLanguage = language }
                } else {
                    model.updateConfiguration {
                        switch side {
                        case .source: $0.selectSourceLanguage(language.title)
                        case .target: $0.selectTargetLanguage(language.title)
                        }
                    }
                }
                choosingSpeechDirection = false
            }
        }
    }

    private struct RecordingConsent {
        enum Action { case setMode, start(RecordingControl, ReplyDirection?) }
        let endpoint: URL
        let action: Action
        var title: String {
            switch action {
            case .setMode: "下一段的字幕模式"
            case .start: "选择字幕模式并开始说话"
            }
        }
    }

    private func showRecordingChoice(for endpoint: URL, action: RecordingConsent.Action) {
        consentRequest = RecordingConsent(endpoint: endpoint, action: action)
        choosingPreview = true
    }

    private func requestRecording(reply: ReplyDirection? = nil, using expected: RecordingControl? = nil) {
        let control = expected ?? model.recordingControl
        guard case .start = control, control == model.recordingControl else { return }
        editingText = false
        if reply == nil {
            guard model.microphoneLocale != nil else { chooseLanguage(.source); return }
            if model.microphoneMatchesTarget { choosingSpeechDirection = true; return }
        }
        if !model.usesSystemTranslation, let endpoint = model.configuration.endpointURL, model.providerSpeechMode == nil {
            showRecordingChoice(for: endpoint, action: .start(control, reply))
        } else {
            performTurnAction { model.performRecordingControl(control, reply: reply) }
        }
    }

    private func confirmRecordingChoice(_ mode: ProviderSpeechMode, request: RecordingConsent) {
        if case .start(let control, _) = request.action, control != model.recordingControl { return }
        guard model.selectProviderSpeechMode(mode, for: request.endpoint), case .start(let control, let reply) = request.action else { return }
        performTurnAction { model.performRecordingControl(control, reply: reply) }
    }

    private func performTurnAction(_ action: () -> Void) {
        let wasIdle = model.speechPhase == .idle && !model.isTranslating
        action()
        if wasIdle && (model.speechPhase != .idle || model.isTranslating) {
            showingParkedDrafts = false
            followsNewest = true
        }
    }

    private var submitTextTurn: () -> Void {
        let control = model.textTurnControl
        return {
            guard case .submit = control, control == model.textTurnControl else { return }
            editingText = false
            performTurnAction { model.performTextTurnControl(control) }
        }
    }

    private var translateButton: some View {
        let control = model.textTurnControl
        let words = (model.typedReplyLanguage ?? .zh).keyboardReplyActions
        let cancel: Bool
        switch control {
        case .cancel: cancel = true
        case .submit: cancel = false
        }
        let action: () -> Void = cancel ? { model.performTextTurnControl(control) } : submitTextTurn
        return Button(action: action) {
            Label(cancel ? words.cancel : words.submit, systemImage: cancel ? "xmark" : "arrow.right")
        }
        .buttonStyle(MuralActionButtonStyle(emphasis: cancel ? .quiet : .primary))
        .id(control)
        .accessibilityIdentifier("translate-button")
        .disabled(model.speechPhase != .idle || (!cancel && !canTranslate))
    }

    private var canTranslate: Bool {
        !model.needsProviderSetup && model.speechPhase == .idle && model.input.canSubmit
    }

    private var turnActionLayout: AnyLayout {
        dynamicTypeSize >= .xxLarge ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 2))
    }

    private var replyControls: (cancel: String, finish: String, finishing: String, cancelWait: String) {
        (model.captureReply?.source ?? .zh).recordingActions
    }

    private var microphoneTitle: String {
        switch model.speechPhase {
        case .idle:
            if model.microphoneMatchesTarget { return "调整语音方向" }
            return model.microphoneLocale.map { "说话 · \(ConversationLanguage.displayName(for: $0))" } ?? "选择收音语言"
        case .requestingPermission: return model.captureReply == nil ? "取消本次说话" : replyControls.cancel
        case .starting, .awaitingAudio: return replyControls.cancel
        case .listening: return replyControls.finish
        case .finishing: return replyControls.cancelWait
        }
    }

    private var microphoneHint: String {
        if let language = model.captureReply?.source, language != .zh { return "" }
        switch model.speechPhase {
        case .idle:
            if model.microphoneMatchesTarget { return "麦克风和目标语言相同。点按可更改其中一项，不会录音。" }
            return model.microphoneLocale == nil ? "打开原文语言列表，不会录音。" : "开始本段字幕。要更换麦克风听的语言，请点原文语言。"
        case .requestingPermission: return "放弃本次启动。即使随后授权，也不会录音。"
        case .starting, .awaitingAudio: return "取消语音识别启动。"
        case .listening: return "结束说话并翻译识别出的完整语句。"
        case .finishing: return "取消等待最终识别结果。"
        }
    }
}

private extension ConversationLanguage {
    var recordingActions: (cancel: String, finish: String, finishing: String, cancelWait: String) {
        switch self {
        case .zh: ("取消启动", "结束说话", "麦克风已关闭，正在确认句尾…", "取消等待句尾")
        case .en: ("Cancel start", "Finish speaking", "Microphone off · Finishing transcript…", "Cancel wait")
        case .ja: ("開始をキャンセル", "発話を終了", "マイクはオフです。認識結果を確定中…", "待機をキャンセル")
        case .ko: ("시작 취소", "말하기 종료", "마이크 꺼짐 · 마지막 말 확인 중…", "기다리기 취소")
        case .fr: ("Annuler le démarrage", "Terminer la prise de parole", "Micro coupé · Transcription en cours…", "Annuler l’attente")
        case .de: ("Start abbrechen", "Sprechen beenden", "Mikrofon aus · Text wird fertiggestellt…", "Warten abbrechen")
        case .es: ("Cancelar inicio", "Terminar de hablar", "Micrófono apagado · Finalizando la transcripción…", "Cancelar la espera")
        case .ru: ("Отменить запуск", "Завершить речь", "Микрофон выключен · Завершается распознавание…", "Отменить ожидание")
        case .pt: ("Cancelar início", "Concluir fala", "Microfone desligado · Concluindo a transcrição…", "Cancelar espera")
        case .it: ("Annulla avvio", "Termina intervento", "Microfono spento · Trascrizione in corso…", "Annulla attesa")
        case .ar: ("إلغاء البدء", "إنهاء التحدث", "الميكروفون متوقف · جارٍ إكمال النص…", "إلغاء الانتظار")
        case .hi: ("शुरुआत रद्द करें", "बोलना समाप्त करें", "माइक्रोफ़ोन बंद है · अंतिम शब्द लिखे जा रहे हैं…", "इंतज़ार रद्द करें")
        case .th: ("ยกเลิกการเริ่ม", "พูดจบแล้ว", "ปิดไมโครโฟนแล้ว · กำลังยืนยันคำสุดท้าย…", "ยกเลิกการรอ")
        case .vi: ("Hủy bắt đầu", "Nói xong", "Micrô đã tắt · Đang hoàn tất bản chép lời…", "Hủy chờ")
        }
    }

    var microphonePrompts: (wait: String, ready: String) {
        switch self {
        case .zh: ("正在准备麦克风…", "现在可以说话了")
        case .en: ("Getting the microphone ready…", "Speak now")
        case .ja: ("マイクを準備しています…", "お話しください")
        case .ko: ("마이크 준비 중…", "이제 말씀하세요")
        case .fr: ("Préparation du micro…", "Vous pouvez parler")
        case .de: ("Mikrofon wird vorbereitet…", "Sie können jetzt sprechen")
        case .es: ("Preparando el micrófono…", "Puede hablar ahora")
        case .ru: ("Подготовка микрофона…", "Теперь можно говорить")
        case .pt: ("Preparando o microfone…", "Pode falar agora")
        case .it: ("Preparazione del microfono…", "Puoi parlare ora")
        case .ar: ("جارٍ تجهيز الميكروفون…", "يمكنك التحدث الآن")
        case .hi: ("माइक्रोफ़ोन तैयार हो रहा है…", "अब बोलें")
        case .th: ("กำลังเตรียมไมโครโฟน…", "พูดได้เลย")
        case .vi: ("Đang chuẩn bị micrô…", "Bạn có thể nói ngay bây giờ")
        }
    }
}

private enum LanguageSide: String, Identifiable {
    case source, target
    var id: Self { self }
    var title: String { self == .source ? "原文语言" : "目标语言" }
}

private struct SpeechDirectionChoiceView: View {
    let sharedLanguage: String
    let choose: (LanguageSide, ConversationLanguage) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach([LanguageSide.source, .target]) { side in
                        let title = side == .source ? "更改收音语言" : "更改目标语言"
                        NavigationLink(title) {
                            List(ConversationLanguage.allCases.filter { $0.title != sharedLanguage }, id: \.self) { language in
                                Button(language.title) { choose(side, language) }.muralListRows()
                            }
                            .muralListSurface()
                            .navigationTitle(title)
                        }
                    }
                } header: { Text("麦克风和目标语言都是\(sharedLanguage)") } footer: {
                    Text("尚未录音。选好方向后，再点「说话」开始。")
                }
                .muralListRows()
            }
            .muralListSurface()
            .navigationTitle("调整语音方向")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}

private struct LanguageChoiceView: View {
    let side: LanguageSide
    let selection: String
    @Binding var microphoneLanguage: ConversationLanguage?
    let choose: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var languages: [String] {
        (side == .source ? ["自动识别"] : []) + ConversationLanguage.allCases.map(\.title)
    }

    var body: some View {
        NavigationStack {
            List {
                Group {
                if side == .source && selection == "自动识别" {
                    Section {
                        NavigationLink {
                            MicrophoneLanguageList(selection: $microphoneLanguage)
                        } label: {
                            LabeledContent("麦克风语言", value: MicrophoneLanguageList.title(for: microphoneLanguage))
                        }
                        .accessibilityIdentifier("microphone-language")
                    } footer: {
                        Text("麦克风一次听一种语言。更改后立即保存，不会开始录音；打字时仍自动识别。")
                    }
                }
                Section {
                    ForEach(languages, id: \.self) { name in
                        Button { choose(name) } label: {
                            HStack { Text(name); Spacer(); if name == selection { Image(systemName: "checkmark").accessibilityHidden(true) } }
                                .contentShape(Rectangle())
                        }.accessibilityLabel(name).accessibilityAddTraits(name == selection ? .isSelected : [])
                    }
                } footer: {
                    if side == .source && selection != "自动识别" { Text("麦克风按选定的原文语言收音。选「自动识别」后也可以单独设置麦克风语言。") }
                }
                }
                .muralListRows()
            }
            .muralListSurface()
            .navigationTitle(side.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents(dynamicTypeSize.isAccessibilitySize || (side == .source && selection == "自动识别") ? [.large] : [.medium, .large])
    }
}

private struct MicrophoneLanguageList: View {
    @Binding var selection: ConversationLanguage?
    @Environment(\.dismiss) private var dismiss
    private var choices: [ConversationLanguage?] { [nil] + ConversationLanguage.allCases.map { Optional($0) } }

    var body: some View {
        List(choices, id: \.self) { language in
            Button { selection = language; dismiss() } label: {
                HStack {
                    Text(verbatim: Self.title(for: language))
                    Spacer()
                    if language == selection { Image(systemName: "checkmark").accessibilityHidden(true) }
                }
                .contentShape(Rectangle())
            }
            .accessibilityAddTraits(language == selection ? .isSelected : [])
            .muralListRows()
        }
        .muralListSurface()
        .navigationTitle("麦克风语言")
    }

    static func title(for language: ConversationLanguage?) -> String {
        language?.title ?? "跟随 iPhone（\(ConversationLanguage.displayName(for: .current))）"
    }
}
