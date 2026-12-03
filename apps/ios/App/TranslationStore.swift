import Foundation
import CoreFoundation
import Combine
import MuralCore

struct HistoryTextCopy: Identifiable {
    enum Kind { case history, favorites, recoveredHistory, legacyConversations(partial: Bool) }
    let id = UUID()
    let kind: Kind
    let summary: String
    let entries: [String]

    var data: Data {
        let sections = switch kind {
        case .history, .favorites: entries
        case .recoveredHistory, .legacyConversations: [summary] + entries
        }
        return Data(sections.joined(separator: "\n\n").appending("\n").utf8)
    }
    var filename: String {
        switch kind {
        case .history: "Mural-history.txt"
        case .favorites: "Mural-favorites.txt"
        case .recoveredHistory: "Mural-history-recovered.txt"
        case .legacyConversations(let partial): partial ? "Mural-legacy-conversations-partial.txt" : "Mural-legacy-conversations.txt"
        }
    }
}

enum HistoryIssue: Equatable {
    case unreadable, conflictingIDs, notSaved, notDeleted

    var offersRecovery: Bool { self == .unreadable || self == .conflictingIDs }

    var message: String {
        switch self {
        case .unreadable: return "暂时无法读取历史。原数据未被覆盖。请解锁设备后重试。"
        case .conflictingIDs: return "部分历史记录共用同一编号。为避免误删收藏，已暂停保存和编辑。原记录未被修改，可先导出文本副本。"
        case .notSaved: return "历史更改未保存。请检查设备存储空间后重试。"
        case .notDeleted: return "清空失败，原记录仍然保留。请解锁设备或检查存储空间后重试。"
        }
    }
}

enum TurnHistoryIssue: Equatable, Sendable {
    case unreadable, writeFailed, outsideRetention, fullOfFavorites, pendingFavorites

    var message: String {
        switch self {
        case .unreadable: "本段未存入历史。请到历史页查看原因和恢复方式。"
        case .writeFailed: "本段未存入历史。请检查可用存储空间后重试。"
        case .outsideRetention: "本段未存入历史：剩余位置已用于更新的记录。可先从历史删除一条，再回来重试。"
        case .fullOfFavorites: "历史中的 \(TranslationHistoryFile.limit) 条都是收藏，本段仅留在会话中。请先从历史删除一条，或取消一条较早记录的收藏，再回来重试。"
        case .pendingFavorites: "历史已满，未收藏的记录都在等待重试收藏，本段仅留在会话中。请先到历史页处理收藏提示或腾出位置，再回来重试保存本段。"
        }
    }
}

enum TurnHistoryStatus: Equatable, Sendable {
    case saved(TranslationRecord), sessionOnly, unconfirmed, notSaved(TurnHistoryIssue)
}

enum HistoryEraseScope: Equatable {
    case readable([TranslationRecord]), unreadable

    var warning: String {
        switch self {
        case .readable(let records):
            "列表中有 \(records.count) 条记录，其中 \(records.filter(\.isFavorite).count) 条已收藏。全部翻译历史将从本机永久删除，无法撤销。"
        case .unreadable:
            "无法核实历史条数。无法读取的记录和收藏也会永久删除。要先尝试导出，请取消并打开「设置 → 隐私与数据」。"
        }
    }
}

enum HistoryRowEdit: Equatable, Sendable {
    case setFavorite(Bool), delete

    var failureMessage: String {
        switch self {
        case .setFavorite(true): "未能收藏这条记录。本次使用期间，历史满额或清理未收藏记录时会暂时保留它。"
        case .setFavorite(false): "未能取消这条记录的收藏。"
        case .delete: "这条记录尚未删除。"
        }
    }

    var retryTitle: String {
        switch self {
        case .setFavorite(true): "重试收藏"
        case .setFavorite(false): "重试取消收藏"
        case .delete: "重试删除本条"
        }
    }

    func isNeeded(for record: TranslationRecord) -> Bool {
        switch self {
        case .setFavorite(let desired): record.isFavorite != desired
        case .delete: true
        }
    }
}

