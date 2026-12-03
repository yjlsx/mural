import Foundation
@preconcurrency import AVFoundation
import Combine
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import MuralCore

enum SpeechInputPhase: Equatable { case idle, requestingPermission, starting, awaitingAudio, listening, finishing }
enum RecordingControl: Equatable { case start(UUID), cancelStart(UUID), finish(UUID), cancelWait(UUID) }
enum TextTurnControl: Hashable { case submit(UUID), cancel(UUID) }
struct SpeechInputFallback: Equatable {
    enum Reason: Equatable { case permission(SpeechPermissionStep), unavailable(String) }
    let reason: Reason
    let reply: ReplyDirection?

    var message: String {
        switch reason {
        case .permission(.blocked(let issue)): issue.message
        case .permission(.granted): "语音权限已开启。点按后才会开始收音，也可以继续打字。"
        case .permission(.askRecognition), .permission(.askMicrophone): "语音授权尚未完成。再次点按说话时才会申请，也可以继续打字。"
        case .unavailable(let detail): detail
        }
    }

    var canRetryVoice: Bool {
        if case .permission(.blocked) = reason { return false }
        return true
    }
}
enum TurnRecovery: Equatable {
    case reviewSource, retryTranslation, shortenSource, checkProvider
    case chooseSourceLanguage, chooseTargetLanguage, changeLanguagePair

    init(_ recovery: TranslationAPIError.Recovery) {
        switch recovery {
        case .retry: self = .retryTranslation
        case .checkProvider: self = .checkProvider
        case .shortenSource: self = .shortenSource
        case .reviewSource: self = .reviewSource
        }
    }
}
enum PreviewInterruption: Equatable {
    case finishLocally(String), providerPaused(TranslationAPIError)

    var message: String {
        switch self {
        case .finishLocally(let reason): reason
        case .providerPaused(let failure): "\(failure.message) 本段不再自动发送原文。"
        }
    }

    var providerFailure: TranslationAPIError? {
        if case .providerPaused(let failure) = self { return failure }
        return nil
    }
}
struct ConversationDraft: Identifiable {
    let id = UUID()
    let text: String
    let sourceLanguage: String
    let targetLanguage: String
    let recovery: TurnRecovery?
    var typedReplyLanguage: ConversationLanguage? = nil

    var displayTitle: String {
        let direction = "\(sourceLanguage) → \(targetLanguage)"
        return typedReplyLanguage == nil ? direction : "对方的打字回复 · \(direction)"
    }

    var excerpt: String {
        let prefix = text.prefix(60)
        return prefix.endIndex == text.endIndex ? String(prefix) : String(prefix) + "…"
    }
}
enum ModelCatalogState: Equatable { case idle, loading, cancelled, loaded([String]), failed(String) }
enum ConnectionTestState: Equatable { case idle, testing, cancelled, succeeded, failed(String) }

@MainActor
final class SpeechStartupBuffer {
    private var held: [SpeechCaptureEvent]? = []

    func hold(_ event: SpeechCaptureEvent) -> Bool {
        guard held != nil else { return false }
        held?.append(event)
        return true
    }

    func release() -> [SpeechCaptureEvent] {
        defer { held = nil }
        return held ?? []
    }
}

@MainActor
final class TranslationViewModel: ObservableObject {
    @Published var sourceText = "" {
        didSet {
            guard sourceText != oldValue else { return }
            input = TranslationInput(sourceText)
            if speechPhase == .idle { draftActionID = UUID() }
            sourceWasCompleted = false
            if speechPhase == .idle && isTranslating { cancelTranslation() }
            if !translatedText.isEmpty { translatedText = "" }
            if turnRecovery != nil { turnRecovery = nil }
            if speechInputFallback != nil { speechInputFallback = nil }
            if errorMessage != nil { errorMessage = nil }
            if noticeMessage != nil { noticeMessage = nil }
        }
    }
    private(set) var input = TranslationInput("")
    @Published var translatedText = ""
    @Published private(set) var configuration: TranslationConfiguration
    @Published private(set) var speechPreferences: SpeechPreferences
    @Published private(set) var isTranslating = false
    @Published private(set) var turnRecovery: TurnRecovery?
    @Published private(set) var connectionTest = ConnectionTestState.idle
    @Published private(set) var modelCatalog = ModelCatalogState.idle
    private(set) var firstTurnPair: TurnLanguagePair?
    @Published private(set) var turns: [TranslationRecord] = []
    @Published private(set) var parkedDrafts: [ConversationDraft] = []
    @Published private(set) var typedReplyLanguage: ConversationLanguage?
    private var sourceWasCompleted = false
    var hasUnfinishedSource: Bool {
        (!sourceWasCompleted || turnRecovery != nil) && !input.content.isEmpty
    }
    @Published private(set) var speakingTurn: TranslationRecord?
    @Published private(set) var isSynthesizingSpeech = false
    var speakingTurnID: UUID? { speakingTurn?.id }
    var isSlowReplay: Bool { activeSpeech?.slowReplay == true || activeProviderSpeech?.slowReplay == true }
    @Published private(set) var playbackIssue: TurnPlaybackIssue? {
        didSet {
            guard let issue = playbackIssue else { return }
            report(issue.reason == .interrupted ? .notice(issue.message) : .failed(issue.message))
        }
    }
    @Published private(set) var previewText = ""
    @Published private(set) var caption = LiveCaption()
    @Published private(set) var captureReply: ReplyDirection?
    let audioMeter = AudioLevelMeterModel()
    var audioLevel: Double { audioMeter.level }
    @Published private(set) var livePreviewsEnabled = false
    private var capturePreservesDirection = false
    private var pendingTurnConfiguration: TranslationConfiguration?
    var activeDraftLanguages: (source: String, target: String) {
        if let reply = captureReply { return (reply.source.title, reply.target.title) }
        if isTranslating, let pending = pendingTurnConfiguration { return (pending.sourceLanguage, pending.targetLanguage) }
        return (configuration.sourceLanguage, configuration.targetLanguage)
    }
    private var activeTurnConfiguration: TranslationConfiguration {
        guard let reply = captureReply else { return configuration }
        var next = configuration
        next.sourceLanguage = reply.source.title
        next.targetLanguage = reply.target.title
        return next
    }
    @Published private(set) var providerSpeechMode: ProviderSpeechMode?
    @Published private(set) var previewInterruption: PreviewInterruption?
    @Published private(set) var activeDeviceRequest: DeviceTranslationRequest?
    var devicePreviewRequest: DeviceTranslationRequest? { isTranslating ? nil : activeDeviceRequest }
    var deviceRequest: DeviceTranslationRequest? { isTranslating ? activeDeviceRequest : nil }
    @Published private(set) var speechPhase = SpeechInputPhase.idle {
        didSet { releaseHeldStatusEvent() }
    }
    @Published private(set) var captureLocale: Locale?
    @Published private(set) var captureSourceLabel: String?
    var microphoneLocale: Locale? { captureLocale ?? speechPreferences.recognitionLocale(for: configuration.sourceLanguage) }
    var microphoneMatchesTarget: Bool {
        microphoneLocale.map { ConversationLanguage.microphoneMatchesTarget($0, target: configuration.targetLanguage) } ?? false
    }
    @Published private(set) var speechInputFallback: SpeechInputFallback? {
        didSet {
            guard let fallback = speechInputFallback, fallback != oldValue else { return }
            report(fallback.reason == .permission(.granted) ? .notice(fallback.message) : .failed(fallback.message))
        }
    }
    let statusEvents = PassthroughSubject<ConversationStatusEvent, Never>()
    private var heldStatusEvent: ConversationStatusEvent?
    @Published var errorMessage: String? {
        didSet { if let errorMessage { report(.failed(errorMessage)) } }
    }
    @Published var noticeMessage: String? {
        didSet { if let noticeMessage { report(.notice(noticeMessage)) } }
    }

    private var holdsStatusEvents: Bool { speechPhase.keepsMicrophoneOpen || scenePhase != .active }

    private func report(_ event: ConversationStatusEvent) {
        if holdsStatusEvents { heldStatusEvent = event } else { statusEvents.send(event) }
    }

