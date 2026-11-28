import XCTest
import MuralCore
@testable import Mural

@MainActor
final class ConversationPersistenceTests: XCTestCase {
    private lazy var directory = makeHistoryDirectory()

    private func openStore(_ defaults: UserDefaults) -> TranslationStore {
        TranslationStore(defaults: defaults, historyDirectory: directory)
    }

    private func defaults() -> UserDefaults {
        let name = "MuralConversationTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    private func record(_ sequence: Int, session: UUID = UUID(), status: ConversationTranslationStatus = .completed) -> ConversationRecord {
        ConversationRecord(
            segment: TranscriptSegment(id: ConversationSegmentID(sessionID: session, sequence: sequence), speakerID: "1", languageCode: "en", text: "Hello"),
            translations: [ConversationTranslation(targetLanguage: .zh, status: status, text: "你好")],
            createdAt: Date(timeIntervalSince1970: Double(sequence))
        )
    }

    func testConversationSettingsAndRecordsSurviveReload() {
        let defaults = defaults()
        let store = openStore(defaults)
        store.realtimeConfiguration = RealtimeSpeechConfiguration(webSocketURL: "wss://voice.example.com/stream", model: "custom")
        store.conversationPreferences = ConversationPreferences(receiverLanguages: [.zh, .en, .ja], playbackLanguage: .ja)
        let saved = record(1)
        store.saveConversationRecord(saved)
        let reloaded = openStore(defaults)
        XCTAssertEqual(reloaded.realtimeConfiguration, store.realtimeConfiguration)
        XCTAssertEqual(reloaded.conversationPreferences, store.conversationPreferences)
        XCTAssertEqual(reloaded.conversationRecords, [saved])
    }

    func testHistoryLoadAndSaveBoundAt200() throws {
        let defaults = defaults()
        let records = (0...200).reversed().map { record($0) }
        defaults.set(try JSONEncoder().encode(records), forKey: "translation.conversation-records.v1")
        let store = openStore(defaults)
        XCTAssertEqual(store.conversationRecords.count, 200)
        XCTAssertEqual(store.conversationRecords.last?.segment.id.sequence, 1)
        store.saveConversationRecord(record(201))
        XCTAssertEqual(store.conversationRecords.count, 200)
        XCTAssertEqual(store.conversationRecords.first?.segment.id.sequence, 201)
        XCTAssertEqual(openStore(defaults).conversationRecords.last?.segment.id.sequence, 2)
    }

    func testUpdatingEvictedOrDeletedRecordCannotResurrectIt() {
        let store = openStore(defaults())
        let first = record(0)
        store.saveConversationRecord(first)
        store.deleteConversationRecord(id: first.id)
        store.updateConversationRecord(first)
        XCTAssertTrue(store.conversationRecords.isEmpty)
        store.saveConversationRecord(first)
        for index in 1...200 { store.saveConversationRecord(record(index)) }
        store.updateConversationRecord(first)
        XCTAssertFalse(store.conversationRecords.contains { $0.id == first.id })
        store.deleteAllConversationRecords()
        XCTAssertTrue(store.conversationRecords.isEmpty)
    }

    func testSpeakerRenameIsScopedToSession() {
        let store = openStore(defaults())
        let first = record(0)
        let second = record(0)
        store.saveConversationRecord(first)
        store.saveConversationRecord(second)
        store.renameConversationSpeaker(sessionID: first.id.sessionID, speakerID: "1", name: " Alex ")
        XCTAssertEqual(store.conversationRecords.first(where: { $0.id == first.id })?.speakerName, "Alex")
        XCTAssertNil(store.conversationRecords.first(where: { $0.id == second.id })?.speakerName)
    }

    func testExistingSingleSpeakerDataRemainsReadable() {
        let defaults = defaults()
        let store = openStore(defaults)
        let single = TranslationRecord(sourceLanguage: "英语", targetLanguage: "中文", sourceText: "Hi", translatedText: "你好")
        store.save(single)
        store.speechPreferences = SpeechPreferences(autoSpeak: false, rate: .slow)
        store.saveConversationRecord(record(1))
        let reloaded = openStore(defaults)
        XCTAssertEqual(reloaded.records, [single])
        XCTAssertEqual(reloaded.speechPreferences.rate, .slow)
    }