enum LegacyConversationArchive: String, CaseIterable {
    case twoPerson = "translation.two-person-turns.v1"
    case multiSpeaker = "translation.conversation-records.v1"

    var title: String { self == .twoPerson ? "双人对话" : "多人对话" }
}

@MainActor
final class TranslationStore: ObservableObject {
    @Published var configuration: TranslationConfiguration { didSet { persist(configuration, key: configurationKey) } }
    @Published var speechPreferences: SpeechPreferences { didSet { persist(speechPreferences, key: speechPreferencesKey) } }
    @Published private(set) var records: [TranslationRecord] = []
    private(set) var historyRevision: UInt64 = 0
    private var recordsByID: [UUID: TranslationRecord] = [:]
    private(set) var favoriteCount: Int = 0
    private(set) var quickFavorites: [TranslationRecord] = []
    private(set) var availableDirections: [String] = []
    @Published private(set) var historyIssue: HistoryIssue?
    @Published private(set) var failedHistoryEdits: [UUID: HistoryRowEdit] = [:]
    @Published private(set) var unsavedTurns: [UUID: TurnHistoryIssue] = [:]
    @Published private(set) var twoPersonTurns: [TranslationTurn] = []
    @Published var realtimeConfiguration: RealtimeSpeechConfiguration { didSet { persist(realtimeConfiguration, key: realtimeConfigurationKey) } }
    @Published var conversationPreferences: ConversationPreferences { didSet { persist(conversationPreferences, key: conversationPreferencesKey) } }
    @Published private(set) var conversationRecords: [ConversationRecord] = []
    @Published private(set) var unreadableLegacyArchives: Set<LegacyConversationArchive> = []

    var legacyConversationWarning: String? {
        let missing = LegacyConversationArchive.allCases.filter { unreadableLegacyArchives.contains($0) }
        guard !missing.isEmpty else { return nil }
        return "未能读取：\(missing.map(\.title).joined(separator: "、"))。原档案未被修改。"
    }

    private let defaults: UserDefaults
    static let historyPreferenceKey = "translation.keep-history"
    static let historyPreferenceReviewMessage = "无法确认上次的历史设置，已暂停保存新译文。已有历史和收藏仍保留。"
    @Published private(set) var needsHistoryPreferenceReview: Bool
    @Published var keepsHistory: Bool {
        didSet {
            defaults.set(keepsHistory, forKey: Self.historyPreferenceKey)
            needsHistoryPreferenceReview = false
            if !keepsHistory { forgetUnsavedTurns() }
        }
    }
    private let historyFile: TranslationHistoryFile
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var loadedHistory = false
    private let configurationKey = "translation.configuration.v1"
    private let speechPreferencesKey = "translation.speech-preferences.v1"
    private let twoPersonPreferencesKey = "translation.two-person-preferences.v1"
    private let realtimeConfigurationKey = "translation.realtime-configuration.v1"
    private let conversationPreferencesKey = "translation.conversation-preferences.v1"
    @Published var twoPersonPreferences: TwoPersonPreferences { didSet { persist(twoPersonPreferences, key: twoPersonPreferencesKey) } }

    convenience init() {
        self.init(defaults: .standard, historyDirectory: URL.applicationSupportDirectory.appendingPathComponent("TranslationHistory", isDirectory: true))
    }