    private func releaseHeldStatusEvent() {
        guard !holdsStatusEvents, let held = heldStatusEvent else { return }
        heldStatusEvent = nil
        switch held {
        case .failed(let message), .notice(let message):
            let shown = [errorMessage, noticeMessage, playbackIssue?.message, speechInputFallback?.message]
            guard shown.contains(message) else { return }
        case .completed: break
        }
        statusEvents.send(held)
    }
    var usesSystemTranslation: Bool {
        if #available(iOS 18, *) { return configuration.service != .custom }
        return false
    }
    var needsProviderSetup: Bool { !usesSystemTranslation && !(configuration.hasApprovedEndpoint && hasProviderKey) }
    var deliveryDescription: String {
        if usesSystemTranslation { return "本机翻译与语音识别 · 首次使用可能需要下载语言包" }
        if keychainUnavailable { return "钥匙串暂不可读 · 新输入不会发往接口" }
        guard !needsProviderSetup, configuration.normalizedBaseURL?.host != nil else {
            return "尚未授权外部接口 · 输入内容不会发送"
        }
        return "自选接口已就绪"
    }

    let store: TranslationStore
    private let recognizer: any SpeechCapturing
    private let audioReadyTimeout: Duration
    private let firstTextTimeout: Duration
    private var captureTimeoutTask: Task<Void, Never>?
    private let finalResultTimeout: Duration
    private let pauseEndTimeout: Duration
    private var pauseEndTask: Task<Void, Never>?
    private let previewInterval: Duration
    private var previewDelayTask: Task<Void, Never>?
    private var inFlightProviderPreviewSource: String?
    private var lastPreviewStartedAt: ContinuousClock.Instant?
    private var activePreviewSource: String? { inFlightProviderPreviewSource ?? devicePreviewRequest?.text }
    private var visiblePreviewSource: String?
    var pendingCaptionExcerpt: String? {
        guard let visiblePreviewSource else { return nil }
        if speechPhase == .idle {
            guard isTranslating, !translatedText.isEmpty else { return nil }
        } else if previewText.isEmpty { return nil }
        return LiveCaption.pendingSourceExcerpt(after: visiblePreviewSource, in: sourceText)
    }
    private var completedPreview: (source: String, translation: TurnTranslation)?
    private let api: any TranslationAPIProviding
    private let speechOutput: any TurnSpeechOutput
    private var translationTask: Task<Void, Never>?
    private var draftActionID = UUID()
    private var listeningTask: Task<Void, Never>?
    private var connectionTask: Task<Void, Never>?
    private var catalogTask: Task<Void, Never>?
    private var finalizationTask: Task<Void, Never>?
    private var finalizationWindow: SpeechFinalizationWindow?
    @Published private(set) var receivedPartial = false
    private var providerRequestID = UUID()
    private var listeningID = UUID()
    private var scenePhase: ScenePhase = .inactive
    private var captureAuthorized = false
    private var captureInputPorts: Set<String> = []
    private var deferredDeviceResult: Result<TurnTranslation, Error>?
    private var activeSpeech: (utterance: AVSpeechUtterance, route: TurnOutputRoute, slowReplay: Bool)?
    private let providerAudioPlayer = ProviderAudioPlayer()
    private var providerSpeechTask: Task<Void, Never>?
    private var activeProviderSpeech: (token: UUID, route: TurnOutputRoute, slowReplay: Bool)?
    private var automaticPlaybackRoute: TurnOutputRoute?
    private var pendingPlaybackRoute: (turnID: UUID, route: TurnOutputRoute, canConfirm: Bool)?
    private let credentialService: String
    private let credentialReader: TranslationKeychain.ProviderReader
    @Published private var credentialStatus: TranslationKeychain.ProviderStatus

    var hasTranslationKey: Bool { credentialStatus.isPresent }
    var keychainUnavailable: Bool { credentialStatus == .unavailable }
    var hasProviderKey: Bool { credentialStatus.matches(configuration.endpointURL) }

    private func credentialFeedback(_ fallback: String) -> String {
        keychainUnavailable ? TranslationKeychain.KeychainError.unavailable.localizedDescription : fallback
    }

    private func setCredentialStatus(_ status: TranslationKeychain.ProviderStatus) {
        guard credentialStatus != status else { return }
        let wasUnavailable = keychainUnavailable
        credentialStatus = status
        if wasUnavailable {
            let priorHint = TranslationKeychain.KeychainError.unavailable.localizedDescription
            if errorMessage == priorHint { errorMessage = nil }
            if connectionTest == .failed(priorHint) { connectionTest = .idle }
            if modelCatalog == .failed(priorHint) { modelCatalog = .idle }
        }
    }

    func refreshCredentialStatus() {
        setCredentialStatus(credentialReader(nil, credentialService).status)
    }

    private func requireReadableKeychain() throws {
        refreshCredentialStatus()
        if keychainUnavailable { throw TranslationKeychain.KeychainError.unavailable }
    }

    private func readApprovedProviderKey() -> String? {
        guard configuration.hasApprovedEndpoint else { return nil }
        let access = credentialReader(configuration.endpointURL, credentialService)
        setCredentialStatus(access.status)
        return access.key
    }

    init(store: TranslationStore, api: (any TranslationAPIProviding)? = nil, recognizer: (any SpeechCapturing)? = nil, audioReadyTimeout: Duration = .seconds(8), firstTextTimeout: Duration = .seconds(30), finalResultTimeout: Duration = .milliseconds(900), previewInterval: Duration = .milliseconds(650), speechOutput: (any TurnSpeechOutput)? = nil, credentialService: String = "com.mural.translation", credentialReader: @escaping TranslationKeychain.ProviderReader = TranslationKeychain.providerAccess(for:service:), pauseEndTimeout: Duration = .milliseconds(1200)) {
        self.store = store
        self.api = api ?? TranslationAPIClient()
        self.recognizer = recognizer ?? SpeechRecognizer()
        self.audioReadyTimeout = audioReadyTimeout
        self.firstTextTimeout = firstTextTimeout
        self.finalResultTimeout = finalResultTimeout
        self.pauseEndTimeout = pauseEndTimeout
        self.previewInterval = previewInterval
        self.credentialService = credentialService
        self.credentialReader = credentialReader
        credentialStatus = credentialReader(nil, credentialService).status
        self.speechOutput = speechOutput ?? SystemTurnSpeechOutput()
        configuration = store.configuration
        speechPreferences = store.speechPreferences
        let initialUsesSystem: Bool
        if #available(iOS 18, *) { initialUsesSystem = configuration.service != .custom } else { initialUsesSystem = false }
        providerSpeechMode = (!initialUsesSystem && configuration.hasApprovedEndpoint) ? configuration.providerSpeechMode : nil
        self.speechOutput.onEnd = { [weak self] utterance, reason in
            guard let self, activeSpeech?.utterance === utterance else { return }
            switch reason {
            case .finished: endSpeech(stopOutput: false)
            case .cancelled: interruptPlayback(stopOutput: false)
            }
        }
        self.providerAudioPlayer.onEnd = { [weak self] token, reason in
            guard let self, activeProviderSpeech?.token == token else { return }
            switch reason {
            case .finished: endSpeech(stopOutput: false)
            case .cancelled: interruptPlayback(stopOutput: false)
            }
        }
        self.recognizer.onAudioLevel = { [weak self] level in
            guard let self, self.speechPhase == .listening || self.speechPhase == .awaitingAudio else { return }
            self.audioMeter.level = self.audioMeter.level * 0.35 + level * 0.65
        }
    }

    func updateConfiguration(_ change: (inout TranslationConfiguration) -> Void) {
        var next = configuration
        change(&next)
        if next.endpointURL != configuration.endpointURL || next.service != configuration.service {
            next.approvedEndpoint = nil
            next.providerSpeechMode = nil
        }
        guard next != configuration else { return }
        let directionChanged = next.sourceLanguage != configuration.sourceLanguage || next.targetLanguage != configuration.targetLanguage
        let adjustingDeviceLanguage = turnRecovery == .chooseSourceLanguage || turnRecovery == .chooseTargetLanguage || turnRecovery == .changeLanguagePair
        if directionChanged { typedReplyLanguage = nil }
        if next.approvedEndpoint != configuration.approvedEndpoint {
            next.providerSpeechMode = nil
            providerSpeechMode = nil
        }
        suspend()
        let nextUsesSystem: Bool
        if #available(iOS 18, *) { nextUsesSystem = next.service != .custom } else { nextUsesSystem = false }
        turnRecovery = adjustingDeviceLanguage && directionChanged && nextUsesSystem ? .retryTranslation : nil
        translatedText = ""
        errorMessage = nil
        noticeMessage = nil
        configuration = next
        store.configuration = next
    }

    func swapLanguages() {
        let next = configuration.swappedLanguages
        guard next != configuration else { return }
        let previousSource = sourceText
        let previousResult = isTranslating ? "" : translatedText
        let wasCompleted = sourceWasCompleted
        updateConfiguration { $0 = next }
        if !previousResult.isEmpty {
            sourceText = previousResult
            translatedText = previousSource
            sourceWasCompleted = wasCompleted
        }
    }