    func testLegacyConversationExportIncludesBothFormatsWithoutProviderSettings() throws {
        let store = openStore(defaults())
        let turn = TranslationTurn(speaker: .a, sourceLanguage: "英语", targetLanguage: "中文", sourceText: "Where is the station?", translatedText: "车站在哪里？")
        let sessionID = UUID()
        let record = ConversationRecord(
            segment: TranscriptSegment(id: ConversationSegmentID(sessionID: sessionID, sequence: 0), speakerID: "1", languageCode: "ja", text: "駅はどこですか？"),
            translations: [ConversationTranslation(targetLanguage: .en, status: .completed, text: "Where is the station?")],
            speakerName: "Alex"
        )
        store.saveTwoPersonTurn(turn)
        store.saveConversationRecord(record)
        store.configuration.baseURL = "https://private-provider.invalid/v1"

        let exported = String(decoding: try store.readableLegacyConversationCopy().data, as: UTF8.self)

        XCTAssertTrue(exported.contains("说话人 A · 英语 → 中文"))
        XCTAssertTrue(exported.contains("原文：Where is the station?"))
        XCTAssertTrue(exported.contains("译文：车站在哪里？"))
        XCTAssertTrue(exported.contains("Alex · 日语"))
        XCTAssertTrue(exported.contains("译文（英语）：Where is the station?"))
        XCTAssertFalse(exported.contains("private-provider"))
        XCTAssertFalse(exported.contains("部分导出"))
    }

    func testPartialLegacyExportAndRetryPreserveOriginalArchives() throws {
        let defaults = defaults()
        let turnsKey = "translation.two-person-turns.v1"
        let conversationsKey = "translation.conversation-records.v1"
        let invalidTurns = Data("malformed_private_marker".utf8)
        let original = record(3, status: .translating)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        let conversationBytes = try encoder.encode([original, original])
        defaults.set(invalidTurns, forKey: turnsKey)
        defaults.set(conversationBytes, forKey: conversationsKey)
        let store = openStore(defaults)

        store.reloadLegacyConversations()

        XCTAssertEqual(store.unreadableLegacyArchives, [.twoPerson])
        XCTAssertEqual(store.conversationRecords.map(\.id), [original.id])
        XCTAssertEqual(store.conversationRecords.first?.translations.first?.status, .cancelled)
        let partialCopy = try store.readableLegacyConversationCopy()
        XCTAssertEqual(partialCopy.filename, "Mural-legacy-conversations-partial.txt")
        let partial = String(decoding: partialCopy.data, as: UTF8.self)
        XCTAssertTrue(partial.hasPrefix("部分导出"))
        XCTAssertTrue(partial.contains("未能读取：双人对话"))
        XCTAssertTrue(partial.contains("原文：Hello"))
        XCTAssertFalse(partial.contains("malformed_private_marker"))
        let turn = TranslationTurn(speaker: .b, sourceLanguage: "英语", targetLanguage: "中文", sourceText: "Bye", translatedText: "再见")
        store.saveTwoPersonTurn(turn)
        XCTAssertEqual(defaults.data(forKey: turnsKey), invalidTurns)
        XCTAssertEqual(defaults.data(forKey: conversationsKey), conversationBytes)

        let recovered = try encoder.encode([turn])
        defaults.set(recovered, forKey: turnsKey)
        store.reloadLegacyConversations()

        XCTAssertNil(store.legacyConversationWarning)
        let fullCopy = try store.readableLegacyConversationCopy()
        XCTAssertEqual(fullCopy.filename, "Mural-legacy-conversations.txt")
        XCTAssertEqual(String(decoding: partialCopy.data, as: UTF8.self), partial)
        let full = String(decoding: fullCopy.data, as: UTF8.self)
        XCTAssertFalse(full.contains("部分导出"))
        XCTAssertTrue(full.contains("译文：再见"))
        XCTAssertTrue(full.contains("原文：Hello"))
        XCTAssertEqual(defaults.data(forKey: turnsKey), recovered)
        XCTAssertEqual(defaults.data(forKey: conversationsKey), conversationBytes)
    }

