import Foundation
import Combine
import MuralCore

enum ConversationState: Equatable {
    case idle, requestingPermission, connecting, listening, finishing, ended, failed

    var isActive: Bool {
        switch self {
        case .requestingPermission, .connecting, .listening, .finishing: true
        default: false
        }
    }

    var title: String {
        switch self {
        case .idle: "未开始"
        case .requestingPermission: "等待麦克风权限"
        case .connecting: "连接中"
        case .listening: "聆听中"
        case .finishing: "正在结束输入"
        case .ended: "已结束"
        case .failed: "会话中断"
        }
    }
}

@MainActor
final class ConversationViewModel: ObservableObject {
    let store: TranslationStore
    @Published private(set) var state: ConversationState = .idle
    @Published private(set) var displayedSessionID: UUID?
    @Published private(set) var currentSpans: [ProvisionalTranscriptSpan] = []
    @Published private(set) var records: [ConversationRecord]
    @Published private(set) var partialTranslations: [ConversationTranslationRequestID: String] = [:]
    @Published private(set) var errorMessage: String?
    @Published private(set) var noticeMessage: String?
    @Published private(set) var isTestingConnection = false
    private let transport: any RealtimeSpeechTransporting
    private let player: any ConversationSpeechPlaying
    private let scheduler: ConversationTranslationScheduler
    private let credentialReader: (TranslationKeychain.Credential) -> String?
    private let sleep: (Duration) async throws -> Void
    private var subscription: AnyCancellable?
    private var sessionID: UUID?
    private var generation = UUID()
    private var decoder: SonioxTranscriptDecoder?
    private var drainTimeout: Task<Void, Never>?
    private var translationConfiguration = TranslationConfiguration()
    private var preferences = ConversationPreferences()
    private var translationKey: String?
    private var autoSpeak = false
    private var speechQueue = ConversationSpeechQueue()
    private var speechOrder: [ConversationSegmentID] = []
    private var speakingID: ConversationSegmentID?

    var realtimeConfiguration: RealtimeSpeechConfiguration { store.realtimeConfiguration }
    var conversationPreferences: ConversationPreferences { store.conversationPreferences }
    var canPerformHistoryActions: Bool { state == .ended || state == .failed }
    var hasRealtimeKey: Bool { credentialReader(.realtimeSpeech)?.isEmpty == false }

    var pendingTranslationCount: Int {
        ConversationRecordSelection.currentSession(records, sessionID: displayedSessionID)
            .flatMap(\.translations)
            .filter { $0.status == .pending || $0.status == .translating }.count
    }
    var isSpeakingOrQueued: Bool {
        ConversationRecordSelection.currentSession(records, sessionID: displayedSessionID)
            .contains { $0.playbackStatus == .queued || $0.playbackStatus == .speaking }
    }

    init(store: TranslationStore, api: (any TranslationAPIProviding)? = nil, transport: (any RealtimeSpeechTransporting)? = nil, player: (any ConversationSpeechPlaying)? = nil, credentialReader: @escaping (TranslationKeychain.Credential) -> String? = { TranslationKeychain.read(credential: $0) }, sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.store = store
        self.records = store.conversationRecords
        self.state = store.conversationRecords.isEmpty ? .idle : .ended
        self.scheduler = ConversationTranslationScheduler(api: api ?? TranslationAPIClient())
        self.transport = transport ?? RealtimeSpeechTransport()
        self.player = player ?? ConversationSpeechPlayer()
        self.credentialReader = credentialReader
        self.sleep = sleep
        subscription = store.$conversationRecords.sink { [weak self] records in
            guard let self else { return }
            let retained = Set(records.map(\.id))
            let removed = self.records.contains { !retained.contains($0.id) }
            self.records = records
            self.partialTranslations = self.partialTranslations.filter { retained.contains($0.key.segmentID) }
            self.speechOrder.removeAll { !retained.contains($0) }
            self.speechQueue.retain(segmentIDs: retained)
            if let id = self.speakingID, !retained.contains(id) {
                self.speakingID = nil
                self.player.stop()
            }
            if removed {
                let token = self.generation
                // @Published emits before the store assignment; advance after it commits.
                Task { @MainActor [weak self] in
                    guard let self, self.generation == token else { return }
                    self.advanceSpeechOrder()
                }
            }
        }
    }