    init(defaults: UserDefaults, historyDirectory: URL) {
        self.defaults = defaults
        historyFile = TranslationHistoryFile(directory: historyDirectory)
        if let stored = defaults.object(forKey: Self.historyPreferenceKey) {
            if let flag = stored as? NSNumber, CFGetTypeID(flag) == CFBooleanGetTypeID() {
                keepsHistory = flag.boolValue
                needsHistoryPreferenceReview = false
            } else {
                keepsHistory = false
                needsHistoryPreferenceReview = true
            }
        } else {
            keepsHistory = true
            needsHistoryPreferenceReview = false
        }
        if let data = defaults.data(forKey: configurationKey), let value = try? JSONDecoder().decode(TranslationConfiguration.self, from: data) {
            configuration = value.migratingLegacyProxy
        } else { configuration = TranslationConfiguration() }
        if let data = defaults.data(forKey: speechPreferencesKey), let value = try? JSONDecoder().decode(SpeechPreferences.self, from: data) {
            speechPreferences = value
        } else { speechPreferences = SpeechPreferences() }
        if let data = defaults.data(forKey: twoPersonPreferencesKey), let value = try? JSONDecoder().decode(TwoPersonPreferences.self, from: data) {
            twoPersonPreferences = value
        } else { twoPersonPreferences = TwoPersonPreferences() }
        if let data = defaults.data(forKey: realtimeConfigurationKey), let value = try? JSONDecoder().decode(RealtimeSpeechConfiguration.self, from: data) {
            realtimeConfiguration = value
        } else { realtimeConfiguration = RealtimeSpeechConfiguration() }
        if let data = defaults.data(forKey: conversationPreferencesKey), let value = try? JSONDecoder().decode(ConversationPreferences.self, from: data) {
            conversationPreferences = value
        } else { conversationPreferences = ConversationPreferences() }
        reloadLegacyConversations()
        reloadHistory()
    }

    func reloadLegacyConversations() {
        _ = refreshLegacyArchives()
    }

    private func refreshLegacyArchives() -> (turns: [TranslationTurn], conversations: [ConversationRecord]) {
        let turns = loadLegacy(TranslationTurn.self, from: .twoPerson)
        let conversations = loadLegacy(ConversationRecord.self, from: .multiSpeaker)
        var unreadable = Set<LegacyConversationArchive>()
        if turns == nil { unreadable.insert(.twoPerson) }
        if conversations == nil { unreadable.insert(.multiSpeaker) }
        unreadableLegacyArchives = unreadable
        twoPersonTurns = turns ?? []
        var seen = Set<ConversationSegmentID>()
        conversationRecords = (conversations ?? []).filter { seen.insert($0.id).inserted }.prefix(200).map { record in
            var restored = record
            restored.translations = record.translations.map { translation in
                guard translation.status == .pending || translation.status == .translating else { return translation }
                return ConversationTranslation(targetLanguage: translation.targetLanguage, status: .cancelled)
            }
            if restored.playbackStatus == .queued || restored.playbackStatus == .speaking { restored.playbackStatus = .cancelled }
            return restored
        }
        return (turns ?? [], conversations ?? [])
    }

    private func loadLegacy<Element: Decodable>(_ type: Element.Type, from archive: LegacyConversationArchive) -> [Element]? {
        guard let stored = defaults.object(forKey: archive.rawValue) else { return [] }
        guard let data = stored as? Data else { return nil }
        return try? decoder.decode([Element].self, from: data)
    }

    func reloadHistory() {
        do {
            publishHistory(try historyFile.load(defaults: defaults))
            loadedHistory = true
            historyIssue = nil
            if !unsavedTurns.isEmpty {
                let saved = Set(records.map(\.id))
                unsavedTurns = unsavedTurns.filter { !saved.contains($0.key) }
            }
        } catch {
            loadedHistory = false
            historyIssue = error is TranslationHistoryFile.IntegrityError ? .conflictingIDs : .unreadable
        }
    }

    private func publishHistory(_ updated: [TranslationRecord]) {
        records = updated
        historyRevision &+= 1
        var indexed: [UUID: TranslationRecord] = [:]
        indexed.reserveCapacity(updated.count)
        var favorites = 0
        var topFavorites: [TranslationRecord] = []
        topFavorites.reserveCapacity(6)
        var seenDirections = Set<String>()
        var directions: [String] = []
        for record in updated {
            indexed[record.id] = record
            if record.isFavorite {
                favorites += 1
                if topFavorites.count < 6 { topFavorites.append(record) }
            }
            let pair = "\(record.effectiveSourceLanguage) → \(record.targetLanguage)"
            if seenDirections.insert(pair).inserted { directions.append(pair) }
        }
        recordsByID = indexed
        favoriteCount = favorites
        quickFavorites = topFavorites
        availableDirections = directions
        if !failedHistoryEdits.isEmpty {
            failedHistoryEdits = failedHistoryEdits.filter { id, edit in
                indexed[id].map { edit.isNeeded(for: $0) } ?? false
            }
        }
    }