    func testLegacyTextPreviewPreservesConflictingRowsAndRowsBeyondTheListLimit() throws {
        let defaults = defaults()
        let key = LegacyConversationArchive.multiSpeaker.rawValue
        let session = UUID()
        var rows = (1...201).map { record($0, session: session) }
        var conflicting = rows[0]
        conflicting.translations = [.init(targetLanguage: .ja, status: .completed, text: "こんにちは")]
        rows.insert(conflicting, at: 1)
        rows[rows.count - 1].speakerName = "Last stored row"
        let original = try JSONEncoder().encode(rows)
        defaults.set(original, forKey: key)
        let store = openStore(defaults)
        XCTAssertEqual(store.conversationRecords.count, 200)
        let snapshot = try store.readableLegacyConversationCopy()
        XCTAssertEqual(snapshot.entries.count, 202)
        XCTAssertTrue(snapshot.entries.first?.contains("Last stored row") == true)
        XCTAssertTrue(snapshot.entries.dropLast().last?.contains("译文（中文）：你好") == true)
        XCTAssertTrue(snapshot.entries.last?.contains("译文（日语）：こんにちは") == true)
        XCTAssertEqual(snapshot.data, Data(([snapshot.summary] + snapshot.entries).joined(separator: "\n\n").appending("\n").utf8))
        XCTAssertEqual(defaults.data(forKey: key), original)
        let unreadable = Data("bad archive".utf8)
        defaults.set(unreadable, forKey: key)
        XCTAssertThrowsError(try store.readableLegacyConversationCopy())
        XCTAssertEqual(store.unreadableLegacyArchives, [.multiSpeaker])
        XCTAssertEqual(snapshot.entries.count, 202)
        XCTAssertEqual(defaults.data(forKey: key), unreadable)
    }

    func testUnreadableArchivesCannotExportUntilReadableAndCanBeExplicitlyDeleted() throws {
        let defaults = defaults()
        let turnsKey = "translation.two-person-turns.v1"
        let conversationsKey = "translation.conversation-records.v1"
        defaults.set("unexpected property list type", forKey: turnsKey)
        let unsupported = Data("{\"futureFormat\":true}".utf8)
        defaults.set(unsupported, forKey: conversationsKey)
        let store = openStore(defaults)
        let current = TranslationRecord(sourceLanguage: "英语", targetLanguage: "中文", sourceText: "Now", translatedText: "现在")
        XCTAssertTrue(store.save(current))
        store.configuration.baseURL = "https://translation.example.com/v1"

        XCTAssertEqual(store.unreadableLegacyArchives, [.twoPerson, .multiSpeaker])
        XCTAssertThrowsError(try store.readableLegacyConversationCopy())
        store.saveConversationRecord(record(1))
        XCTAssertEqual(defaults.string(forKey: turnsKey), "unexpected property list type")
        XCTAssertEqual(defaults.data(forKey: conversationsKey), unsupported)

        defaults.set(Data("[]".utf8), forKey: turnsKey)
        store.reloadLegacyConversations()
        XCTAssertEqual(store.unreadableLegacyArchives, [.multiSpeaker])
        XCTAssertThrowsError(try store.readableLegacyConversationCopy())

        store.deleteLegacyData()
        XCTAssertNil(store.legacyConversationWarning)
        XCTAssertNil(defaults.object(forKey: conversationsKey))
        XCTAssertNil(defaults.object(forKey: turnsKey))
        let reopened = openStore(defaults)
        XCTAssertNil(reopened.legacyConversationWarning)
        XCTAssertThrowsError(try reopened.readableLegacyConversationCopy())
        XCTAssertEqual(reopened.records, [current])
        XCTAssertEqual(reopened.configuration.baseURL, "https://translation.example.com/v1")
    }

