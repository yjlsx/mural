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
                            Button { model.updateSpeechPreferences { $0.autoSpeak.toggle() } } label: {
                                Image(systemName: model.speechPreferences.autoSpeak ? "speaker.wave.2.fill" : "speaker.slash")
                                    .foregroundStyle(model.speechPreferences.autoSpeak ? MuralColor.orange : MuralColor.secondary)
                                    .muralSymbolSwap(model.speechPreferences.autoSpeak)
                            }
                            .accessibilityLabel("自动朗读译文")
                            .accessibilityValue(model.speechPreferences.autoSpeak ? "已开启" : "已关闭")
                            .accessibilityIdentifier("quick-auto-speak")
                        }
                        ToolbarItem(placement: .topBarTrailing) {
                            Button { showingSettings = true } label: {
                                Image(systemName: "slider.horizontal.3")
                                    .foregroundStyle(MuralColor.ink)
                            }
                            .accessibilityLabel("设置")
                        }
                    }
                    .toolbarBackground(MuralColor.paper, for: .tabBar)
                    .toolbarBackground(.visible, for: .tabBar)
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
                    if let turn = model.speakingTurn {
                        CurrentPlaybackControl(turn: turn, slowly: model.isSlowReplay, stop: model.stopPlayback(of:))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                    }
                }
                .toolbarBackground(MuralColor.paper, for: .tabBar)
                .toolbarBackground(.visible, for: .tabBar)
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
    @AppStorage("mural.recentLanguagePairs") private var recentLanguagePairsStorage = ""
    @FocusState private var editingText: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @Environment(\.scenePhase) private var scenePhase

    private var conversationIsActive: Bool { isSelected && !showingSettings && scenePhase == .active }
    private var compactLanguageControls: Bool { dynamicTypeSize >= .xxLarge }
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
        VStack(spacing: 0) {
            if !compactLanguageControls {
                VStack(spacing: 6) {
                    languageBar
                    if !showingTextInput && model.speechPhase == .idle && verticalSizeClass != .compact {
                        quickLanguageStrip
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
                .padding(.bottom, 4)
            }

            conversation
                .padding(.horizontal, 16)

            bottomDock(needsSetup: needsSetup)
        }
        .onChange(of: showingTextInput) { _, visible in
            if visible {
                editingText = true
            } else {
                dismissKeyboardFocus()
            }
        }
        .onChange(of: model.turns.last?.id) { _, id in if id != nil { showingTextInput = false } }
        .onChange(of: model.configuration.approvedEndpoint) { _, _ in choosingPreview = false }
        .sensoryFeedback(.impact(weight: .light), trigger: model.speechPhase == .listening) { _, listening in listening }
        .sensoryFeedback(.selection, trigger: languageDirection)
        .alert(consentRequest?.title ?? "字幕模式", isPresented: $choosingPreview, presenting: consentRequest) { request in
            Button("边说边译") { confirmRecordingChoice(.live, request: request) }
            Button("仅翻译定稿") { confirmRecordingChoice(.finalOnly, request: request) }
            Button("取消", role: .cancel) {}
        } message: { request in
            Text("接收地址：\(request.endpoint.absoluteString)\n\n边说边译会分次发送临时原文，服务商可能逐次计费。仅翻译定稿只发送完整语句。语音识别音频可能由 Apple 处理。")
        }
        .alert(Text(verbatim: (model.typedReplyLanguage ?? .zh).clearDraftActions.question), isPresented: Binding(get: { pendingInputClear != nil }, set: { if !$0 { pendingInputClear = nil } }), presenting: pendingInputClear) { requested in
            let words = (model.typedReplyLanguage ?? .zh).clearDraftActions
            Button(words.keep, role: .cancel) {}
            Button(words.clear, role: .destructive) {
                model.clearKeyboardDraft(requested)
                if showingTextInput { editingText = true }
            }
        }
        .alert(item: $draftPendingDiscard) { draft in
            Alert(title: Text("丢弃这份暂存草稿？"),
                  message: Text(verbatim: "\(draft.displayTitle)\n\(draft.excerpt)\n\n仅移除这份草稿，当前输入、其他草稿和历史不变。此操作不能撤销。"),
                  primaryButton: .destructive(Text("丢弃本份")) {
                      model.discardParkedDraft(id: draft.id)
                      if model.parkedDrafts.isEmpty { showingParkedDrafts = false }
                  }, secondaryButton: .cancel(Text("取消")))
        }
        .toolbar {
            if compactLanguageControls {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Button("原文语言：\(selectedLanguage(.source))") { chooseLanguage(.source) }
                        Button("目标语言：\(selectedLanguage(.target))") { chooseLanguage(.target) }
                        Button("交换语言") { model.swapLanguages() }
                            .disabled(model.configuration.sourceLanguage == "自动识别")
                        Section("常用互译") {
                            Button("中 ↔ 英") { applyLanguagePair(source: "中文", target: "英语", bidirectional: true) }
                            Button("中 ↔ 日") { applyLanguagePair(source: "中文", target: "日语", bidirectional: true) }
                            Button("中 ↔ 韩") { applyLanguagePair(source: "中文", target: "韩语", bidirectional: true) }
                            Button("自动 → 中") { applyLanguagePair(source: "自动识别", target: "中文", bidirectional: false) }
                        }
                    } label: { Label("翻译方向", systemImage: "globe") }
                    .accessibilityLabel("翻译方向").accessibilityValue(languageDirection)
                    .accessibilityIdentifier("language-direction")
                }
            } else {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Section("语音与朗读") {
                            Button {
                                model.updateSpeechPreferences { $0.autoFinishOnPause.toggle() }
                            } label: {
                                Label("停顿自动结束本段", systemImage: model.speechPreferences.autoFinishOnPause ? "checkmark.circle.fill" : "circle")
                            }
                            Button {
                                model.updateSpeechPreferences { $0.autoSpeak.toggle() }
                            } label: {
                                Label("自动朗读完整译文", systemImage: model.speechPreferences.autoSpeak ? "checkmark.circle.fill" : "circle")
                            }
                            Menu("语速：\(model.speechPreferences.rate.title)") {
                                ForEach(SpeechRate.allCases, id: \.self) { rate in
                                    Button {
                                        model.updateSpeechPreferences { $0.rate = rate }
                                    } label: {
                                        if model.speechPreferences.rate == rate {
                                            Label(rate.title, systemImage: "checkmark")
                                        } else {
                                            Text(rate.title)
                                        }
                                    }
                                }
                            }
                        }
                        if !model.usesSystemTranslation, !model.needsProviderSetup, let endpoint = model.configuration.endpointURL {
                            Section("自选接口字幕") {
                                ForEach(ProviderSpeechMode.allCases, id: \.self) { mode in
                                    Button {
                                        _ = model.selectProviderSpeechMode(mode, for: endpoint)
                                    } label: {
                                        if model.providerSpeechMode == mode {
                                            Label(mode.rawValue, systemImage: "checkmark")
                                        } else {
                                            Text(mode.rawValue)
                                        }
                                    }
                                }
                                .disabled(model.speechPhase != .idle || model.isTranslating)
                            }
                        }
                        Divider()
                        Button { showingSettings = true } label: {
                            Label("打开全部设置…", systemImage: "slider.horizontal.3")
                        }
                    } label: {
                        Label("快捷语音选项", systemImage: "switch.2")
                            .labelStyle(.iconOnly)
                            .foregroundStyle(model.speechPreferences.autoFinishOnPause ? MuralColor.orange : MuralColor.ink)
                    }
                    .accessibilityLabel("快捷语音选项")
                    .accessibilityIdentifier("quick-voice-options")
                }
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button(model.typedReplyLanguage?.keyboardReplyActions.submit ?? "翻译并收起", action: submitTextTurn)
                .disabled(model.isTranslating || !canTranslate)
                .accessibilityIdentifier("keyboard-translate-button")
                Button(model.typedReplyLanguage?.keyboardReplyActions.hide ?? "收起键盘") { dismissKeyboardFocus() }
            }
        }
        .background(MuralColor.cream)
        .foregroundStyle(MuralColor.ink)
        .sheet(item: $languageSide) { side in
            LanguageChoiceView(
                initialSide: side,
                sourceLanguage: model.configuration.sourceLanguage,
                targetLanguage: model.configuration.targetLanguage,
                microphoneLanguage: Binding(
                    get: { model.speechPreferences.automaticMicrophoneLanguage },
                    set: { language in model.updateSpeechPreferences { $0.automaticMicrophoneLanguage = language } }
                )
            ) { chosenSide, name in
                selectLanguage(name, for: chosenSide)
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

    private func dismissKeyboardFocus() {
        editingText = false
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }

    private func chooseLanguage(_ side: LanguageSide) {
        dismissKeyboardFocus()
        model.suspend()
        languageSide = side
    }

    private struct QuickLanguagePair: Equatable {
        let label: String
        let source: String
        let target: String
        let bidirectional: Bool

        var key: String {
            if !bidirectional { return "\(source)->\(target)" }
            return source < target ? "\(source)<->\(target)" : "\(target)<->\(source)"
        }
    }

    private static let defaultQuickLanguagePairs: [QuickLanguagePair] = [
        QuickLanguagePair(label: "中 ↔ 英", source: "中文", target: "英语", bidirectional: true),
        QuickLanguagePair(label: "中 ↔ 日", source: "中文", target: "日语", bidirectional: true),
        QuickLanguagePair(label: "中 ↔ 韩", source: "中文", target: "韩语", bidirectional: true),
        QuickLanguagePair(label: "英 ↔ 日", source: "英语", target: "日语", bidirectional: true),
        QuickLanguagePair(label: "自动 → 中", source: "自动识别", target: "中文", bidirectional: false),
        QuickLanguagePair(label: "自动 → 英", source: "自动识别", target: "英语", bidirectional: false)
    ]

    private static func shortName(for language: String) -> String {
        switch language {
        case "自动识别": "自动"
        case "中文": "中"
        case "英语": "英"
        case "日语": "日"
        case "韩语": "韩"
        case "法语": "法"
        case "德语": "德"
        case "西班牙语": "西"
        case "俄语": "俄"
        case "葡萄牙语": "葡"
        case "意大利语": "意"
        case "阿拉伯语": "阿"
        case "印地语": "印"
        case "泰语": "泰"
        case "越南语": "越"
        default: language
        }
    }

    private var displayedQuickLanguagePairs: [QuickLanguagePair] {
        let validTitles = Set(ConversationLanguage.allCases.map(\.title))
        let stored: [QuickLanguagePair] = recentLanguagePairsStorage
            .split(separator: ",")
            .compactMap { entry -> QuickLanguagePair? in
                let parts = entry.split(separator: "|").map(String.init)
                guard parts.count == 2 else { return nil }
                let source = parts[0], target = parts[1]
                guard validTitles.contains(target), source != target,
                      source == "自动识别" || validTitles.contains(source) else { return nil }
                let bidirectional = source != "自动识别"
                let arrow = bidirectional ? "↔" : "→"
                return QuickLanguagePair(label: "\(Self.shortName(for: source)) \(arrow) \(Self.shortName(for: target))",
                                         source: source, target: target, bidirectional: bidirectional)
            }
        var seen = Set<String>()
        var merged: [QuickLanguagePair] = []
        for pair in stored + Self.defaultQuickLanguagePairs where seen.insert(pair.key).inserted {
            merged.append(pair)
        }
        return merged
    }

    private func rememberLanguagePair(source: String, target: String) {
        guard source != target else { return }
        let bidirectional = source != "自动识别"
        let incoming = QuickLanguagePair(label: "", source: source, target: target, bidirectional: bidirectional)
        if Self.defaultQuickLanguagePairs.contains(where: { $0.key == incoming.key }) { return }
        let existing = recentLanguagePairsStorage
            .split(separator: ",")
            .map(String.init)
            .filter { entry in
                let parts = entry.split(separator: "|").map(String.init)
                guard parts.count == 2 else { return false }
                let candidate = QuickLanguagePair(label: "", source: parts[0], target: parts[1], bidirectional: parts[0] != "自动识别")
                return candidate.key != incoming.key
            }
        let updated = (["\(source)|\(target)"] + existing).prefix(2)
        recentLanguagePairsStorage = updated.joined(separator: ",")
    }

    private func selectLanguage(_ name: String, for side: LanguageSide) {
        dismissKeyboardFocus()
        model.suspend()
        model.updateConfiguration { configuration in
            switch side {
            case .source: configuration.selectSourceLanguage(name)
            case .target: configuration.selectTargetLanguage(name)
            }
        }
        rememberLanguagePair(source: model.configuration.sourceLanguage, target: model.configuration.targetLanguage)
    }

    private func isPairActive(source: String, target: String, bidirectional: Bool) -> Bool {
        let currentSource = model.configuration.sourceLanguage
        let currentTarget = model.configuration.targetLanguage
        if currentSource == source && currentTarget == target { return true }
        return bidirectional && currentSource == target && currentTarget == source
    }

    private func applyLanguagePair(source: String, target: String, bidirectional: Bool) {
        dismissKeyboardFocus()
        model.suspend()
        if bidirectional && model.configuration.sourceLanguage == source && model.configuration.targetLanguage == target {
            model.swapLanguages()
            return
        }
        if source == "自动识别",
           let currentMic = model.speechPreferences.recognitionLocale(for: "自动识别"),
           ConversationLanguage.microphoneMatchesTarget(currentMic, target: target) {
            let fallbackMic: ConversationLanguage = target == "中文" ? .en : .zh
            model.updateSpeechPreferences { $0.automaticMicrophoneLanguage = fallbackMic }
        }
        model.updateConfiguration { configuration in
            if source == "自动识别" {
                configuration.selectTargetLanguage(target)
                configuration.selectSourceLanguage("自动识别")
            } else {
                configuration.selectSourceLanguage(source)
                configuration.selectTargetLanguage(target)
            }
        }
        rememberLanguagePair(source: model.configuration.sourceLanguage, target: model.configuration.targetLanguage)
    }

    private var languageBar: some View {
        let swapDisabled = model.configuration.sourceLanguage == "自动识别"
        return HStack(spacing: 4) {
            languageButton(.source)
            Button { model.swapLanguages() } label: {
                Image(systemName: "arrow.left.arrow.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(swapDisabled ? MuralColor.secondary.opacity(0.45) : MuralColor.orange)
                    .muralIconTarget()
                    .background(MuralColor.butter, in: Circle())
            }
            .accessibilityLabel("交换语言")
            .accessibilityIdentifier("swap-languages")
            .buttonStyle(.plain)
            .disabled(swapDisabled)
            languageButton(.target)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(MuralColor.paper, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(MuralColor.hairline, lineWidth: 1))
        .shadow(color: MuralColor.cardShadow, radius: 10, x: 0, y: 3)
    }

    private var quickLanguageStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                if model.configuration.sourceLanguage == "自动识别" {
                    Menu {
                        Section("麦克风收音语言") {
                            Button {
                                model.updateSpeechPreferences { $0.automaticMicrophoneLanguage = nil }
                            } label: {
                                if model.speechPreferences.automaticMicrophoneLanguage == nil {
                                    Label(MicrophoneLanguageList.title(for: nil), systemImage: "checkmark")
                                } else {
                                    Text(MicrophoneLanguageList.title(for: nil))
                                }
                            }
                            ForEach(ConversationLanguage.allCases, id: \.self) { language in
                                Button {
                                    model.updateSpeechPreferences { $0.automaticMicrophoneLanguage = language }
                                } label: {
                                    if model.speechPreferences.automaticMicrophoneLanguage == language {
                                        Label(language.title, systemImage: "checkmark")
                                    } else {
                                        Text(language.title)
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "mic.badge.plus")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(MuralColor.orange)
                                .accessibilityHidden(true)
                            Text("收音：\(MicrophoneLanguageList.title(for: model.speechPreferences.automaticMicrophoneLanguage))")
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(MuralColor.secondary)
                                .accessibilityHidden(true)
                        }
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(MuralColor.ink)
                        .padding(.horizontal, 11)
                        .frame(minHeight: 30)
                        .background(MuralColor.butter, in: Capsule())
                        .overlay(Capsule().strokeBorder(MuralColor.orange.opacity(0.35), lineWidth: 1))
                    }
                    .accessibilityLabel("快捷设置收音语言")
                    .accessibilityValue(MicrophoneLanguageList.title(for: model.speechPreferences.automaticMicrophoneLanguage))
                    .accessibilityIdentifier("quick-microphone-language")
                }
                ForEach(displayedQuickLanguagePairs, id: \.key) { pair in
                    let active = isPairActive(source: pair.source, target: pair.target, bidirectional: pair.bidirectional)
                    Button {
                        applyLanguagePair(source: pair.source, target: pair.target, bidirectional: pair.bidirectional)
                    } label: {
                        Text(pair.label)
                            .font(.caption.weight(active ? .semibold : .medium))
                            .foregroundStyle(active ? MuralColor.actionText : MuralColor.secondary)
                            .padding(.horizontal, 11)
                            .frame(minHeight: 30)
                            .background(active ? MuralColor.orange : MuralColor.paper, in: Capsule())
                            .overlay(Capsule().strokeBorder(active ? Color.clear : MuralColor.hairline, lineWidth: 1))
                            .shadow(color: active ? MuralColor.orange.opacity(0.20) : Color.clear, radius: 4, x: 0, y: 2)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(pair.label)
                    .accessibilityAddTraits(active ? .isSelected : [])
                    .accessibilityIdentifier("quick-pair-\(pair.source)-\(pair.target)")
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func languageButton(_ side: LanguageSide) -> some View {
        let current = selectedLanguage(side)
        let quickChoices = (side == .source ? ["自动识别"] : []) + ["中文", "英语", "日语", "韩语", "法语", "德语", "西班牙语"]
        return Button { chooseLanguage(side) } label: {
            HStack(spacing: 4) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(side.title)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(MuralColor.secondary)
                    Text(current)
                        .font(.headline.weight(.semibold))
                        .foregroundStyle(MuralColor.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 2)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(MuralColor.secondary)
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 46)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Section("快捷切换\(side.title)") {
                ForEach(quickChoices, id: \.self) { name in
                    Button { selectLanguage(name, for: side) } label: {
                        if name == current {
                            Label(name, systemImage: "checkmark")
                        } else {
                            Text(name)
                        }
                    }
                }
            }
            Divider()
            Button { chooseLanguage(side) } label: { Label("查看全部语言…", systemImage: "globe") }
        }
        .accessibilityLabel(side.title).accessibilityValue(current)
        .accessibilityIdentifier(side == .source ? "source-language" : "target-language")
    }

    private func bottomDock(needsSetup: Bool) -> some View {
        VStack(spacing: 6) {
            if model.speechPhase == .idle && showingTextInput && !model.isTranslating { sourcePanel }
            HStack(spacing: 8) {
                if model.speechPhase == .idle && !model.isTranslating {
                    Button {
                        if showingTextInput {
                            dismissKeyboardFocus()
                            showingTextInput = false
                        } else {
                            model.prepareKeyboardInput()
                            showingTextInput = true
                        }
                    } label: {
                        Image(systemName: showingTextInput ? "keyboard.chevron.compact.down" : "keyboard")
                            .font(.body.weight(.medium))
                            .foregroundStyle(showingTextInput ? MuralColor.orange : MuralColor.ink)
                            .muralSymbolSwap(showingTextInput)
                            .muralIconTarget()
                            .frame(width: 48, height: 48)
                            .background(MuralColor.butter, in: Circle())
                            .overlay(Circle().strokeBorder(MuralColor.orange.opacity(showingTextInput ? 0.35 : 0.14), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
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
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(MuralColor.secondary)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(MuralColor.cream, in: Capsule())
                        .overlay(Capsule().strokeBorder(MuralColor.hairline, lineWidth: 1))
                        .accessibilityElement(children: .combine)
                        .accessibilityIdentifier("speech-finishing")
                } else {
                    listeningButton
                    if dynamicTypeSize < .xLarge && !showingTextInput && !needsSetup && !model.isTranslating &&
                        model.speechPhase == .idle && !model.microphoneMatchesTarget && model.microphoneLocale != nil,
                       let reverse = ReplyDirection(sourceTitle: model.configuration.targetLanguage, targetTitle: model.configuration.sourceLanguage) {
                        Button {
                            requestRecording(reply: reverse, preservesDirection: true)
                        } label: {
                            Label("对方说 · \(reverse.source.title)", systemImage: "person.wave.2")
                                .lineLimit(1)
                                .minimumScaleFactor(0.78)
                        }
                        .buttonStyle(MuralActionButtonStyle(emphasis: .quiet))
                        .accessibilityLabel("对方说 · \(reverse.source.title)")
                        .accessibilityHint("开始听\(reverse.source.title)，译成\(reverse.target.title)")
                        .accessibilityIdentifier("reverse-listen-button")
                    }
                }
            }
            if !model.usesSystemTranslation, !needsSetup, let destination = model.configuration.endpointURL, let host = destination.host {
                let mode = model.providerSpeechMode?.rawValue ?? "字幕模式"
                Button { showRecordingChoice(for: destination, action: .setMode) } label: {
                    HStack(spacing: 5) {
                        Image(systemName: model.providerSpeechMode == .live ? "waveform" : "text.bubble")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(MuralColor.orange)
                            .accessibilityHidden(true)
                        Text("\(mode) · 发往 \(host)")
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                            .truncationMode(.middle)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(MuralColor.secondary)
                            .accessibilityHidden(true)
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(MuralColor.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(MuralColor.cream, in: Capsule())
                    .overlay(Capsule().strokeBorder(MuralColor.hairline, lineWidth: 1))
                    .frame(minHeight: 34)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("查看接收地址和字幕模式").accessibilityValue("\(mode)，\(host)")
                .accessibilityHint("仅更改之后的录音，不会打开麦克风")
                .disabled(model.speechPhase != .idle || model.isTranslating)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, dynamicTypeSize.isAccessibilitySize ? 6 : 8)
        .padding(.bottom, dynamicTypeSize.isAccessibilitySize ? 4 : 6)
        .background(MuralColor.paper)
        .overlay(alignment: .top) { Rectangle().fill(MuralColor.hairline).frame(height: 1) }
        .shadow(color: MuralColor.dockShadow, radius: 12, x: 0, y: -3)
    }

    private var sourcePanel: some View {
        let clipboard = (model.typedReplyLanguage ?? .zh).draftClipboardActions
        let control = model.textTurnControl
        return VStack(alignment: .leading, spacing: 4) {
            TextField(model.typedReplyLanguage?.keyboardReplyActions.type ?? "输入或修改原文", text: $model.sourceText, axis: .vertical)
                .focused($editingText)
                .font(.body)
                .lineLimit(1...(dynamicTypeSize.isAccessibilitySize ? 2 : 4))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
                .accessibilityIdentifier("source-text")
            HStack(spacing: 6) {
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
                    Button { model.copy(model.sourceText) } label: {
                        Image(systemName: "doc.on.doc")
                            .foregroundStyle(MuralColor.secondary)
                            .muralIconTarget()
                    }
                    .accessibilityLabel(Text(verbatim: clipboard.copy))
                    .accessibilityHint(Text(verbatim: clipboard.hint))
                    .accessibilityIdentifier("copy-current-input")
                    clearInputButton
                }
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
                        .font(.caption.weight(.medium))
                        .foregroundStyle(MuralColor.alert)
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .background(MuralColor.cream, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(editingText ? MuralColor.orange.opacity(0.45) : MuralColor.hairline, lineWidth: editingText ? 1.5 : 1)
        )
    }

    private var clearInputButton: some View {
        let words = (model.typedReplyLanguage ?? .zh).clearDraftActions
        let control = model.textTurnControl
        return Button { pendingInputClear = control } label: {
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(MuralColor.secondary)
                .muralIconTarget()
        }
        .accessibilityLabel(Text(verbatim: words.clear))
        .accessibilityIdentifier("clear-current-input")
        .onDisappear { pendingInputClear = nil }
    }

    private var deliveryBadgeSymbol: String {
        if model.usesSystemTranslation { return "lock.shield" }
        if model.keychainUnavailable { return "lock.slash" }
        return model.needsProviderSetup ? "slider.horizontal.3" : "network"
    }

    private var conversation: some View {
        VStack(spacing: 0) {
            if hasTimelineActivity && (!showingTextInput || model.isTranslating || model.speechPhase != .idle) { conversationHeader }
            let browsingDrafts = showingParkedDrafts && !model.parkedDrafts.isEmpty && model.speechPhase == .idle && !model.isTranslating
            CaptionTimeline(followsNewest: $followsNewest, hasActivity: hasTimelineActivity && !browsingDrafts) { width in
                let laneInset: CGFloat = width >= 320 && dynamicTypeSize < .xxLarge ? 20 : 0
                if compactLanguageControls {
                    Text(languageDirection)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(MuralColor.butter, in: Capsule())
                }
                let canOpenProviderSettings = model.speechPhase == .idle && !model.isTranslating
                Button { showingSettings = true } label: {
                    HStack(spacing: 6) {
                        Image(systemName: deliveryBadgeSymbol)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(model.usesSystemTranslation || !model.needsProviderSetup ? MuralColor.orange : MuralColor.secondary)
                            .accessibilityHidden(true)
                        Text(model.deliveryDescription)
                            .font(.caption)
                            .foregroundStyle(MuralColor.secondary)
                            .multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                        if canOpenProviderSettings {
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(MuralColor.secondary)
                                .accessibilityHidden(true)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(MuralColor.ink.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!canOpenProviderSettings)
                .accessibilityHint("打开设置核对或切换翻译方式")

                if !showingTextInput && model.turns.isEmpty && model.parkedDrafts.isEmpty && !model.hasUnfinishedSource && model.turnRecovery == nil && model.speechInputFallback == nil && model.speechPhase == .idle && !model.isTranslating {
                    let hint = firstTurnHint
                    VStack(spacing: 14) {
                        ZStack {
                            Circle()
                                .fill(MuralColor.butter)
                                .frame(width: 64, height: 64)
                            Circle()
                                .strokeBorder(MuralColor.orange.opacity(0.22), lineWidth: 1.5)
                                .frame(width: 64, height: 64)
                            Image(systemName: hint.symbol)
                                .font(.title2.weight(.semibold))
                                .foregroundStyle(MuralColor.orange)
                        }
                        .accessibilityHidden(true)
                        VStack(spacing: 6) {
                            Text(hint.title)
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(MuralColor.ink)
                                .multilineTextAlignment(.center)
                                .accessibilityAddTraits(.isHeader)
                            Text(hint.text)
                                .font(.subheadline)
                                .foregroundStyle(MuralColor.secondary)
                                .multilineTextAlignment(.center)
                                .lineSpacing(3)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .padding(.horizontal, 8)
                    .muralCard(MuralColor.paper, cornerRadius: 22)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("first-turn-guidance")
                    if !quickFavorites.isEmpty {
                        favoritePhraseShelf
                    }
                }
                if !model.turns.isEmpty {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(model.turns) { turn in turnCard(turn, laneInset: laneInset) }
                    }
                }
                if !model.parkedDrafts.isEmpty && model.speechPhase == .idle && !model.isTranslating { parkedDraftList }
                if model.speechPhase != .idle || model.isTranslating { draftCard(laneInset: laneInset) }
                else if model.hasUnfinishedSource && !showingTextInput { unfinishedCard(model.turnRecovery) }
                if let fallback = model.speechInputFallback { speechFallbackCard(fallback) }
                if let error = model.errorMessage {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(MuralColor.alert)
                            .accessibilityHidden(true)
                        Text(error)
                            .foregroundStyle(MuralColor.ink)
                    }
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .muralCard(MuralColor.paper, border: MuralColor.alert.opacity(0.35), cornerRadius: 14, elevated: false)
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
                    HStack(alignment: .center, spacing: 6) {
                        Image(systemName: "info.circle")
                            .foregroundStyle(MuralColor.orange)
                            .accessibilityHidden(true)
                        Text(notice)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button { model.dismissNotice() } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(MuralColor.secondary)
                                .muralIconTarget()
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("关闭提示")
                    }
                    .font(.footnote)
                    .foregroundStyle(MuralColor.secondary)
                    .padding(.leading, 12)
                    .padding(.trailing, 2)
                    .padding(.vertical, 4)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(MuralColor.butter.opacity(0.75), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            if let turn = model.speakingTurn {
                CurrentPlaybackControl(turn: turn, slowly: model.isSlowReplay, stop: model.stopPlayback(of:))
                    .padding(.bottom, 6)
            }
        }
    }

    private var quickFavorites: [TranslationRecord] {
        Array(model.store.records.filter(\.isFavorite).prefix(6))
    }

    private var favoritePhraseShelf: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "star.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MuralColor.orange)
                    .accessibilityHidden(true)
                Text("常用收藏短语")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MuralColor.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 4)
                Text("点卡片大字出示")
                    .font(.caption)
                    .foregroundStyle(MuralColor.secondary)
            }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(quickFavorites) { record in
                        let playing = model.speakingTurnID == record.id
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 6) {
                                Text("\(record.effectiveSourceLanguage) → \(record.targetLanguage)")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(MuralColor.secondary)
                                    .lineLimit(1)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 3)
                                    .background(MuralColor.butter, in: Capsule())
                                Spacer(minLength: 4)
                                Button { model.toggleSpeech(record) } label: {
                                    Image(systemName: playing ? "stop.fill" : "speaker.wave.2.fill")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(playing ? MuralColor.actionText : MuralColor.orange)
                                        .muralSymbolSwap(playing)
                                        .muralIconTarget()
                                        .background(playing ? MuralColor.orange : MuralColor.orange.opacity(0.12), in: Circle())
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(playing ? "停止朗读常用短语" : "朗读常用短语")
                                .accessibilityValue(Text(verbatim: "\(record.targetLanguage)，\(record.playbackExcerpt)"))
                                .accessibilityIdentifier("quick-favorite-speak-\(record.id)")
                            }
                            Button {
                                editingText = false
                                model.stopSpeaking()
                                presentedTurn = record
                            } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(verbatim: record.translatedText)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(MuralColor.ink)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)
                                    Text(verbatim: record.sourceText)
                                        .font(.caption)
                                        .foregroundStyle(MuralColor.secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityHint("全屏展示这条收藏译文，并可直接让对方回复")
                        }
                        .frame(width: 224, alignment: .leading)
                        .muralCard(MuralColor.paper, cornerRadius: 18, verticalPadding: 11)
                    }
                }
                .padding(.vertical, 2)
            }
            if let issue = model.playbackIssue, quickFavorites.contains(where: { $0.id == issue.turnID }) {
                TurnPlaybackNotice(issue: issue)
            }
        }
        .accessibilityIdentifier("favorite-phrase-shelf")
    }

    private var conversationHeader: some View {
        HStack(spacing: 8) {
            Text(model.turns.isEmpty ? "本次会话" : "本次会话 · \(model.turns.count) 段")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(MuralColor.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
            if hasTimelineActivity {
                Button { followsNewest.toggle() } label: {
                    let label = Label(followsNewest ? "跟随中" : "回到最新", systemImage: followsNewest ? "pause.circle" : "arrow.down.circle")
                    Group {
                        if dynamicTypeSize >= .xxLarge { label.labelStyle(.iconOnly) } else { label }
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(followsNewest ? MuralColor.secondary : MuralColor.orange)
                    .padding(.horizontal, dynamicTypeSize >= .xxLarge ? 0 : 10)
                    .muralIconTarget()
                    .background(followsNewest ? Color.clear : MuralColor.butter, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(followsNewest ? "暂停跟随最新字幕" : "回到最新并继续跟随字幕")
                .accessibilityIdentifier("follow-captions")
            }
            if !model.turns.isEmpty && model.speechPhase == .idle && !model.isTranslating {
                Button { model.copyConversation() } label: {
                    Image(systemName: "doc.on.doc")
                        .font(.subheadline)
                        .foregroundStyle(MuralColor.secondary)
                        .muralIconTarget()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("复制本次会话")
                .accessibilityHint("仅复制到本机剪贴板，10 分钟内可粘贴")
                .accessibilityIdentifier("copy-conversation")
            }
            if !model.turns.isEmpty || !model.parkedDrafts.isEmpty || model.hasUnfinishedSource {
                Button { confirmingClear = true } label: {
                    Image(systemName: "trash")
                        .font(.subheadline)
                        .foregroundStyle(MuralColor.secondary)
                        .muralIconTarget()
                }
                .buttonStyle(.plain)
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
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "mic.slash.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MuralColor.orange)
                    .frame(width: 30, height: 30)
                    .background(MuralColor.butter, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .accessibilityHidden(true)
                Text(verbatim: fallback.message)
                    .font(.subheadline)
                    .foregroundStyle(MuralColor.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { speechFallbackActions(fallback) }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 8) { speechFallbackActions(fallback) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .muralCard(MuralColor.paper, border: MuralColor.orange.opacity(0.22), cornerRadius: 18)
    }

    @ViewBuilder private func speechFallbackActions(_ fallback: SpeechInputFallback) -> some View {
        if let direction = fallback.reply {
            if fallback.canRetryVoice {
                Button("再用\(direction.source.title)说一次") { requestRecording(reply: direction) }
                    .muralProminentButton()
                    .accessibilityHint("重试这一段回复，译成\(direction.target.title)")
            }
            Button("用\(direction.source.title)打字回复") { openTypedReply(direction) }
                .buttonStyle(.bordered)
                .accessibilityHint("译成\(direction.target.title)，不会立即发送")
        } else {
            Button("改用键盘输入") {
                model.prepareKeyboardInput()
                showingTextInput = true
                editingText = true
            }
            .muralProminentButton()
        }
        if case .permission(.blocked(let issue)) = fallback.reason, issue.offersSettings, let settings = URL(string: UIApplication.openSettingsURLString) {
            Link("打开系统设置", destination: settings)
                .buttonStyle(.bordered)
        }
    }

    private var parkedDraftList: some View {
        DisclosureGroup(isExpanded: $showingParkedDrafts) {
            VStack(spacing: 8) {
                ForEach(model.parkedDrafts.reversed()) { draft in
                    HStack(spacing: 8) {
                        Button {
                            guard model.restoreDraft(id: draft.id) else { return }
                            showingParkedDrafts = false
                            showingTextInput = true
                            editingText = true
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(draft.displayTitle)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(MuralColor.orange)
                                Text(verbatim: draft.text)
                                    .font(.subheadline)
                                    .foregroundStyle(MuralColor.ink)
                                    .lineLimit(2)
                                    .multilineTextAlignment(.leading)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("恢复到输入框，不会立即翻译")
                        Button { draftPendingDiscard = draft } label: {
                            Image(systemName: "trash")
                                .font(.subheadline)
                                .foregroundStyle(MuralColor.secondary)
                                .muralIconTarget()
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("丢弃这份暂存草稿")
                        .accessibilityValue(Text(verbatim: "\(draft.displayTitle)，\(draft.excerpt)"))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(MuralColor.cream, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
            }
            .padding(.top, 8)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "tray.full.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(MuralColor.orange)
                    .frame(width: 26, height: 26)
                    .background(MuralColor.butter, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .accessibilityHidden(true)
                Text("暂存草稿（\(model.parkedDrafts.count)）")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(MuralColor.ink)
            }
        }
        .tint(MuralColor.orange)
        .muralCard(MuralColor.paper, cornerRadius: 18)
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
        let isUrgent = recovery == .shortenSource || recovery == .checkProvider
        let symbol = isUrgent ? "exclamationmark.circle.fill" : "pencil.line"
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(isUrgent ? MuralColor.alert : MuralColor.orange)
                    .frame(width: 28, height: 28)
                    .background(isUrgent ? MuralColor.alert.opacity(0.12) : MuralColor.butter, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
                Text(title)
                    .font(.headline)
                    .foregroundStyle(MuralColor.ink)
                    .accessibilityAddTraits(.isHeader)
            }
            Text(verbatim: model.sourceText)
                .font(.body)
                .foregroundStyle(MuralColor.secondary)
                .lineLimit(3)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { recoveryActions(recovery) }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 8) { recoveryActions(recovery) }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .muralCard(MuralColor.paper, border: isUrgent ? MuralColor.alert.opacity(0.32) : MuralColor.hairline, cornerRadius: 18)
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
        let pauseCue = model.speechPreferences.autoFinishOnPause ? " · 停顿自动结束" : ""
        if model.livePreviewsEnabled { return "\(source) · 临时译文可能修订\(pauseCue)" }
        if model.previewInterruption?.providerFailure != nil { return "\(source) · 已暂停发送\(pauseCue)" }
        return "\(source) · 说完后翻译\(pauseCue)"
    }

    private func directionHeading(source: String, target: String, badgeFill: Color = MuralColor.butter) -> some View {
        Text("\(source) → \(Text(verbatim: target).fontWeight(.semibold))")
            .font(.caption.weight(.medium))
            .foregroundStyle(MuralColor.secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(badgeFill, in: Capsule())
            .accessibilityLabel(source == "自动识别" ? "自动识别原文，译成\(target)" : "\(source)译成\(target)")
            .accessibilityAddTraits(.isHeader)
    }

    private func lanePadding(for pair: TurnLanguagePair?, inset: CGFloat) -> EdgeInsets {
        let lane = pair?.lane(relativeTo: model.firstTurnPair) ?? .neutral
        return EdgeInsets(top: 0, leading: lane == .reverse ? inset : 0, bottom: 0, trailing: lane == .forward ? inset : 0)
    }

    private func draftCard(laneInset: CGFloat) -> some View {
        let draftLanguages = model.activeDraftLanguages
        let source = draftLanguages.source
        let target = draftLanguages.target
        let prompts = (model.captureLocale?.language.languageCode.flatMap { ConversationLanguage(rawValue: $0.identifier) } ?? .zh).microphonePrompts
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                directionHeading(source: model.captureLocale.map(ConversationLanguage.displayName(for:)) ?? source, target: target)
                Spacer(minLength: 4)
                if model.speechPhase == .listening {
                    LiveAudioMeter(level: model.audioLevel)
                    RecordingPulseDot()
                }
            }
            switch model.speechPhase {
            case .requestingPermission:
                ProgressView("请在系统弹窗中允许语音识别和麦克风…")
                    .tint(MuralColor.orange)
            case .starting, .awaitingAudio:
                ProgressView(prompts.wait)
                    .tint(MuralColor.orange)
            case .listening:
                if !model.receivedPartial {
                    Text(verbatim: prompts.ready)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(MuralColor.ink)
                        .accessibilityIdentifier("microphone-ready")
                }
                ListeningStatusLabel(text: listeningStatus)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(MuralColor.orange)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(MuralColor.butter, in: Capsule())
                    .accessibilityIdentifier("speech-listening-status")
            case .finishing: EmptyView()
            case .idle:
                ProgressView("正在翻译完整原文…")
                    .tint(MuralColor.orange)
            }
            if let issue = model.previewInterruption {
                Text(issue.message).font(.footnote).foregroundStyle(MuralColor.secondary)
            }
            let translation = model.speechPhase == .idle ? model.translatedText : model.previewText
            if !translation.isEmpty {
                TimelineTranslation {
                    Text(verbatim: translation)
                        .font(.title2.weight(.semibold))
                        .foregroundStyle(MuralColor.ink)
                        .lineSpacing(3)
                        .accessibilityIdentifier("draft-translation")
                }
                if let excerpt = model.pendingCaptionExcerpt {
                    Text("待译原文：\(excerpt)")
                        .font(.caption)
                        .foregroundStyle(MuralColor.secondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                        .accessibilityIdentifier("pending-source-excerpt")
                }
            }
            if model.speechPhase == .idle {
                if !translation.isEmpty {
                    Rectangle().fill(MuralColor.hairline).frame(height: 1)
                }
                Text(model.sourceText)
                    .font(.subheadline)
                    .foregroundStyle(MuralColor.secondary)
            } else if model.receivedPartial {
                if !translation.isEmpty {
                    Rectangle().fill(MuralColor.hairline).frame(height: 1)
                }
                Text("\(Text(verbatim: model.caption.repeated).fontWeight(.medium).foregroundStyle(MuralColor.ink))\(Text(verbatim: model.caption.tentative).foregroundStyle(MuralColor.secondary))")
                    .font(.subheadline)
                    .accessibilityLabel(Text(verbatim: model.sourceText))
            }
            if model.speechPhase == .finishing {
                let control = model.recordingControl
                Button { model.performRecordingControl(control) } label: {
                    Label(replyControls.cancelWait, systemImage: "xmark.circle")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(MuralColor.secondary)
                        .frame(minHeight: 44)
                }
                .accessibilityIdentifier("cancel-final-wait")
            }
        }
        .font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
        .muralCard(MuralColor.paper, border: MuralColor.orange.opacity(0.55), borderWidth: 1.5, cornerRadius: 22)
        .shadow(color: MuralColor.orange.opacity(0.10), radius: 14, x: 0, y: 4)
        .padding(lanePadding(for: TurnLanguagePair(source: source, target: target), inset: laneInset))
    }

    private func turnCard(_ turn: TranslationRecord, laneInset: CGFloat) -> some View {
        let playing = model.speakingTurnID == turn.id
        let pair = TurnLanguagePair(turn: turn)
        let isReverse = pair?.lane(relativeTo: model.firstTurnPair) == .reverse
        let cardFill = isReverse ? MuralColor.butter : MuralColor.paper
        let cardBorder = isReverse ? MuralColor.orange.opacity(0.22) : MuralColor.hairline
        let pillFill = isReverse ? MuralColor.paper : MuralColor.butter
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                directionHeading(source: turn.effectiveSourceLanguage, target: turn.targetLanguage, badgeFill: pillFill)
                Spacer(minLength: 4)
                TurnHistoryFavorite(store: model.store, id: turn.id)
            }
            Text(turn.translatedText)
                .font(.title3.weight(.semibold))
                .foregroundStyle(MuralColor.ink)
                .lineSpacing(3)
                .textSelection(.enabled)
                .accessibilityIdentifier("translated-text")
            Rectangle()
                .fill(MuralColor.hairline)
                .frame(height: 1)
            TurnOriginalText(text: turn.sourceText) { followsNewest = false }
            TurnHistoryRecovery(store: model.store, turn: turn)
            if let issue = model.playbackIssue, issue.turnID == turn.id { TurnPlaybackNotice(issue: issue) }
            turnActionLayout {
                replyControl(turn, pillFill: pillFill)
                HStack(spacing: 4) {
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
                    } label: {
                        Image(systemName: "ellipsis.circle")
                            .font(.body)
                            .foregroundStyle(MuralColor.secondary)
                            .muralIconTarget()
                    }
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
        .muralCard(cardFill, border: cardBorder, cornerRadius: 20, verticalPadding: 11)
        .contextMenu {
            Button { model.copy(turn.translatedText) } label: { Label("复制本段译文", systemImage: "doc.on.doc") }
            Button { model.copy(turn.sourceText) } label: { Label("复制原文", systemImage: "doc.on.doc.fill") }
            Button { model.toggleSpeech(turn) } label: {
                Label(playing ? "停止朗读" : "朗读本段译文", systemImage: playing ? "stop.fill" : "speaker.wave.2")
            }
            .disabled(model.speechPhase != .idle)
            SlowReplayAction { model.replaySlowly(turn) }
                .disabled(model.speechPhase != .idle)
            Button {
                editingText = false
                model.stopSpeaking()
                presentedTurn = turn
            } label: { Label("给对方看本段译文", systemImage: "arrow.up.left.and.arrow.down.right") }
            .disabled(model.speechPhase != .idle || model.isTranslating)
            Button {
                guard model.useOriginal(from: turn) else { return }
                showingTextInput = true
                editingText = true
            } label: { Label("编辑本段原文", systemImage: "pencil") }
            .disabled(model.speechPhase != .idle || model.isTranslating)
            ShareLink(item: turn.translatedText) { Label("分享本段译文", systemImage: "square.and.arrow.up") }
        }
        .padding(lanePadding(for: pair, inset: laneInset))
    }

    private var replyUnavailable: Bool { model.speechPhase != .idle || model.isTranslating || model.needsProviderSetup }

    private func openTypedReply(_ direction: ReplyDirection) {
        guard model.prepareTypedReply(direction) else { return }
        showingParkedDrafts = false
        showingTextInput = true
        editingText = true
    }

    @ViewBuilder private func replyControl(_ turn: TranslationRecord, pillFill: Color) -> some View {
        Group {
            if let direction = ReplyDirection(to: turn) {
                Button { requestRecording(reply: direction) } label: {
                    Label("用\(turn.targetLanguage)回复", systemImage: "arrowshape.turn.up.left")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(MuralColor.orange)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(pillFill, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityHint("开始听\(direction.source.title)，译成\(direction.target.title)")
            } else if turn.sourceLanguage == "自动识别" {
                Menu {
                    Section("回复要译成哪种语言？") { ReplyLanguageChoices(turn: turn) { requestRecording(reply: $0) } }
                } label: {
                    Label("用\(turn.targetLanguage)回复", systemImage: "arrowshape.turn.up.left")
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(MuralColor.orange)
                        .padding(.horizontal, 12)
                        .frame(minHeight: 44)
                        .background(pillFill, in: Capsule())
                }
            }
        }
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
        case .start: .primary
        case .finish: .recording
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
        enum Action { case setMode, start(RecordingControl, ReplyDirection?, Bool) }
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

    private func requestRecording(reply: ReplyDirection? = nil, preservesDirection: Bool = false, using expected: RecordingControl? = nil) {
        let control = expected ?? model.recordingControl
        guard case .start = control, control == model.recordingControl else { return }
        dismissKeyboardFocus()
        if reply == nil {
            guard model.microphoneLocale != nil else { chooseLanguage(.source); return }
            if model.microphoneMatchesTarget { choosingSpeechDirection = true; return }
        }
        if !model.usesSystemTranslation, let endpoint = model.configuration.endpointURL, model.providerSpeechMode == nil {
            showRecordingChoice(for: endpoint, action: .start(control, reply, preservesDirection))
        } else {
            performTurnAction { model.performRecordingControl(control, reply: reply, preservesDirection: preservesDirection) }
        }
    }

    private func confirmRecordingChoice(_ mode: ProviderSpeechMode, request: RecordingConsent) {
        if case .start(let control, _, _) = request.action, control != model.recordingControl { return }
        guard model.selectProviderSpeechMode(mode, for: request.endpoint), case .start(let control, let reply, let preservesDirection) = request.action else { return }
        performTurnAction { model.performRecordingControl(control, reply: reply, preservesDirection: preservesDirection) }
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
            dismissKeyboardFocus()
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

    private var suggestedLanguage: ConversationLanguage {
        sharedLanguage == "中文" ? .en : .zh
    }

    var body: some View {
        NavigationStack {
            List {
                Group {
                Section("一键调整") {
                    Button { choose(.source, suggestedLanguage) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "bolt.fill")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(MuralColor.orange)
                                .frame(width: 28, height: 28)
                                .background(MuralColor.butter, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .accessibilityHidden(true)
                            Text("收音改为\(suggestedLanguage.title)（\(suggestedLanguage.title) → \(sharedLanguage)）")
                                .foregroundStyle(MuralColor.ink)
                        }
                    }
                    Button { choose(.target, suggestedLanguage) } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.left.arrow.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(MuralColor.orange)
                                .frame(width: 28, height: 28)
                                .background(MuralColor.butter, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                .accessibilityHidden(true)
                            Text("目标改为\(suggestedLanguage.title)（\(sharedLanguage) → \(suggestedLanguage.title)）")
                                .foregroundStyle(MuralColor.ink)
                        }
                    }
                }
                Section {
                    ForEach([LanguageSide.source, .target]) { side in
                        let title = side == .source ? "更改收音语言" : "更改目标语言"
                        let symbol = side == .source ? "mic.fill" : "globe"
                        NavigationLink {
                            List(ConversationLanguage.allCases.filter { $0.title != sharedLanguage }, id: \.self) { language in
                                Button { choose(side, language) } label: {
                                    HStack(spacing: 12) {
                                        Text(language.rawValue.uppercased())
                                            .font(.caption2.weight(.bold).monospaced())
                                            .foregroundStyle(MuralColor.orange)
                                            .frame(minWidth: 40, minHeight: 26)
                                            .padding(.horizontal, 4)
                                            .background(MuralColor.butter, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                            .accessibilityHidden(true)
                                        Text(language.title)
                                            .foregroundStyle(MuralColor.ink)
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .accessibilityLabel(language.title)
                                .muralListRows()
                            }
                            .muralListSurface()
                            .navigationTitle(title)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: symbol)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(MuralColor.orange)
                                    .frame(width: 28, height: 28)
                                    .background(MuralColor.butter, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                                    .accessibilityHidden(true)
                                Text(title)
                                    .foregroundStyle(MuralColor.ink)
                            }
                        }
                    }
                } header: { Text("麦克风和目标语言都是\(sharedLanguage)") } footer: {
                    Text("尚未录音。选好方向后，再点「说话」开始。")
                }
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
    let sourceLanguage: String
    let targetLanguage: String
    @Binding var microphoneLanguage: ConversationLanguage?
    let choose: (LanguageSide, String) -> Void
    @State private var activeSide: LanguageSide
    @State private var searchText = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private static let commonLanguageCases: [ConversationLanguage] = [.zh, .en, .ja, .ko, .fr, .de, .es]

    init(initialSide: LanguageSide, sourceLanguage: String, targetLanguage: String, microphoneLanguage: Binding<ConversationLanguage?>, choose: @escaping (LanguageSide, String) -> Void) {
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        _microphoneLanguage = microphoneLanguage
        self.choose = choose
        _activeSide = State(initialValue: initialSide)
    }

    private var selection: String { activeSide == .source ? sourceLanguage : targetLanguage }

    private var commonLanguages: [String] {
        (activeSide == .source ? ["自动识别"] : []) + Self.commonLanguageCases.map(\.title)
    }

    private var moreLanguages: [String] {
        let commonSet = Set(Self.commonLanguageCases)
        return ConversationLanguage.allCases.filter { !commonSet.contains($0) }.map(\.title)
    }

    private var allLanguages: [String] {
        (activeSide == .source ? ["自动识别"] : []) + ConversationLanguage.allCases.map(\.title)
    }

    private var filteredLanguages: [String] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return [] }
        return allLanguages.filter { name in
            name.lowercased().contains(query) ||
            Self.subtitle(for: name).lowercased().contains(query) ||
            Self.code(for: name).lowercased().contains(query) ||
            Self.searchKeywords(for: name).contains(query)
        }
    }

    private struct LanguagePairRow: Identifiable {
        let left: String
        let right: String?
        var id: String { left }
    }

    private var commonLanguageRows: [LanguagePairRow] {
        let items = commonLanguages
        return stride(from: 0, to: items.count, by: 2).map { index in
            LanguagePairRow(left: items[index], right: index + 1 < items.count ? items[index + 1] : nil)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Group {
                if !dynamicTypeSize.isAccessibilitySize {
                    Section {
                        Picker("设置方向", selection: $activeSide) {
                            Text("原文：\(sourceLanguage)").tag(LanguageSide.source)
                            Text("目标：\(targetLanguage)").tag(LanguageSide.target)
                        }
                        .pickerStyle(.segmented)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                        .listRowBackground(Color.clear)
                    }
                }
                if activeSide == .source && selection == "自动识别" {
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
                if !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Section("搜索结果") {
                        if filteredLanguages.isEmpty {
                            Text("未找到匹配的语言")
                                .foregroundStyle(MuralColor.secondary)
                        } else {
                            ForEach(filteredLanguages, id: \.self) { name in
                                languageRow(name)
                            }
                        }
                    }
                } else {
                    Section {
                        if dynamicTypeSize >= .xxLarge {
                            ForEach(commonLanguages, id: \.self) { name in
                                languageRow(name)
                            }
                        } else {
                            ForEach(commonLanguageRows) { pair in
                                HStack(spacing: 10) {
                                    languageTile(pair.left)
                                    if let right = pair.right {
                                        languageTile(right)
                                    } else {
                                        Color.clear
                                            .frame(maxWidth: .infinity)
                                            .accessibilityHidden(true)
                                    }
                                }
                                .listRowInsets(EdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0))
                                .listRowSeparator(.hidden)
                                .listRowBackground(Color.clear)
                            }
                        }
                    } header: {
                        Text("常用语言")
                    } footer: {
                        if activeSide == .source && selection != "自动识别" {
                            Text("麦克风按选定的原文语言收音。选「自动识别」后也可以单独设置麦克风语言。")
                        }
                    }
                    Section("更多语言") {
                        ForEach(moreLanguages, id: \.self) { name in
                            languageRow(name)
                        }
                    }
                }
                }
                .muralListRows()
            }
            .muralListSurface()
            .searchable(text: $searchText, prompt: "搜索语言名称或代码")
            .navigationTitle(activeSide.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.large])
    }

    private func languageTile(_ name: String) -> some View {
        let selected = name == selection
        let badge = Self.code(for: name).uppercased()
        return Button { choose(activeSide, name) } label: {
            HStack(spacing: 8) {
                Text(badge)
                    .font(.caption2.weight(.bold).monospaced())
                    .foregroundStyle(selected ? MuralColor.actionText : MuralColor.orange)
                    .frame(minWidth: 34, minHeight: 24)
                    .padding(.horizontal, 4)
                    .background(selected ? MuralColor.orange : MuralColor.butter, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MuralColor.ink)
                        .lineLimit(1)
                    Text(Self.subtitle(for: name))
                        .font(.caption2)
                        .foregroundStyle(MuralColor.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(MuralColor.orange)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
            .background(selected ? MuralColor.butter : MuralColor.paper, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(selected ? MuralColor.orange.opacity(0.45) : MuralColor.hairline, lineWidth: selected ? 1.5 : 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(name)
        .accessibilityValue(Self.subtitle(for: name))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func languageRow(_ name: String) -> some View {
        let selected = name == selection
        let badge = Self.code(for: name).uppercased()
        return Button { choose(activeSide, name) } label: {
            HStack(spacing: 12) {
                Text(badge)
                    .font(.caption2.weight(.bold).monospaced())
                    .foregroundStyle(selected ? MuralColor.actionText : MuralColor.orange)
                    .frame(minWidth: 40, minHeight: 26)
                    .padding(.horizontal, 4)
                    .background(selected ? MuralColor.orange : MuralColor.butter, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(name)
                        .font(.body.weight(selected ? .semibold : .regular))
                        .foregroundStyle(MuralColor.ink)
                    Text(Self.subtitle(for: name))
                        .font(.caption)
                        .foregroundStyle(MuralColor.secondary)
                }
                Spacer()
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(MuralColor.orange)
                        .accessibilityHidden(true)
                }
            }
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(name)
        .accessibilityValue(Self.subtitle(for: name))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private static func code(for name: String) -> String {
        if name == "自动识别" { return "auto" }
        return ConversationLanguage.allCases.first { $0.title == name }?.rawValue ?? ""
    }

    private static func searchKeywords(for name: String) -> String {
        switch name {
        case "自动识别": "auto detect zidong shibie"
        case "中文": "chinese zhongwen mandarin putonghua"
        case "英语": "english yingwen yingyu"
        case "日语": "japanese riyu riwen nihongo"
        case "韩语": "korean hanyu hanwen hangul"
        case "法语": "french fayu fawen"
        case "德语": "german deyu dewen"
        case "西班牙语": "spanish xibanyayu"
        case "俄语": "russian eyu ewen"
        case "葡萄牙语": "portuguese putaoyayu"
        case "意大利语": "italian yidaliyu"
        case "阿拉伯语": "arabic alaboyu"
        case "印地语": "hindi yindiyu"
        case "泰语": "thai taiyu"
        case "越南语": "vietnamese yuenanyu"
        default: ""
        }
    }

    private static func subtitle(for name: String) -> String {
        switch name {
        case "自动识别": "自动检测输入语言"
        case "中文": "简体中文 · zh"
        case "英语": "English · en"
        case "日语": "日本語 · ja"
        case "韩语": "한국어 · ko"
        case "法语": "Français · fr"
        case "德语": "Deutsch · de"
        case "西班牙语": "Español · es"
        case "俄语": "Русский · ru"
        case "葡萄牙语": "Português · pt"
        case "意大利语": "Italiano · it"
        case "阿拉伯语": "العربية · ar"
        case "印地语": "हिन्दी · hi"
        case "泰语": "ไทย · th"
        case "越南语": "Tiếng Việt · vi"
        default: name
        }
    }
}

private struct MicrophoneLanguageList: View {
    @Binding var selection: ConversationLanguage?
    @State private var searchText = ""
    @Environment(\.dismiss) private var dismiss
    private var choices: [ConversationLanguage?] {
        let all: [ConversationLanguage?] = [nil] + ConversationLanguage.allCases.map { Optional($0) }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !query.isEmpty else { return all }
        return all.filter { language in
            Self.title(for: language).lowercased().contains(query) ||
            (language?.rawValue.lowercased().contains(query) ?? "auto".contains(query))
        }
    }

    var body: some View {
        List(choices, id: \.self) { language in
            let selected = language == selection
            let badge = language?.rawValue.uppercased() ?? "AUTO"
            Button { selection = language; dismiss() } label: {
                HStack(spacing: 12) {
                    Text(badge)
                        .font(.caption2.weight(.bold).monospaced())
                        .foregroundStyle(selected ? MuralColor.actionText : MuralColor.orange)
                        .frame(minWidth: 40, minHeight: 26)
                        .padding(.horizontal, 4)
                        .background(selected ? MuralColor.orange : MuralColor.butter, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .accessibilityHidden(true)
                    Text(verbatim: Self.title(for: language))
                        .font(.body.weight(selected ? .semibold : .regular))
                        .foregroundStyle(MuralColor.ink)
                    Spacer()
                    if selected {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(MuralColor.orange)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .accessibilityLabel(Self.title(for: language))
            .accessibilityAddTraits(selected ? .isSelected : [])
            .muralListRows()
        }
        .muralListSurface()
        .searchable(text: $searchText, prompt: "搜索收音语言")
        .navigationTitle("麦克风语言")
    }

    static func title(for language: ConversationLanguage?) -> String {
        language?.title ?? "跟随 iPhone（\(ConversationLanguage.displayName(for: .current))）"
    }
}