    func historyStatus(for id: UUID) -> TurnHistoryStatus {
        if let issue = unsavedTurns[id] { return .notSaved(issue) }
        guard loadedHistory else { return .unconfirmed }
        guard let record = recordsByID[id] else { return .sessionOnly }
        return .saved(record)
    }

    func readableHistoryCopy() throws -> HistoryTextCopy {
        guard loadedHistory, !records.isEmpty else { throw CocoaError(.fileReadUnknown) }
        return HistoryTextCopy(kind: .history, summary: "全部翻译历史 · \(records.count) 条。包含原文、译文、语言方向、时间和收藏标记。", entries: records.map(historyEntry))
    }

    var exportableFavorites: [TranslationRecord] {
        guard loadedHistory else { return [] }
        return records.filter { $0.isFavorite && failedHistoryEdits[$0.id] == nil }
    }

    func favoritePhrasebookCopy() throws -> HistoryTextCopy {
        let entries = exportableFavorites.map { record in
            "\(record.effectiveSourceLanguage) → \(record.targetLanguage)\n原文：\(record.sourceText)\n译文：\(record.translatedText)"
        }
        guard !entries.isEmpty else { throw CocoaError(.fileReadUnknown) }
        return HistoryTextCopy(kind: .favorites, summary: "收藏短语 · \(entries.count) 条。仅包含以下短语的语言方向、原文和译文。", entries: entries)
    }

    var removableUnstarredIDs: Set<UUID> {
        guard loadedHistory else { return [] }
        return Set(records.filter { canRemoveUnstarred($0) }.map(\.id))
    }

    private func canRemoveUnstarred(_ record: TranslationRecord) -> Bool {
        !record.isFavorite && failedHistoryEdits[record.id] != .setFavorite(true)
    }

    func deleteUnstarred(confirmedIDs: Set<UUID>) -> Int? {
        reloadHistory()
        guard loadedHistory else { return nil }
        let removing = removableUnstarredIDs.intersection(confirmedIDs)
        guard !removing.isEmpty else { return 0 }
        return commitHistory(records.filter { !removing.contains($0.id) }) ? removing.count : nil
    }

    func recoveredHistoryCopy() throws -> HistoryTextCopy {
        let recovery = try historyFile.recovery(defaults: defaults)
        guard !recovery.records.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        let summary = "历史恢复副本（不是完整备份）\n按原顺序检查前 \(TranslationHistoryFile.limit) 条：可读取 \(recovery.records.count) 条，跳过 \(recovery.skipped) 条无法解析的记录。"
        return HistoryTextCopy(kind: .recoveredHistory, summary: summary, entries: recovery.records.map(historyEntry))
    }

    private func historyEntry(_ record: TranslationRecord) -> String {
        let favorite = record.isFavorite ? " · 已收藏" : ""
        return "\(record.createdAt.formatted(date: .abbreviated, time: .shortened))\(favorite)\n\(record.effectiveSourceLanguage) → \(record.targetLanguage)\n原文：\(record.sourceText)\n译文：\(record.translatedText)"
    }

    func readableLegacyConversationCopy() throws -> HistoryTextCopy {
        let archives = refreshLegacyArchives()
        var entries = archives.turns.map { turn in
            (turn.createdAt, "\(turn.createdAt.formatted(date: .abbreviated, time: .shortened))\n\(turn.speaker == .a ? "说话人 A" : "说话人 B") · \(turn.sourceLanguage) → \(turn.targetLanguage)\n原文：\(turn.sourceText)\n译文：\(turn.translatedText)")
        }
        entries += archives.conversations.map { record in
            let speaker = record.speakerName ?? "说话人 \(record.segment.speakerID ?? "未知")"
            let language = record.segment.languageCode.flatMap(ConversationLanguage.init(serviceCode:))?.title
                ?? record.segment.languageCode
                ?? "未知语言"
            var lines = [
                record.createdAt.formatted(date: .abbreviated, time: .shortened),
                "\(speaker) · \(language)",
                "原文：\(record.segment.text)"
            ]
            for translation in record.translations {
                if translation.status == .completed, let text = translation.text {
                    lines.append("译文（\(translation.targetLanguage.title)）：\(text)")
                } else {
                    lines.append("译文（\(translation.targetLanguage.title)）：未完成")
                }
            }
            return (record.createdAt, lines.joined(separator: "\n"))
        }
        guard !entries.isEmpty else { throw CocoaError(.fileReadUnknown) }
        entries.sort { $0.0 > $1.0 }
        let warning = legacyConversationWarning.map { "部分导出，仅包含可读取的旧版对话。\($0)\n" } ?? ""
        let summary = "\(warning)旧版对话文本 · \(entries.count) 条。按日期从新到旧排列，同编号的记录分别保留。"
        return HistoryTextCopy(kind: .legacyConversations(partial: !unreadableLegacyArchives.isEmpty), summary: summary, entries: entries.map { $0.1 })
    }