    func testDeletingLegacyDataRemovesRecordsAndSettingsWithoutTouchingTranslationSettings() {
        let defaults = defaults()
        let store = openStore(defaults)
        store.configuration.baseURL = "https://translation.example.com/v1"
        store.twoPersonPreferences = TwoPersonPreferences(speakerALanguage: "英语", speakerBLanguage: "日语")
        store.realtimeConfiguration = RealtimeSpeechConfiguration(webSocketURL: "wss://voice.example.com/stream", model: "custom")
        store.conversationPreferences = ConversationPreferences(receiverLanguages: [.zh, .en, .ja], playbackLanguage: .ja)
        store.saveTwoPersonTurn(TranslationTurn(speaker: .a, sourceLanguage: "英语", targetLanguage: "中文", sourceText: "Hello", translatedText: "你好"))
        store.saveConversationRecord(record(1))
        defaults.set(true, forKey: "translation.conversation-disclosure.v1")

        store.deleteLegacyData()

        XCTAssertTrue(store.twoPersonTurns.isEmpty)
        XCTAssertTrue(store.conversationRecords.isEmpty)
        XCTAssertEqual(store.twoPersonPreferences, TwoPersonPreferences())
        XCTAssertEqual(store.realtimeConfiguration, RealtimeSpeechConfiguration())
        XCTAssertEqual(store.conversationPreferences, ConversationPreferences())
        XCTAssertEqual(store.configuration.baseURL, "https://translation.example.com/v1")
        XCTAssertNil(defaults.object(forKey: "translation.two-person-preferences.v1"))
        XCTAssertNil(defaults.object(forKey: "translation.two-person-turns.v1"))
        XCTAssertNil(defaults.object(forKey: "translation.realtime-configuration.v1"))
        XCTAssertNil(defaults.object(forKey: "translation.conversation-preferences.v1"))
        XCTAssertNil(defaults.object(forKey: "translation.conversation-records.v1"))
        XCTAssertNil(defaults.object(forKey: "translation.conversation-disclosure.v1"))

        let reopened = openStore(defaults)
        XCTAssertTrue(reopened.twoPersonTurns.isEmpty)
        XCTAssertTrue(reopened.conversationRecords.isEmpty)
        XCTAssertEqual(reopened.configuration.baseURL, "https://translation.example.com/v1")
    }

    func testHistoryOptOutSurvivesReloadAndRepeatedCompletionsKeepIndependentFavorites() {
        let defaults = defaults()
        let store = openStore(defaults)
        let record = TranslationRecord(sourceLanguage: "英语", targetLanguage: "中文", sourceText: "Hello", translatedText: "你好")
        store.save(record)
        store.toggleFavorite(record)
        let repeatedCompletion = TranslationRecord(sourceLanguage: "英语", targetLanguage: "中文", sourceText: "Hello", translatedText: "您好")
        store.save(repeatedCompletion)
        XCTAssertEqual(store.records.map(\.sourceText), ["Hello", "Hello"])
        XCTAssertEqual(store.records.map(\.isFavorite), [false, true])
        XCTAssertEqual(store.records.map(\.translatedText), ["您好", "你好"])
        XCTAssertNotEqual(store.records[0].id, store.records[1].id)
        store.keepsHistory = false
        let reopened = openStore(defaults)
        reopened.save(TranslationRecord(sourceLanguage: "英语", targetLanguage: "中文", sourceText: "Private", translatedText: "私密"))
        XCTAssertEqual(reopened.records.map(\.sourceText), ["Hello", "Hello"])
        reopened.deleteAll()
        XCTAssertTrue(openStore(defaults).records.isEmpty)
    }

    func testRelaunchCancelsUnfinishedWorkWithoutLosingSuccessfulTargets() {
        let defaults = defaults()
        let store = openStore(defaults)
        var saved = record(1, status: .translating)
        saved.translations.append(ConversationTranslation(targetLanguage: .ja, status: .completed, text: "こんにちは"))
        saved.playbackStatus = .speaking
        store.saveConversationRecord(saved)
        let reloaded = openStore(defaults)
        XCTAssertEqual(reloaded.conversationRecords.first?.translations.map(\.status), [.cancelled, .completed])
        XCTAssertEqual(reloaded.conversationRecords.first?.translations.last?.text, "こんにちは")
        XCTAssertEqual(reloaded.conversationRecords.first?.playbackStatus, .cancelled)
    }
}