    func start() async {
        guard !state.isActive else { return }
        invalidateWork()
        guard store.configuration.isValid, store.realtimeConfiguration.isValid, store.conversationPreferences.isValid,
              let key = cleanedCredential(.translation), let realtimeKey = cleanedCredential(.realtimeSpeech) else {
            state = .failed
            errorMessage = "请先配置翻译接口与实时语音接口的地址、模型和各自的 Key，并选择两到三种接收语言。"
            return
        }
        let id = UUID(), token = generation
        sessionID = id
        displayedSessionID = id
        decoder = SonioxTranscriptDecoder(sessionID: id)
        preferences = store.conversationPreferences
        translationConfiguration = store.configuration
        translationKey = key
        autoSpeak = preferences.playbackLanguage != nil
        state = .requestingPermission
        errorMessage = nil
        installTranslationCallback(token: token)
        transport.onEvent = { [weak self] id, event in
            guard let self, self.generation == token, self.sessionID == id, self.state.isActive else { return }
            self.handle(event, id: id)
        }
        installPlaybackCallback(token: token)
        do {
            try await transport.start(sessionID: id, configuration: store.realtimeConfiguration, apiKey: realtimeKey, languageHints: preferences.distinctReceiverLanguages)
        } catch {
            guard generation == token, sessionID == id, state.isActive else { return }
            interrupt(reason: "实时语音启动失败，请检查权限、接口、模型、Key 和网络。")
        }
    }

    func stop() async {
        guard state.isActive, state != .finishing else { return }
        guard state == .listening, let id = sessionID else {
            interrupt(reason: "启动已取消。")
            return
        }
        state = .finishing
        autoSpeak = false
        stopSpeech()
        let token = generation
        // This deadline includes sending outstanding PCM, not just the provider's reply.
        drainTimeout = Task { [weak self, sleep] in
            do { try await sleep(.seconds(5)) } catch { return }
            guard let self, self.generation == token, self.sessionID == id, self.state == .finishing else { return }
            self.endInput(notice: "等待语音服务结束超时；已确认的原文和译文仍保留。")
        }
        do { try await transport.finishInput(sessionID: id) } catch {
            guard generation == token, sessionID == id, state == .finishing else { return }
            interrupt(reason: "结束语音输入失败，已确认内容仍保留。")
        }
    }

    func interrupt(reason: String) {
        let hadWork = state.isActive || translationKey != nil || speakingID != nil
        invalidateWork()
        if hadWork { state = .failed; errorMessage = reason }
    }

    func retry(id: ConversationSegmentID, target: ConversationLanguage) {
        guard canPerformHistoryActions, let record = retainedRecord(id),
              let translation = record.translations.first(where: { $0.targetLanguage == target }),
              [.failed, .cancelled, .manualRequired].contains(translation.status),
              store.configuration.isValid, let key = cleanedCredential(.translation) else { return }
        installTranslationCallback(token: generation)
        if !scheduler.retry(segment: record.segment, target: target, configuration: store.configuration, apiKey: key) {
            errorMessage = "翻译队列已满，请稍后重试。"
        }
    }

    func speak(id: ConversationSegmentID, target: ConversationLanguage) {
        guard canPerformHistoryActions, let record = retainedRecord(id),
              let result = record.translations.first(where: { $0.targetLanguage == target && $0.status == .completed }),
              let text = result.text else { return }
        stopSpeech()
        installPlaybackCallback(token: generation)
        let voice = store.conversationPreferences.voices[target.rawValue] ?? ConversationVoiceSettings()
        let item = ConversationSpeechItem(segmentID: id, targetLanguage: target, text: text, voiceIdentifier: voice.voiceIdentifier, rate: voice.rate)
        guard speechQueue.enqueue(item) else { errorMessage = "译文过长，无法排入朗读队列。"; return }
        setPlayback(id, .queued)
        playNext(audioMode: .standalonePlayback)
    }

    func renameSpeaker(id: ConversationSegmentID, name: String) {
        guard let record = retainedRecord(id), let speaker = record.segment.speakerID else { return }
        store.renameConversationSpeaker(sessionID: id.sessionID, speakerID: speaker, name: name)
    }