    @discardableResult func save(_ record: TranslationRecord) -> Bool {
        guard keepsHistory else { return true }
        if !loadedHistory && historyIssue == .notSaved { reloadHistory() }
        guard loadedHistory else { unsavedTurns[record.id] = .unreadable; return false }
        guard !records.contains(where: { $0.id == record.id }) else { return true }
        return insertTurn(record, at: 0)
    }

    func retrySaving(_ record: TranslationRecord) {
        guard keepsHistory, unsavedTurns[record.id] != nil else { return }
        reloadHistory()
        guard loadedHistory else { unsavedTurns[record.id] = .unreadable; return }
        guard unsavedTurns[record.id] != nil else { return }
        let position = records.firstIndex { $0.createdAt <= record.createdAt } ?? records.endIndex
        insertTurn(record, at: position)
    }

    @discardableResult private func insertTurn(_ record: TranslationRecord, at position: Int) -> Bool {
        var updated = records
        if updated.count == TranslationHistoryFile.limit {
            guard let oldestUnstarred = updated.lastIndex(where: { canRemoveUnstarred($0) }) else {
                unsavedTurns[record.id] = updated.allSatisfy(\.isFavorite) ? .fullOfFavorites : .pendingFavorites
                return false
            }
            guard position <= oldestUnstarred else {
                unsavedTurns[record.id] = .outsideRetention
                return false
            }
            updated.remove(at: oldestUnstarred)
        }
        updated.insert(record, at: position)
        guard commitHistory(updated) else { unsavedTurns[record.id] = .writeFailed; return false }
        unsavedTurns.removeValue(forKey: record.id)
        return true
    }

    func forgetUnsavedTurns() {
        if !unsavedTurns.isEmpty { unsavedTurns.removeAll() }
    }

    func toggleFavorite(_ record: TranslationRecord) {
        applyHistoryEdit(.setFavorite(!record.isFavorite), to: record.id)
    }

    func delete(_ record: TranslationRecord) { applyHistoryEdit(.delete, to: record.id) }

    func retryHistoryEdit(_ edit: HistoryRowEdit, for id: UUID) {
        guard failedHistoryEdits[id] == edit else { return }
        reloadHistory()
        guard loadedHistory, failedHistoryEdits[id] == edit else { return }
        applyHistoryEdit(edit, to: id)
    }

    func dismissHistoryEdit(for id: UUID) {
        if failedHistoryEdits[id] != nil { failedHistoryEdits.removeValue(forKey: id) }
    }

    private func applyHistoryEdit(_ edit: HistoryRowEdit, to id: UUID) {
        if !loadedHistory { reloadHistory() }
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        guard loadedHistory else { failedHistoryEdits[id] = edit; return }
        guard edit.isNeeded(for: records[index]) else { dismissHistoryEdit(for: id); return }
        var next = records
        switch edit {
        case .setFavorite(let desired): next[index].isFavorite = desired
        case .delete: next.remove(at: index)
        }
        if commitHistory(next) { dismissHistoryEdit(for: id) }
        else { failedHistoryEdits[id] = edit }
    }

    var historyEraseScope: HistoryEraseScope { loadedHistory ? .readable(records) : .unreadable }