    func configureProvider(baseURL: String, model: String, key: String?, confirmedSavedEndpoint: URL? = nil, usesModelDefaultTemperature: Bool? = nil, usesConversationContext: Bool? = nil) throws {
        var next = configuration
        next.baseURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        next.model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        if let usesModelDefaultTemperature { next.usesModelDefaultTemperature = usesModelDefaultTemperature ? true : nil }
        if let usesConversationContext { next.usesConversationContext = usesConversationContext ? true : nil }
        guard next.isValid, let endpoint = next.endpointURL else { throw TranslationAPIError(message: "请检查接口地址和模型名称。") }
        let recovery: TurnRecovery? = turnRecovery == .checkProvider ? .retryTranslation : (endpoint == configuration.endpointURL ? turnRecovery : nil)
        if let confirmedSavedEndpoint {
            guard scenePhase == .active, !usesSystemTranslation, key == nil, !configuration.hasApprovedEndpoint,
                  endpoint.absoluteString == confirmedSavedEndpoint.absoluteString, endpoint.absoluteString == configuration.endpointURL?.absoluteString else {
                throw TranslationAPIError(message: "接口配置已变化，请重新核对接收地址。")
            }
            try requireReadableKeychain()
            guard credentialStatus.matches(endpoint) else { throw TranslationAPIError(message: "没有与此地址匹配的已保存 Key，请重新输入并授权。") }
            next.providerSpeechMode = nil
            providerSpeechMode = nil
        } else if let key, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try requireReadableKeychain()
            try TranslationKeychain.saveProviderKey(key, for: endpoint, service: credentialService)
            setCredentialStatus(.bound(endpoint.absoluteString))
            next.providerSpeechMode = nil
            providerSpeechMode = nil
        } else {
            guard endpoint == configuration.endpointURL, readApprovedProviderKey() != nil else {
                throw TranslationAPIError(message: credentialFeedback("更换接口地址时，请重新输入 API Key 并确认接收地址。"))
            }
        }
        if endpoint != configuration.endpointURL || (key?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false) {
            api.clearSpeechCache()
        }
        suspend()
        next.approvedEndpoint = endpoint.absoluteString
        next.service = .custom
        turnRecovery = recovery
        configuration = next
        store.configuration = next
        translatedText = ""
        errorMessage = nil
        noticeMessage = nil
    }

    func saveTranslationKey(_ value: String) throws {
        try configureProvider(baseURL: configuration.baseURL, model: configuration.model, key: value)
    }

    func removeTranslationKey() throws {
        try requireReadableKeychain()
        try TranslationKeychain.remove(service: credentialService)
        api.clearSpeechCache()
        suspend()
        turnRecovery = nil
        translatedText = ""
        errorMessage = nil
        setCredentialStatus(.missing)
        updateConfiguration { $0.approvedEndpoint = nil }
    }

    func resetModelCatalog(userCancelled: Bool = false) {
        guard !userCancelled || modelCatalog == .loading else { return }
        catalogTask?.cancel()
        catalogTask = nil
        modelCatalog = userCancelled ? .cancelled : .idle
    }

    func fetchModels(baseURL: String, draftKey: String, confirmedURL: URL) {
        resetModelCatalog()
        let draft = TranslationConfiguration(baseURL: baseURL)
        guard scenePhase == .active, !usesSystemTranslation, draft.modelsURL == confirmedURL else { return }
        let typedKey = draftKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typedKey.isEmpty {
            do { try requireReadableKeychain() } catch { modelCatalog = .failed(error.localizedDescription); return }
        }
        let sameEndpoint = draft.endpointURL == configuration.endpointURL
        guard let key = typedKey.isEmpty ? (sameEndpoint ? readApprovedProviderKey() : nil) : typedKey else {
            modelCatalog = .failed(credentialFeedback("请为此接口输入 API Key。"))
            return
        }
        modelCatalog = .loading
        catalogTask = Task { [weak self, api] in
            do {
                try Task.checkCancellation()
                let names = try await api.fetchModels(configuration: draft, apiKey: key)
                guard !Task.isCancelled else { return }
                self?.modelCatalog = .loaded(names)
            } catch {
                guard !Task.isCancelled else { return }
                self?.modelCatalog = .failed(TranslationAPIError.feedback(for: error))
            }
        }
    }

    func testConnection() {
        guard scenePhase == .active, connectionTest != .testing else { return }
        guard !usesSystemTranslation, configuration.hasApprovedEndpoint else { connectionTest = .failed("请先确认接收原文的接口。"); return }
        guard let key = readApprovedProviderKey() else { connectionTest = .failed(credentialFeedback("请先为此接口保存 API Key。")); return }
        let snapshot = configuration
        connectionTest = .testing
        connectionTask = Task { [weak self, api] in
            do {
                try Task.checkCancellation()
                try await api.testConnection(configuration: snapshot, apiKey: key)
                guard let self, !Task.isCancelled else { return }
                connectionTask = nil
                connectionTest = .succeeded
            } catch {
                guard let self, !Task.isCancelled else { return }
                connectionTask = nil
                connectionTest = .failed(TranslationAPIError.feedback(for: error))
            }
        }
    }

    func resetConnectionTest(userCancelled: Bool = false) {
        guard !userCancelled || connectionTest == .testing else { return }
        connectionTask?.cancel()
        connectionTask = nil
        if connectionTest != .idle { connectionTest = userCancelled ? .cancelled : .idle }
    }

    func updateSpeechPreferences(_ change: (inout SpeechPreferences) -> Void) {
        var next = speechPreferences
        change(&next)
        speechPreferences = next
        store.speechPreferences = next
        if !next.autoFinishOnPause { cancelPauseEndTimer() }
    }

    var textTurnControl: TextTurnControl {
        isTranslating ? .cancel(activeDeviceRequest?.id ?? providerRequestID) : .submit(draftActionID)
    }

    func performTextTurnControl(_ control: TextTurnControl) {
        guard control == textTurnControl, scenePhase == .active, speechPhase == .idle else { return }
        switch control {
        case .submit: translateNow()
        case .cancel: cancelPendingTranslation()
        }
    }

    func translateNow() {
        guard scenePhase == .active, speechPhase == .idle, !isTranslating else { return }
        speechInputFallback = nil
        prepareAutomaticPlaybackForTurn()
        scheduleTranslation()
    }

    func cancelPendingTranslation() {
        guard isTranslating, speechPhase == .idle else { return }
        if let pending = pendingTurnConfiguration { alignDirectionForUnfinishedDraft(from: pending) }
        cancelTranslation()
        automaticPlaybackRoute = nil
        turnRecovery = .retryTranslation
    }

    func selectProviderSpeechMode(_ mode: ProviderSpeechMode, for endpoint: URL) -> Bool {
        guard scenePhase == .active, speechPhase == .idle, !isTranslating, !usesSystemTranslation,
              !needsProviderSetup, configuration.approvedEndpoint == endpoint.absoluteString else { return false }
        providerSpeechMode = mode
        if configuration.providerSpeechMode != mode {
            configuration.providerSpeechMode = mode
            store.configuration = configuration
        }
        return true
    }

    func dismissNotice() {
        noticeMessage = nil
    }

    var recordingControl: RecordingControl {
        switch speechPhase {
        case .idle: .start(listeningID)
        case .requestingPermission, .starting, .awaitingAudio: .cancelStart(listeningID)
        case .listening: .finish(listeningID)
        case .finishing: .cancelWait(listeningID)
        }
    }

    func performRecordingControl(_ control: RecordingControl, reply: ReplyDirection? = nil, preservesDirection: Bool = false) {
        guard control == recordingControl, reply == nil || speechPhase == .idle else { return }
        switch control {
        case .cancelStart: cancelListening(); return
        case .cancelWait:
            if receivedPartial {
                if capturePreservesDirection, let activeReply = captureReply { applyReplyDirection(activeReply) }
                turnRecovery = .reviewSource
            }
            cancelListening()
            return
        case .finish: finishInput(); return
        case .start: break
        }
        guard scenePhase == .active, !isTranslating else { return }
        speechInputFallback = nil
        let language = reply?.source.title ?? configuration.sourceLanguage
        guard let locale = speechPreferences.recognitionLocale(for: language) else {
            errorMessage = "麦克风不支持「\(language)」。请点「原文语言」选择其他语言，或用键盘输入。"
            return
        }
        let target = reply?.target.title ?? configuration.targetLanguage
        guard !ConversationLanguage.microphoneMatchesTarget(locale, target: target) else {
            errorMessage = "麦克风和目标语言都是\(target)。请更改收音语言或目标语言，再开始说话。"
            return
        }
        guard usesSystemTranslation || readApprovedProviderKey() != nil else { errorMessage = credentialFeedback("请先在设置中保存翻译接口。"); return }
        cancelTranslation()
        errorMessage = nil
        noticeMessage = nil
        stopSpeaking()
        prepareAutomaticPlaybackForTurn()
        receivedPartial = false
        captureReply = reply
        capturePreservesDirection = reply != nil && preservesDirection
        livePreviewsEnabled = usesSystemTranslation || providerSpeechMode == .live
        captureLocale = locale
        let sessionID = listeningID
        speechPhase = recognizer.permissionStep.needsPrompt ? .requestingPermission : .starting
        listeningTask = Task { [weak self, recognizer] in
            guard !Task.isCancelled else { return }
            let permissionIssue = await recognizer.requestAccess()
            guard let self, listeningID == sessionID, !Task.isCancelled else { return }
            if let permissionIssue {
                cancelListening()
                speechInputFallback = SpeechInputFallback(reason: .permission(.blocked(permissionIssue)), reply: reply)
                return
            }
            captureAuthorized = true
            startAuthorizedCaptureIfReady()
        }
    }

    func updateScenePhase(_ phase: ScenePhase) {
        let previousPhase = scenePhase
        scenePhase = phase
        switch phase {
        case .active:
            if previousPhase != .active {
                refreshCredentialStatus()
                if let fallback = speechInputFallback, case .permission = fallback.reason {
                    speechInputFallback = SpeechInputFallback(reason: .permission(recognizer.permissionStep), reply: fallback.reply)
                }
            }
            startAuthorizedCaptureIfReady()
            if let result = deferredDeviceResult, let request = deviceRequest {
                finishFinalDeviceRequest(request, result: result)
            }
            releaseHeldStatusEvent()
        case .inactive where speechPhase == .requestingPermission: break
        case .inactive where deviceRequest != nil:
            interruptPlayback(stopOutput: true)
        default:
            if phase == .background {
                api.clearSpeechCache()
                setCredentialStatus(.unavailable)
            }
            interruptPlayback(stopOutput: true)
            suspendCaptureAndTranslation(keepPermissionRecovery: true)
        }
    }

    private func startAuthorizedCaptureIfReady() {
        guard scenePhase == .active, speechPhase == .requestingPermission || speechPhase == .starting,
              captureAuthorized, let locale = captureLocale else { return }
        guard usesSystemTranslation || readApprovedProviderKey() != nil else {
            cancelListening()
            errorMessage = credentialFeedback("请先在设置中保存翻译接口。")
            return
        }
        captureAuthorized = false
        let sessionID = listeningID
        do {
            speechPhase = .awaitingAudio
            let startup = SpeechStartupBuffer()
            let initialInputs = try recognizer.start(locale: locale, onDeviceOnly: usesSystemTranslation) { [weak self] event in
                if !startup.hold(event) { self?.receiveSpeech(event, sessionID: sessionID) }
            }
            let queued = startup.release()
            guard listeningID == sessionID, speechPhase == .awaitingAudio else { return }
            captureInputPorts = initialInputs
            guard validateCaptureInput() else { return }
            scheduleCaptureTimeout(in: .awaitingAudio, after: audioReadyTimeout)
            for event in queued { receiveSpeech(event, sessionID: sessionID) }
        } catch {
            guard listeningID == sessionID else { return }
            let fallback = SpeechInputFallback(reason: .unavailable("无法开始录音：\(error.localizedDescription)"), reply: captureReply)
            cancelListening()
            speechInputFallback = fallback
        }
    }

    private func scheduleCaptureTimeout(in phase: SpeechInputPhase, after delay: Duration) {
        cancelCaptureTimeout()
        let sessionID = listeningID
        let deadline = ContinuousClock().now.advanced(by: delay)
        captureTimeoutTask = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: deadline) } catch { return }
            guard let self, listeningID == sessionID, speechPhase == phase, !receivedPartial else { return }
            if phase == .awaitingAudio {
                let reply = captureReply
                cancelListening()
                speechInputFallback = SpeechInputFallback(reason: .unavailable("麦克风没有传入音频。请检查耳机或麦克风，再说一次，或改用键盘。"), reply: reply)
            } else { finishInput() }
        }
    }

    private func markAudioReady() {
        guard speechPhase == .awaitingAudio else { return }
        speechPhase = .listening
        scheduleCaptureTimeout(in: .listening, after: firstTextTimeout)
    }

    private func finishInput() {
        guard validateCaptureInput() else { return }
        cancelCaptureTimeout()
        cancelPauseEndTimer()
        speechPhase = .finishing
        captureSourceLabel = nil
        audioMeter.level = 0
        let window = SpeechFinalizationWindow(start: ContinuousClock().now, quietPeriod: finalResultTimeout, lastTranscript: receivedPartial ? sourceText : nil)
        finalizationWindow = window
        scheduleFinalizationTimeout(at: window.deadline)
        recognizer.endInput()
    }

    private func cancelPauseEndTimer() {
        pauseEndTask?.cancel()
        pauseEndTask = nil
    }

    private func schedulePauseEndIfEnabled(after delay: Duration? = nil) {
        cancelPauseEndTimer()
        guard speechPhase == .listening, speechPreferences.autoFinishOnPause, receivedPartial else { return }
        let sessionID = listeningID
        let expectedSource = sourceText
        let deadline = ContinuousClock().now.advanced(by: delay ?? pauseEndTimeout)
        pauseEndTask = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: deadline) } catch { return }
            guard let self, listeningID == sessionID, speechPhase == .listening,
                  speechPreferences.autoFinishOnPause, sourceText == expectedSource else { return }
            if audioLevel > 0.22 {
                schedulePauseEndIfEnabled(after: .milliseconds(600))
                return
            }
            finishInput()
        }
    }

    private func scheduleFinalizationTimeout(at deadline: ContinuousClock.Instant) {
        let sessionID = listeningID
        finalizationTask?.cancel()
        finalizationTask = Task { [weak self] in
            do { try await ContinuousClock().sleep(until: deadline) } catch { return }
            guard let self, listeningID == sessionID, speechPhase == .finishing, finalizationWindow?.deadline == deadline else { return }
            finishWithoutFinalText()
        }
    }

    private func receiveSpeech(_ event: SpeechCaptureEvent, sessionID: UUID) {
        guard sessionID == listeningID, speechPhase == .awaitingAudio || speechPhase == .listening || speechPhase == .finishing else { return }
        guard validateCaptureInput() else { return }
        if let window = finalizationWindow, ContinuousClock().now >= window.deadline {
            // A final transcript that arrives after the quiet period is still better than the last partial.
            guard case .final = event else { finishWithoutFinalText(); return }
        }
        switch event {
        case .audioReady: markAudioReady()
        case .partial(let rawText):
            let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard TranslationText.hasVisibleText(text) else { return }
            markAudioReady()
            if finalizationWindow?.notePartial(text, at: ContinuousClock().now) == true, let window = finalizationWindow {
                scheduleFinalizationTimeout(at: window.deadline)
            }
            let changed = !receivedPartial || text != sourceText
            beginSpokenSourceIfNeeded()
            let nextCaption = LiveCaption(previous: receivedPartial ? sourceText : "", current: text)
            if caption != nextCaption { caption = nextCaption }
            refreshVisiblePreview(for: text)
            if !receivedPartial { receivedPartial = true }
            if sourceText != text { sourceText = text }
            queuePreview()
            if changed { schedulePauseEndIfEnabled() }
        case .final(let text):
            let finalText = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard TranslationText.hasVisibleText(finalText) else { finishWithoutFinalText(); return }
            beginSpokenSourceIfNeeded()
            finalizeSpokenTurn(finalText)
        case .interrupted(let lastTranscript):
            if let lastTranscript, TranslationText.hasVisibleText(lastTranscript) {
                beginSpokenSourceIfNeeded()
                sourceText = lastTranscript
                translatedText = ""
                receivedPartial = true
            }
            interruptAudio()
        }
    }

    private func finalizeSpokenTurn(_ finalText: String) {
        let turnConfiguration = activeTurnConfiguration
        let matchingPreview = completedPreview.flatMap { $0.source == finalText ? $0.translation : nil }
        let draftSource = visiblePreviewSource.flatMap { !previewText.isEmpty && LiveCaption.canCarryPreview(from: $0, into: finalText) ? $0 : nil }
        let draft = draftSource == nil ? "" : previewText
        let pausedProvider = previewInterruption?.providerFailure
        if matchingPreview == nil, inFlightProviderPreviewSource == finalText || devicePreviewRequest?.text == finalText {
            sourceText = finalText
            inFlightProviderPreviewSource = nil
            pendingTurnConfiguration = turnConfiguration
            isTranslating = true
            cancelListening()
            turnRecovery = nil
            translatedText = draft
        } else {
            cancelListening()
            sourceText = finalText
            if let matchingPreview { complete(matchingPreview, source: finalText, configuration: turnConfiguration) }
            else { scheduleTranslation(draft: draft, pausedProvider: pausedProvider, configuration: turnConfiguration) }
        }
        if isTranslating { visiblePreviewSource = draftSource }
    }

    private func beginSpokenSourceIfNeeded() {
        guard !receivedPartial else { return }
        cancelCaptureTimeout()
        parkCurrentDraft()
        typedReplyLanguage = nil
        sourceWasCompleted = false
        turnRecovery = nil
        guard let reply = captureReply else { return }
        translatedText = ""
        if !capturePreservesDirection { applyReplyDirection(reply) }
    }

    private func applyReplyDirection(_ reply: ReplyDirection) {
        var next = configuration
        next.sourceLanguage = reply.source.title
        next.targetLanguage = reply.target.title
        guard next != configuration else { return }
        configuration = next
        store.configuration = next
    }

    private func alignDirectionForUnfinishedDraft(from turnConfiguration: TranslationConfiguration) {
        guard turnConfiguration.sourceLanguage != configuration.sourceLanguage ||
              turnConfiguration.targetLanguage != configuration.targetLanguage else { return }
        var next = configuration
        next.sourceLanguage = turnConfiguration.sourceLanguage
        next.targetLanguage = turnConfiguration.targetLanguage
        configuration = next
        store.configuration = next
    }

    private func finishWithoutFinalText() {
        let hasDraft = receivedPartial
        let reply = captureReply
        guard hasDraft else {
            cancelListening()
            speechInputFallback = SpeechInputFallback(reason: .unavailable("麦克风已关闭，没有识别到语音。可以再说一次，或改用键盘。"), reply: reply)
            return
        }
        // The recognizer did not confirm the turn in time. Translate the last transcript the
        // person saw instead of making them tap again, and say so, so they can correct it.
        finalizeSpokenTurn(sourceText)
        if errorMessage == nil { noticeMessage = Self.unconfirmedTranscriptNotice }
    }

    static let unconfirmedTranscriptNotice = "未等到系统确认整句，已按最后识别到的原文翻译。如有出入，可修改原文后重新翻译。"

    private func refreshVisiblePreview(for text: String, completedOnly: Bool = false) {
        let keepVisible = !completedOnly && (visiblePreviewSource.map { LiveCaption.canCarryPreview(from: $0, into: text) } ?? false)
        if let cached = completedPreview, LiveCaption.canCarryPreview(from: cached.source, into: text) {
            let exact = text == cached.source
            if exact, activePreviewSource != nil { cancelTranslation() }
            if !keepVisible || (exact && visiblePreviewSource != cached.source) {
                visiblePreviewSource = cached.source
                previewText = cached.translation.text
            }
        } else if !keepVisible, visiblePreviewSource != nil {
            visiblePreviewSource = nil
            previewText = ""
        }
    }

    private var needsPreview: Bool {
        guard livePreviewsEnabled, speechPhase == .listening, sourceText != completedPreview?.source else { return false }
        if let activePreviewSource, LiveCaption.canCarryPreview(from: activePreviewSource, into: sourceText) { return false }
        return input.canSubmit
    }

    private func queuePreview() {
        guard previewDelayTask == nil, needsPreview else { return }
        let sessionID = listeningID
        let clock = ContinuousClock()
        let deadline = lastPreviewStartedAt?.advanced(by: previewInterval)
            ?? clock.now.advanced(by: usesSystemTranslation ? .zero : previewInterval)
        previewDelayTask = Task { [weak self] in
            do { try await clock.sleep(until: deadline) } catch { return }
            guard let self, listeningID == sessionID else { return }
            previewDelayTask = nil
            guard needsPreview else { return }
            let snapshot = sourceText
            let turnConfiguration = activeTurnConfiguration
            if activePreviewSource != nil { cancelTranslation() }
            if usesSystemTranslation {
                guard let captureLocale, let request = DeviceTranslationRequest(id: UUID(), text: snapshot, configuration: turnConfiguration, previewLocale: captureLocale) else {
                    disablePreviews(.finishLocally(DevicePreviewUnavailable.unsupportedPair.message))
                    return
                }
                lastPreviewStartedAt = clock.now
                activeDeviceRequest = request
                return
            }
            guard let key = readApprovedProviderKey() else {
                let message = keychainUnavailable ? "读取字幕密钥时钥匙串不可用。请在恢复后手动重试本段。" : "接口密钥不可用，请在设置中检查。"
                disablePreviews(.providerPaused(.init(message: message)))
                return
            }
            lastPreviewStartedAt = clock.now
            inFlightProviderPreviewSource = snapshot
            startProviderRequest(source: snapshot, apiKey: key, configuration: turnConfiguration)
        }
    }

    private func acceptPreview(_ result: TurnTranslation?, source: String) {
        guard LiveCaption.canCarryPreview(from: source, into: sourceText) else { return }
        guard let result, TranslationText.hasVisibleText(result.text) else {
            disablePreviews(usesSystemTranslation ? .finishLocally("临时翻译未完成，本段继续识别原文，说完后再翻译。") : .providerPaused(.init(message: "接口未返回可用译文。")))
            return
        }
        visiblePreviewSource = source
        previewText = result.text
        completedPreview = (source, result)
    }

    private func keepVisibleCaption(over update: String, for source: String) -> Bool {
        guard let visiblePreviewSource, visiblePreviewSource != source,
              LiveCaption.canCarryPreview(from: visiblePreviewSource, into: source) else { return false }
        let displayed = isTranslating ? translatedText : previewText
        return displayed.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(update.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func disablePreviews(_ issue: PreviewInterruption) {
        livePreviewsEnabled = false
        previewInterruption = issue
        refreshVisiblePreview(for: sourceText, completedOnly: true)
    }

    func clear() {
        suspend()
        turnRecovery = nil
        sourceText = ""; translatedText = ""; errorMessage = nil; noticeMessage = nil
    }

    func clearKeyboardDraft(_ control: TextTurnControl) {
        guard scenePhase == .active, speechPhase == .idle, !isTranslating,
              control == .submit(draftActionID), !sourceText.isEmpty else { return }
        sourceText = ""
    }

    func pasteIntoEmptyDraft(_ text: String, for control: TextTurnControl) {
        guard scenePhase == .active, speechPhase == .idle, !isTranslating,
              control == .submit(draftActionID), sourceText.isEmpty else { return }
        sourceText = text
    }

    func clearConversation() {
        clear()
        typedReplyLanguage = nil
        firstTurnPair = nil
        turns.removeAll()
        store.forgetUnsavedTurns()
        parkedDrafts.removeAll()
    }

    private func parkCurrentDraft() {
        guard hasUnfinishedSource else { return }
        parkedDrafts.append(ConversationDraft(text: sourceText, sourceLanguage: configuration.sourceLanguage,
                                              targetLanguage: configuration.targetLanguage, recovery: turnRecovery == .checkProvider ? .retryTranslation : turnRecovery, typedReplyLanguage: typedReplyLanguage))
    }

    var suggestedSplitPoint: String.Index? {
        guard speechPhase == .idle, !isTranslating, !sourceWasCompleted || turnRecovery != nil,
              turnRecovery == .shortenSource || input.exceedsLimit else { return nil }
        return TranslationSourceSplit.boundary(for: input)
    }

    func splitCurrentDraft() -> Bool {
        guard scenePhase == .active, let cut = suggestedSplitPoint else { return false }
        let first = String(sourceText[..<cut])
        parkedDrafts.append(ConversationDraft(text: String(sourceText[cut...]), sourceLanguage: configuration.sourceLanguage,
                                              targetLanguage: configuration.targetLanguage, recovery: nil, typedReplyLanguage: typedReplyLanguage))
        sourceText = first
        noticeMessage = "前段已放入输入框，后段在「暂存草稿」中。拆分不会发起新请求。"
        return true
    }

    func prepareKeyboardInput() {
        guard speechPhase == .idle, !isTranslating else { return }
        draftActionID = UUID()
        speechInputFallback = nil
        if sourceWasCompleted && turnRecovery == nil { sourceText = "" }
    }

    func prepareTypedReply(_ reply: ReplyDirection) -> Bool {
        guard scenePhase == .active, speechPhase == .idle, !isTranslating else { return false }
        draftActionID = UUID()
        parkCurrentDraft()
        applyReplyDirection(reply)
        typedReplyLanguage = reply.source
        sourceText = ""
        translatedText = ""
        sourceWasCompleted = false
        turnRecovery = nil
        speechInputFallback = nil
        errorMessage = nil
        noticeMessage = nil
        return true
    }

    @discardableResult
    func restoreDraft(id: UUID) -> Bool {
        guard speechPhase == .idle, !isTranslating, let index = parkedDrafts.firstIndex(where: { $0.id == id }) else { return false }
        let draft = parkedDrafts.remove(at: index)
        parkCurrentDraft()
        loadDraft(draft)
        return true
    }

    func discardParkedDraft(id: UUID) {
        guard scenePhase == .active, speechPhase == .idle, !isTranslating,
              let index = parkedDrafts.firstIndex(where: { $0.id == id }) else { return }
        parkedDrafts.remove(at: index)
    }

    @discardableResult
    func useOriginal(from record: TranslationRecord) -> Bool {
        guard speechPhase == .idle, !isTranslating else { return false }
        if typedReplyLanguage != nil || turnRecovery != nil || sourceText != record.sourceText || configuration.sourceLanguage != record.sourceLanguage || configuration.targetLanguage != record.targetLanguage {
            parkCurrentDraft()
        }
        loadDraft(ConversationDraft(text: record.sourceText, sourceLanguage: record.sourceLanguage,
                                    targetLanguage: record.targetLanguage, recovery: nil))
        return true
    }

    private func loadDraft(_ draft: ConversationDraft) {
        draftActionID = UUID()
        updateConfiguration { $0.sourceLanguage = draft.sourceLanguage; $0.targetLanguage = draft.targetLanguage }
        typedReplyLanguage = draft.typedReplyLanguage
        sourceText = draft.text
        sourceWasCompleted = false
        translatedText = ""
        turnRecovery = draft.recovery
        speechInputFallback = nil
        noticeMessage = nil
        errorMessage = nil
    }

    func suspend() {
        stopSpeaking()
        automaticPlaybackRoute = nil
        suspendCaptureAndTranslation()
    }

    private func suspendCaptureAndTranslation(keepPermissionRecovery: Bool = false) {
        if receivedPartial {
            if capturePreservesDirection, let activeReply = captureReply { applyReplyDirection(activeReply) }
            turnRecovery = .reviewSource
        } else if isTranslating {
            if let pending = pendingTurnConfiguration { alignDirectionForUnfinishedDraft(from: pending) }
            turnRecovery = .retryTranslation
        }
        resetModelCatalog()
        resetConnectionTest()
        cancelTranslation()
        cancelListening()
        if keepPermissionRecovery, let fallback = speechInputFallback, case .permission = fallback.reason { return }
        speechInputFallback = nil
    }

    func interruptAudio(captureNotice: String = "语音输入已中断") {
        interruptPlayback(stopOutput: true)
        interruptCapture(captureNotice)
    }

    func mediaServicesWereReset() {
        recognizer.discardCaptureAfterMediaReset()
        speechOutput.discardPlaybackAfterMediaReset()
        providerAudioPlayer.discardAfterMediaReset()
        interruptPlayback(stopOutput: false, message: "系统音频服务已重启，本段朗读已停止。点喇叭可从头重播。")
        interruptCapture("系统音频服务已重启，已停止聆听")
    }

    private func interruptCapture(_ captureNotice: String) {
        guard speechPhase != .idle else { return }
        let hasDraft = receivedPartial
        let reply = captureReply
        suspendCaptureAndTranslation()
        if let reply, !hasDraft {
            speechInputFallback = SpeechInputFallback(reason: .unavailable(captureNotice + "，未收到回复。"), reply: reply)
            return
        }
        noticeMessage = captureNotice + (hasDraft ? "。已保留最后识别到的原文，请核对后再翻译。" : "，未收到本段原文。可再说一次或用键盘输入。")
    }

    @discardableResult
    private func validateCaptureInput(after reason: AVAudioSession.RouteChangeReason? = nil) -> Bool {
        guard speechPhase == .awaitingAudio || speechPhase == .listening else { return true }
        let current = recognizer.inputRoute
        let changed = captureInputPorts.isEmpty ? reason == .oldDeviceUnavailable : current.portIDs != captureInputPorts
        guard !changed, reason != .noSuitableRouteForCategory else {
            interruptAudio(captureNotice: "收音设备已更换或不可用，已停止聆听")
            return false
        }
        if captureInputPorts.isEmpty { captureInputPorts = current.portIDs }
        if captureSourceLabel != current.sourceLabel { captureSourceLabel = current.sourceLabel }
        return true
    }

    func audioRouteChanged(_ reason: AVAudioSession.RouteChangeReason) {
        if let activeRoute = activeSpeech?.route ?? activeProviderSpeech?.route {
            guard reason == .oldDeviceUnavailable || speechOutput.outputRoute != activeRoute else { return }
            interruptPlayback(stopOutput: true, reason: .checkOutput, message: "播放设备已变更，本段已停止。确认声音输出位置后，点喇叭可从头播放。")
            return
        }
        if reason == .oldDeviceUnavailable {
            automaticPlaybackRoute = nil
            if speechPhase == .starting || speechPhase == .requestingPermission { interruptAudio() }
        }
        validateCaptureInput(after: reason)
    }

    private func cancelTranslation() {
        draftActionID = UUID()
        if isTranslating { visiblePreviewSource = nil; translatedText = "" }
        pendingTurnConfiguration = nil
        inFlightProviderPreviewSource = nil
        activeDeviceRequest = nil
        deferredDeviceResult = nil
        providerRequestID = UUID()
        translationTask?.cancel()
        translationTask = nil
        isTranslating = false
    }

    func stopSpeaking() {
        pendingPlaybackRoute = nil
        if playbackIssue != nil { playbackIssue = nil }
        endSpeech(stopOutput: true)
    }

    func stopPlayback(of turnID: UUID) {
        guard speakingTurnID == turnID else { return }
        automaticPlaybackRoute = nil
        stopSpeaking()
    }

    private func interruptPlayback(stopOutput: Bool, reason: TurnPlaybackIssue.Reason = .interrupted, message: String = "本段朗读已中断。点本段喇叭可从头重播。") {
        pendingPlaybackRoute?.canConfirm = false
        automaticPlaybackRoute = nil
        guard let turnID = speakingTurnID else { return }
        endSpeech(stopOutput: stopOutput)
        playbackIssue = TurnPlaybackIssue(turnID: turnID, reason: reason, message: message)
    }

    func stopPlaybackIfHidden(among visibleTurnIDs: [UUID]) {
        guard let turnID = speakingTurnID ?? playbackIssue?.turnID, !visibleTurnIDs.contains(turnID) else { return }
        stopSpeaking()
    }

    private func endSpeech(stopOutput: Bool) {
        let hadSystem = activeSpeech != nil
        let hadProvider = activeProviderSpeech != nil || providerSpeechTask != nil
        guard hadSystem || hadProvider else { return }
        activeSpeech = nil
        activeProviderSpeech = nil
        isSynthesizingSpeech = false
        providerSpeechTask?.cancel()
        providerSpeechTask = nil
        speakingTurn = nil
        if hadSystem {
            if stopOutput { speechOutput.stop() }
            speechOutput.releaseAudio()
        }
        if hadProvider {
            if stopOutput { providerAudioPlayer.stop() }
            providerAudioPlayer.releaseAudio()
        }
    }

    private func cancelCaptureTimeout() {
        captureTimeoutTask?.cancel()
        captureTimeoutTask = nil
    }

    private func cancelListening() {
        listeningID = UUID()
        cancelCaptureTimeout()
        cancelPauseEndTimer()
        captureAuthorized = false
        captureInputPorts.removeAll()
        captureSourceLabel = nil
        captureLocale = nil
        if inFlightProviderPreviewSource != nil { cancelTranslation() }
        previewDelayTask?.cancel()
        previewDelayTask = nil
        if devicePreviewRequest != nil { activeDeviceRequest = nil }
        previewText = ""
        visiblePreviewSource = nil
        captureReply = nil
        capturePreservesDirection = false
        audioMeter.level = 0
        caption = LiveCaption()
        receivedPartial = false
        lastPreviewStartedAt = nil
        completedPreview = nil
        livePreviewsEnabled = false
        previewInterruption = nil
        listeningTask?.cancel()
        listeningTask = nil
        finalizationTask?.cancel()
        finalizationTask = nil
        finalizationWindow = nil
        if speechPhase == .awaitingAudio || speechPhase == .listening || speechPhase == .finishing { recognizer.cancel() }
        speechPhase = .idle
    }

    static let copiedNotice = "已复制到本机剪贴板，请在 10 分钟内粘贴。"

    @discardableResult
    func copy(_ text: String, now: Date = .now, showsNotice: Bool = true,
              writeItems: @MainActor ([[String: Any]], [UIPasteboard.OptionsKey: Any]) -> Void = { UIPasteboard.general.setItems($0, options: $1) }) -> Bool {
        guard !text.isEmpty else { return false }
        writeItems([[UTType.utf8PlainText.identifier: text]], [.localOnly: true, .expirationDate: now.addingTimeInterval(600)])
        if showsNotice { noticeMessage = Self.copiedNotice }
        return true
    }

    @discardableResult
    func copyConversation(now: Date = .now,
                          writeItems: @MainActor ([[String: Any]], [UIPasteboard.OptionsKey: Any]) -> Void = { UIPasteboard.general.setItems($0, options: $1) }) -> Bool {
        let blocks = turns.map { turn in
            "[\(turn.effectiveSourceLanguage) → \(turn.targetLanguage)]\n原文：\(turn.sourceText)\n译文：\(turn.translatedText)"
        }
        guard !blocks.isEmpty else { return false }
        return copy(blocks.joined(separator: "\n\n"), now: now, showsNotice: true, writeItems: writeItems)
    }

    private func prepareAutomaticPlaybackForTurn() {
        guard speechPreferences.autoSpeak, speakingTurnID == nil else { automaticPlaybackRoute = nil; return }
        let route = speechOutput.outputRoute
        automaticPlaybackRoute = route.isIdentified ? route : nil
    }

    var canUseProviderSpeech: Bool {
        !usesSystemTranslation && !needsProviderSetup && configuration.speechURL != nil
    }

    func synthesizeAuditionSpeech(text: String, preferences: SpeechPreferences) async throws -> Data {
        guard !usesSystemTranslation, configuration.hasApprovedEndpoint else {
            throw TranslationAPIError(message: "请先在「设置」中配置并保存自选接口。")
        }
        guard let apiKey = readApprovedProviderKey() else {
            throw TranslationAPIError(message: credentialFeedback("请先为此接口保存 API Key。"))
        }
        return try await api.synthesizeSpeech(
            text: text,
            configuration: configuration,
            apiKey: apiKey,
            model: preferences.providerSpeechModel,
            voice: preferences.providerVoice,
            speed: preferences.rate.providerSpeed
        )
    }

    private func speak(_ turn: TranslationRecord, slowly: Bool = false, expectedRoute: TurnOutputRoute? = nil) {
        guard scenePhase == .active else { return }
        guard speechPhase == .idle else {
            noticeMessage = "请先停止聆听，再朗读译文。"
            return
        }
        let priorRoute = speechOutput.outputRoute
        let pending = pendingPlaybackRoute.flatMap { $0.turnID == turn.id ? $0 : nil }
        if expectedRoute == nil { automaticPlaybackRoute = nil }
        stopSpeaking()
        var preferences = speechPreferences
        if slowly { preferences.rate = .slow }
        if preferences.engine == .provider,
           !usesSystemTranslation,
           !needsProviderSetup,
           let apiKey = readApprovedProviderKey() {
            speakWithProvider(turn, preferences: preferences, apiKey: apiKey, priorRoute: priorRoute, pending: pending, expectedRoute: expectedRoute, slowly: slowly)
            return
        }
        speakWithSystem(turn, preferences: preferences, priorRoute: priorRoute, pending: pending, expectedRoute: expectedRoute, slowly: slowly)
    }

    private func speakWithProvider(
        _ turn: TranslationRecord,
        preferences: SpeechPreferences,
        apiKey: String,
        priorRoute: TurnOutputRoute,
        pending: (turnID: UUID, route: TurnOutputRoute, canConfirm: Bool)?,
        expectedRoute: TurnOutputRoute?,
        slowly: Bool
    ) {
        let route = speechOutput.outputRoute
        guard route.isIdentified else {
            playbackIssue = TurnPlaybackIssue(turnID: turn.id, reason: .unavailable, message: TurnSpeechError.unavailableOutput.localizedDescription)
            return
        }
        let added = route.newSharedDestinations(after: priorRoute)
        let holdPlayback: Bool
        if let expectedRoute { holdPlayback = route != expectedRoute || !added.isEmpty }
        else if let pending { holdPlayback = !pending.canConfirm || route != pending.route }
        else { holdPlayback = !added.isEmpty }
        if holdPlayback {
            pendingPlaybackRoute = (turn.id, route, true)
            let destination = added.isEmpty ? "播放设备已改变" : "声音输出已切换或新增：\(added.joined(separator: "、"))"
            let message = "\(destination)，本段未播放。确认允许在那里播放后，再点本段喇叭；不确定时可到控制中心查看。"
            playbackIssue = TurnPlaybackIssue(turnID: turn.id, reason: .checkOutput, message: message)
            return
        }
        let token = UUID()
        let snapshotConfiguration = configuration
        activeProviderSpeech = (token, route, slowly)
        isSynthesizingSpeech = true
        speakingTurn = turn
        providerSpeechTask = Task { [weak self, api] in
            do {
                let data = try await api.synthesizeSpeech(
                    text: turn.translatedText,
                    configuration: snapshotConfiguration,
                    apiKey: apiKey,
                    model: preferences.providerSpeechModel,
                    voice: preferences.providerVoice,
                    speed: preferences.rate.providerSpeed
                )
                guard let self, !Task.isCancelled, self.activeProviderSpeech?.token == token, self.scenePhase == .active else { return }
                self.providerSpeechTask = nil
                self.isSynthesizingSpeech = false
                try self.providerAudioPlayer.play(data: data, token: token)
            } catch is CancellationError {
                return
            } catch {
                guard let self, !Task.isCancelled, self.activeProviderSpeech?.token == token, self.scenePhase == .active else { return }
                let detail = TranslationAPIError.feedback(for: error)
                let unsupported = detail.contains("404") || detail.contains("405") || detail.contains("未提供") || detail.contains("不是音频")
                self.endSpeech(stopOutput: true)
                var fallback = preferences
                fallback.engine = .system
                self.speakWithSystem(turn, preferences: fallback, priorRoute: route, pending: nil, expectedRoute: nil, slowly: slowly)
                if self.playbackIssue == nil {
                    self.noticeMessage = unsupported
                        ? "当前接口暂不支持 AI 朗读，已改用本机声音朗读。"
                        : "AI 朗读暂时不可用，已改用本机声音朗读。"
                }
            }
        }
    }

    private func speakWithSystem(
        _ turn: TranslationRecord,
        preferences: SpeechPreferences,
        priorRoute: TurnOutputRoute,
        pending: (turnID: UUID, route: TurnOutputRoute, canConfirm: Bool)?,
        expectedRoute: TurnOutputRoute?,
        slowly: Bool
    ) {
        do {
            let utterance = try speechOutput.preparePlayback(for: turn, preferences: preferences)
            let route = speechOutput.outputRoute
            guard route.isIdentified else {
                speechOutput.releaseAudio()
                throw TurnSpeechError.unavailableOutput
            }
            let added = route.newSharedDestinations(after: priorRoute)
            let holdPlayback: Bool
            if let expectedRoute { holdPlayback = route != expectedRoute || !added.isEmpty }
            else if let pending { holdPlayback = !pending.canConfirm || route != pending.route }
            else { holdPlayback = !added.isEmpty }
            if holdPlayback {
                speechOutput.releaseAudio()
                pendingPlaybackRoute = (turn.id, route, true)
                let destination = added.isEmpty ? "播放设备已改变" : "声音输出已切换或新增：\(added.joined(separator: "、"))"
                let message = "\(destination)，本段未播放。确认允许在那里播放后，再点本段喇叭；不确定时可到控制中心查看。"
                playbackIssue = TurnPlaybackIssue(turnID: turn.id, reason: .checkOutput, message: message)
                return
            }
            activeSpeech = (utterance, route, slowly)
            speakingTurn = turn
            speechOutput.speak(utterance)
        } catch {
            let reason: TurnPlaybackIssue.Reason
            if let failure = error as? TurnSpeechError, case .missingVoice = failure { reason = .missingVoice }
            else { reason = .unavailable }
            playbackIssue = TurnPlaybackIssue(turnID: turn.id, reason: reason, message: error.localizedDescription)
        }
    }

    func toggleSpeech(_ turn: TranslationRecord) {
        guard speakingTurnID == turn.id else { speak(turn); return }
        stopPlayback(of: turn.id)
    }

    func replaySlowly(_ turn: TranslationRecord) {
        speak(turn, slowly: true)
    }

    private func scheduleTranslation(draft: String = "", pausedProvider: TranslationAPIError? = nil, configuration turnConfiguration: TranslationConfiguration? = nil) {
        cancelTranslation()
        turnRecovery = nil
        let effectiveConfiguration = turnConfiguration ?? configuration
        guard !input.content.isEmpty else { return }
        guard !input.exceedsLimit else {
            alignDirectionForUnfinishedDraft(from: effectiveConfiguration)
            turnRecovery = .shortenSource
            errorMessage = "原文超过 5,000 字，请拆分后翻译。"
            return
        }
        errorMessage = nil
        noticeMessage = nil
        if let pausedProvider {
            alignDirectionForUnfinishedDraft(from: effectiveConfiguration)
            translatedText = ""
            automaticPlaybackRoute = nil
            turnRecovery = TurnRecovery(pausedProvider.recovery)
            errorMessage = pausedProvider.message
            return
        }
        let snapshot = String(input.content)
        translatedText = draft
        if usesSystemTranslation {
            startFinalDeviceRequest(for: snapshot, configuration: effectiveConfiguration)
            return
        }
        guard let apiKey = readApprovedProviderKey() else {
            alignDirectionForUnfinishedDraft(from: effectiveConfiguration)
            turnRecovery = .retryTranslation
            translatedText = ""
            errorMessage = credentialFeedback("请先在设置中保存翻译接口并同意发送原文。")
            return
        }
        pendingTurnConfiguration = effectiveConfiguration
        isTranslating = true
        startProviderRequest(source: snapshot, apiKey: apiKey, configuration: effectiveConfiguration)
    }

    private func startProviderRequest(source: String, apiKey: String, configuration requestConfiguration: TranslationConfiguration) {
        let requestID = UUID()
        providerRequestID = requestID
        let context: [TranslationContextTurn] = requestConfiguration.usesConversationContext == true
            ? turns.suffix(3).map { TranslationContextTurn(sourceText: $0.sourceText, translatedText: $0.translatedText) }
            : []
        translationTask = Task { [weak self] in
            guard let self, !Task.isCancelled, providerRequestID == requestID else { return }
            let result: Result<TurnTranslation, Error>
            do {
                let text = try await api.translate(text: source, configuration: requestConfiguration, apiKey: apiKey, context: context) { [weak self] partial in
                    guard let self, self.providerRequestID == requestID, TranslationText.hasVisibleText(partial) else { return }
                    guard !self.keepVisibleCaption(over: partial, for: source) else { return }
                    if self.inFlightProviderPreviewSource != nil {
                        guard LiveCaption.canCarryPreview(from: source, into: self.sourceText) else { return }
                        self.visiblePreviewSource = source
                        if self.previewText != partial { self.previewText = partial }
                    } else if self.isTranslating {
                        self.visiblePreviewSource = nil
                        if self.translatedText != partial { self.translatedText = partial }
                    }
                }
                result = .success(TurnTranslation(text))
            } catch { result = .failure(error) }
            guard !Task.isCancelled, providerRequestID == requestID else { return }
            translationTask = nil
            if inFlightProviderPreviewSource != nil {
                inFlightProviderPreviewSource = nil
                switch result {
                case .success(let preview):
                    acceptPreview(preview, source: source)
                    queuePreview()
                case .failure(let error):
                    let failure = TranslationAPIError.failure(for: error)
                    // A brief hiccup only ends live captions for this turn; the confirmed turn is still sent once.
                    disablePreviews(failure.isTransient ? .finishLocally("\(failure.message) 本段暂停临时翻译，说完后照常翻译整句。") : .providerPaused(failure))
                }
                return
            }
            switch result {
            case .success(let text): complete(text, source: source, configuration: requestConfiguration)
            case .failure(let error):
                pendingTurnConfiguration = nil
                isTranslating = false
                visiblePreviewSource = nil
                translatedText = ""
                alignDirectionForUnfinishedDraft(from: requestConfiguration)
                let failure = TranslationAPIError.failure(for: error)
                turnRecovery = TurnRecovery(failure.recovery)
                if !(error is CancellationError) {
                    errorMessage = failure.message
                }
            }
        }
    }

    private func startFinalDeviceRequest(for source: String, configuration turnConfiguration: TranslationConfiguration) {
        guard let request = DeviceTranslationRequest(id: UUID(), text: source, configuration: turnConfiguration) else {
            pendingTurnConfiguration = nil
            activeDeviceRequest = nil
            isTranslating = false
            alignDirectionForUnfinishedDraft(from: turnConfiguration)
            turnRecovery = .changeLanguagePair
            errorMessage = "请选择两种不同的受支持语言，或将原文设为自动识别。"
            return
        }
        pendingTurnConfiguration = turnConfiguration
        isTranslating = true
        activeDeviceRequest = request
    }

    func finishDeviceRequest(_ request: DeviceTranslationRequest, result: Result<TurnTranslation, Error>) {
        guard activeDeviceRequest?.id == request.id else { return }
        if !isTranslating {
            activeDeviceRequest = nil
            if case .failure(let error) = result, let reason = DevicePreviewUnavailable(error: error), LiveCaption.canCarryPreview(from: request.text, into: sourceText) {
                disablePreviews(.finishLocally(reason.message))
                return
            }
            acceptPreview(try? result.get(), source: request.text)
            queuePreview()
            return
        }
        if scenePhase == .inactive {
            if deferredDeviceResult == nil { deferredDeviceResult = result }
            return
        }
        guard scenePhase == .active else { return }
        finishFinalDeviceRequest(request, result: result)
    }

    private func finishFinalDeviceRequest(_ request: DeviceTranslationRequest, result: Result<TurnTranslation, Error>) {
        deferredDeviceResult = nil
        let turnConfiguration = pendingTurnConfiguration ?? configuration
        if request.requiresInstalledPack, case .failure(let error) = result, DevicePreviewUnavailable(error: error) != nil {
            startFinalDeviceRequest(for: request.text, configuration: turnConfiguration)
            return
        }
        pendingTurnConfiguration = nil
        activeDeviceRequest = nil
        isTranslating = false
        visiblePreviewSource = nil
        switch result {
        case .success(let text): complete(text, source: request.text, configuration: turnConfiguration)
        case .failure(let error):
            translatedText = ""
            alignDirectionForUnfinishedDraft(from: turnConfiguration)
            switch DeviceTranslationFeedback(error: error) {
            case .cancelled:
                turnRecovery = .retryTranslation
                noticeMessage = "已取消本机翻译。原文已保留。"
            case .failure(let message, let recovery):
                turnRecovery = recovery
                errorMessage = message
            }
        }
    }

    private func complete(_ result: TurnTranslation, source: String, configuration: TranslationConfiguration) {
        let text = result.text
        pendingTurnConfiguration = nil
        visiblePreviewSource = nil
        let route = automaticPlaybackRoute
        automaticPlaybackRoute = nil
        isTranslating = false
        guard TranslationText.hasVisibleText(text) else {
            alignDirectionForUnfinishedDraft(from: configuration)
            translatedText = ""
            turnRecovery = .retryTranslation
            errorMessage = "未收到译文，请重试。"
            return
        }
        turnRecovery = nil
        sourceWasCompleted = true
        typedReplyLanguage = nil
        translatedText = text
        let turn = TranslationRecord(sourceLanguage: configuration.sourceLanguage, targetLanguage: configuration.targetLanguage, sourceText: source, translatedText: text, reportedSource: result.reportedSource)
        if firstTurnPair == nil { firstTurnPair = TurnLanguagePair(turn: turn) }
        turns.append(turn)
        store.save(turn)
        if let route, speechPreferences.autoSpeak, speakingTurnID == nil { speak(turn, expectedRoute: route) }
        if playbackIssue?.turnID != turn.id { report(.completed(targetLanguage: turn.targetLanguage, readAloud: speakingTurnID == turn.id)) }
    }
}