    func deleteRecord(id: ConversationSegmentID) { store.deleteConversationRecord(id: id) }
    func deleteAllRecords() { stopSpeech(); store.deleteAllConversationRecords() }
    func stopSpeaking() { stopSpeech() }

    func updateRealtimeConfiguration(_ change: (inout RealtimeSpeechConfiguration) -> Void) {
        interrupt(reason: "实时语音设置已更改，请重新开始。")
        var configuration = store.realtimeConfiguration
        change(&configuration)
        store.realtimeConfiguration = configuration
        objectWillChange.send()
    }

    func updateConversationPreferences(_ change: (inout ConversationPreferences) -> Void) {
        interrupt(reason: "对话设置已更改，请重新开始。")
        var preferences = store.conversationPreferences
        change(&preferences)
        store.conversationPreferences = preferences
        objectWillChange.send()
    }

    func saveRealtimeKey(_ value: String) throws {
        interrupt(reason: "实时语音 Key 已更改，请重新开始。")
        try TranslationKeychain.save(value, credential: .realtimeSpeech)
        objectWillChange.send()
    }

    func removeRealtimeKey() throws {
        interrupt(reason: "实时语音 Key 已删除。")
        try TranslationKeychain.remove(credential: .realtimeSpeech)
        objectWillChange.send()
    }

    func testRealtimeConnection() {
        guard !isTestingConnection else { return }
        guard store.realtimeConfiguration.isValid,
              let key = cleanedCredential(.realtimeSpeech) else {
            errorMessage = "请先配置有效的实时语音接口、模型和 Key。"
            return
        }
        isTestingConnection = true
        errorMessage = nil
        noticeMessage = nil
        let configuration = store.realtimeConfiguration
        let languages = store.conversationPreferences.distinctReceiverLanguages
        Task { [weak self, transport] in
            do {
                try await transport.testConnection(configuration: configuration, apiKey: key, languageHints: languages)
                guard let self else { return }
                isTestingConnection = false
                noticeMessage = "已完成实时语音握手并发送配置；服务端鉴权和收音仍需实际开始会话确认。"
            } catch is CancellationError {
                self?.isTestingConnection = false
            } catch {
                guard let self else { return }
                isTestingConnection = false
                errorMessage = error.localizedDescription
            }
        }
    }