    enum EraseResult { case erased, needsReview, failed }

    func deleteAll(ifUnchangedFrom confirmed: HistoryEraseScope) -> EraseResult {
        reloadHistory()
        guard historyEraseScope == confirmed else { return .needsReview }
        deleteAll()
        return historyIssue == nil ? .erased : .failed
    }

    func deleteAll() {
        do {
            try historyFile.erase(defaults: defaults)
            publishHistory([])
            loadedHistory = true
            historyIssue = nil
            forgetUnsavedTurns()
        } catch {
            loadedHistory = false
            historyIssue = .notDeleted
        }
    }

    @discardableResult private func commitHistory(_ next: [TranslationRecord]) -> Bool {
        guard loadedHistory else { return false }
        do {
            try historyFile.replace(with: next)
            publishHistory(next)
            historyIssue = nil
            return true
        } catch {
            loadedHistory = false
            historyIssue = .notSaved
            return false
        }
    }

    func saveTwoPersonTurn(_ turn: TranslationTurn) {
        guard !unreadableLegacyArchives.contains(.twoPerson) else { return }
        twoPersonTurns.insert(turn, at: 0)
        twoPersonTurns = Array(twoPersonTurns.prefix(200))
        persist(twoPersonTurns, key: LegacyConversationArchive.twoPerson.rawValue)
    }

    func deleteAllTwoPersonTurns() {
        defaults.removeObject(forKey: LegacyConversationArchive.twoPerson.rawValue)
        twoPersonTurns = []
        unreadableLegacyArchives.remove(.twoPerson)
    }

    func saveConversationRecord(_ record: ConversationRecord) {
        guard !unreadableLegacyArchives.contains(.multiSpeaker), !conversationRecords.contains(where: { $0.id == record.id }) else { return }
        conversationRecords.insert(record, at: 0)
        conversationRecords = Array(conversationRecords.prefix(200))
        persist(conversationRecords, key: LegacyConversationArchive.multiSpeaker.rawValue)
    }

    func updateConversationRecord(_ record: ConversationRecord) {
        guard let index = conversationRecords.firstIndex(where: { $0.id == record.id }) else { return }
        conversationRecords[index] = record
        persist(conversationRecords, key: LegacyConversationArchive.multiSpeaker.rawValue)
    }

    func renameConversationSpeaker(sessionID: UUID, speakerID: String, name: String) {
        guard !unreadableLegacyArchives.contains(.multiSpeaker) else { return }
        let cleaned = String(name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        for index in conversationRecords.indices where conversationRecords[index].id.sessionID == sessionID && conversationRecords[index].segment.speakerID == speakerID {
            conversationRecords[index].speakerName = cleaned.isEmpty ? nil : cleaned
        }
        persist(conversationRecords, key: LegacyConversationArchive.multiSpeaker.rawValue)
    }

    func deleteConversationRecord(id: ConversationSegmentID) {
        guard let index = conversationRecords.firstIndex(where: { $0.id == id }) else { return }
        conversationRecords.remove(at: index)
        persist(conversationRecords, key: LegacyConversationArchive.multiSpeaker.rawValue)
    }

    func deleteAllConversationRecords() {
        defaults.removeObject(forKey: LegacyConversationArchive.multiSpeaker.rawValue)
        conversationRecords = []
        unreadableLegacyArchives.remove(.multiSpeaker)
    }

    func deleteLegacyData() {
        twoPersonPreferences = TwoPersonPreferences()
        realtimeConfiguration = RealtimeSpeechConfiguration()
        conversationPreferences = ConversationPreferences()
        deleteAllTwoPersonTurns()
        deleteAllConversationRecords()
        defaults.removeObject(forKey: twoPersonPreferencesKey)
        defaults.removeObject(forKey: realtimeConfigurationKey)
        defaults.removeObject(forKey: conversationPreferencesKey)
        defaults.removeObject(forKey: "translation.conversation-disclosure.v1")
    }

    private func persist<Value: Encodable>(_ value: Value, key: String) {
        if let data = try? encoder.encode(value) { defaults.set(data, forKey: key) }
    }
}