    private func cleanedCredential(_ credential: TranslationKeychain.Credential) -> String? {
        guard let value = credentialReader(credential)?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private func handle(_ event: RealtimeSpeechEvent, id: UUID) {
        switch event {
        case .requestingPermission: if state != .finishing { state = .requestingPermission }
        case .connecting: if state != .finishing { state = .connecting }
        case .capturing: if state != .finishing { state = .listening }
        case .message(let data):
            do {
                guard var decoder else { return }
                let update = try decoder.consume(message: data)
                self.decoder = decoder
                currentSpans = update.currentSpans
                for segment in update.segments { commit(segment) }
                if update.finished { endInput() }
            } catch { interrupt(reason: "实时语音返回错误或数据超限，已确认内容仍保留。") }
        case .interrupted(let reason): interrupt(reason: reason)
        case .closed: interrupt(reason: "实时语音连接已关闭。")
        }
    }

    private func commit(_ segment: TranscriptSegment) {
        guard !records.contains(where: { $0.id == segment.id }) else { return }
        let targets = preferences.targets(for: segment.languageCode)
        let priorName = records.first(where: { $0.id.sessionID == segment.id.sessionID && $0.segment.speakerID == segment.speakerID })?.speakerName
        store.saveConversationRecord(ConversationRecord(segment: segment, translations: targets.map { ConversationTranslation(targetLanguage: $0) }, speakerName: priorName))
        if autoSpeak { speechOrder.append(segment.id) }
        if !targets.isEmpty, let translationKey,
           !scheduler.enqueue(segment: segment, targets: targets, configuration: translationConfiguration, apiKey: translationKey) {
            for target in targets { apply(segment.id, update: ConversationTranslationUpdate(targetLanguage: target, status: .manualRequired)) }
        }
        advanceSpeechOrder()
    }

    private func installTranslationCallback(token: UUID) {
        scheduler.onUpdate = { [weak self] id, update in
            guard let self, self.generation == token else { return }
            self.apply(id, update: update)
        }
    }

    private func apply(_ id: ConversationSegmentID, update: ConversationTranslationUpdate) {
        guard var record = retainedRecord(id), let index = record.translations.firstIndex(where: { $0.targetLanguage == update.targetLanguage }) else { return }
        let request = ConversationTranslationRequestID(segmentID: id, target: update.targetLanguage)
        if let partial = update.partialText { partialTranslations[request] = partial; return }
        partialTranslations.removeValue(forKey: request)
        record.translations[index] = ConversationTranslation(targetLanguage: update.targetLanguage, status: update.status, text: update.text, errorMessage: update.errorMessage)
        store.updateConversationRecord(record)
        advanceSpeechOrder()
    }

    private func advanceSpeechOrder() {
        guard autoSpeak, state == .listening, let language = preferences.playbackLanguage else { return }
        while let id = speechOrder.first {
            guard let record = retainedRecord(id) else { speechOrder.removeFirst(); continue }
            let translation = record.translations.first { $0.targetLanguage == language }
            if translation?.status == .pending || translation?.status == .translating { break }
            speechOrder.removeFirst()
            guard translation?.status == .completed, let text = translation?.text else { continue }
            let voice = preferences.voices[language.rawValue] ?? ConversationVoiceSettings()
            if speechQueue.enqueue(ConversationSpeechItem(segmentID: id, targetLanguage: language, text: text, voiceIdentifier: voice.voiceIdentifier, rate: voice.rate)) {
                setPlayback(id, .queued)
            }
        }
        playNext(audioMode: .sharedCapture)
    }

    private func installPlaybackCallback(token: UUID) {
        player.onCompletion = { [weak self] id, success in
            guard let self, self.generation == token, self.speakingID == id else { return }
            self.speakingID = nil
            self.speechQueue.complete(id: id)
            self.setPlayback(id, success ? .spoken : .cancelled)
            if self.autoSpeak && self.state == .listening { self.playNext(audioMode: .sharedCapture) }
        }
    }

    private func playNext(audioMode: ConversationAudioMode) {
        while let item = speechQueue.next() {
            guard retainedRecord(item.segmentID) != nil else { speechQueue.complete(id: item.segmentID); continue }
            speakingID = item.segmentID
            setPlayback(item.segmentID, .speaking)
            do { try player.play(item, audioMode: audioMode); return } catch {
                speakingID = nil
                speechQueue.complete(id: item.segmentID)
                setPlayback(item.segmentID, .notSpoken)
                errorMessage = "无法朗读译文，请检查系统声音和音频输出。"
            }
        }
    }

    private func stopSpeech() {
        speakingID = nil
        speechOrder.removeAll()
        speechQueue.cancelAll()
        player.stop()
        for var record in records where record.playbackStatus == .queued || record.playbackStatus == .speaking {
            record.playbackStatus = .cancelled
            store.updateConversationRecord(record)
        }
    }

    private func endInput(notice: String? = nil) {
        drainTimeout?.cancel(); drainTimeout = nil
        autoSpeak = false
        stopSpeech()
        if let sessionID { transport.cancel(sessionID: sessionID) }
        decoder = nil
        currentSpans = []
        state = .ended
        if let notice { errorMessage = notice }
    }

    private func invalidateWork() {
        autoSpeak = false
        // Publish cancellation to the old generation before invalidating its callback.
        scheduler.cancelAll()
        generation = UUID()
        drainTimeout?.cancel(); drainTimeout = nil
        stopSpeech()
        if let sessionID { transport.cancel(sessionID: sessionID) }
        sessionID = nil
        displayedSessionID = nil
        decoder = nil
        translationKey = nil
        partialTranslations = [:]
        currentSpans = []
    }

    private func retainedRecord(_ id: ConversationSegmentID) -> ConversationRecord? {
        store.conversationRecords.first { $0.id == id }
    }

    private func setPlayback(_ id: ConversationSegmentID, _ status: ConversationPlaybackStatus) {
        guard var record = retainedRecord(id) else { return }
        record.playbackStatus = status
        store.updateConversationRecord(record)
    }
}
