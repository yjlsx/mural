import AVFoundation
import XCTest
import MuralCore
@testable import Mural

extension XCTestCase {
    func makeHistoryDirectory() -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        addTeardownBlock {
            if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
        }
        return directory
    }
}

@MainActor
final class TranslationHistoryTests: XCTestCase {
    private lazy var directory = makeHistoryDirectory()
    private lazy var defaults: UserDefaults = {
        let suite = "HistoryTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return defaults
    }()
    private let key = "translation.records.v1"
    private var file: URL { directory.appendingPathComponent("history-v1.json") }
    private func openStore() -> TranslationStore { TranslationStore(defaults: defaults, historyDirectory: directory) }
    private func record(_ text: String, favorite: Bool = false) -> TranslationRecord {
        TranslationRecord(sourceLanguage: "英语", targetLanguage: "中文", sourceText: text, translatedText: "测试", isFavorite: favorite)
    }

    func testInvalidHistoryPreferencePausesNewWritesUntilExplicitChoice() throws {
        let preference = "translation.keep-history"
        let initial = openStore()
        XCTAssertTrue(initial.keepsHistory)
        XCTAssertFalse(initial.needsHistoryPreferenceReview)
        XCTAssertNil(defaults.object(forKey: preference))
        let favorite = record("Saved", favorite: true)
        XCTAssertTrue(initial.save(favorite))
        let original = try Data(contentsOf: file)
        let privateTurn = record("Private")
        let invalidValues: [NSObject] = [NSNumber(value: 1), Data([0]) as NSData, "false" as NSString]
        for invalid in invalidValues {
            defaults.set(invalid, forKey: preference)
            let restored = openStore()
            XCTAssertFalse(restored.keepsHistory)
            XCTAssertTrue(restored.needsHistoryPreferenceReview)
            XCTAssertTrue(restored.save(privateTurn))
            XCTAssertTrue(restored.unsavedTurns.isEmpty)
            XCTAssertEqual(restored.records, [favorite])
            XCTAssertEqual(try Data(contentsOf: file), original)
            XCTAssertEqual(defaults.object(forKey: preference) as? NSObject, invalid)
            XCTAssertTrue(openStore().needsHistoryPreferenceReview)
        }

        let reviewed = openStore()
        reviewed.keepsHistory = false
        XCTAssertFalse(reviewed.needsHistoryPreferenceReview)
        let stillPrivate = openStore()
        XCTAssertFalse(stillPrivate.keepsHistory)
        XCTAssertFalse(stillPrivate.needsHistoryPreferenceReview)
        defaults.set("invalid", forKey: preference)
        let optedIn = openStore()
        XCTAssertTrue(optedIn.save(privateTurn))
        optedIn.keepsHistory = true
        XCTAssertFalse(optedIn.needsHistoryPreferenceReview)
        optedIn.retrySaving(privateTurn)
        XCTAssertEqual(try Data(contentsOf: file), original)
        let subsequent = record("New")
        XCTAssertTrue(optedIn.save(subsequent))
        let reopened = openStore()
        XCTAssertTrue(reopened.keepsHistory)
        XCTAssertFalse(reopened.needsHistoryPreferenceReview)
        XCTAssertEqual(reopened.records, [subsequent, favorite])
    }

    func testReplayingRestoredHistoryUsesRecordedTranslationWithoutStartingANewTurn() throws {
        let saved = openStore()
        let first = TranslationRecord(sourceLanguage: "中文", targetLanguage: "日语", sourceText: "明天见", translatedText: "また明日", isFavorite: true)
        let second = TranslationRecord(sourceLanguage: "中文", targetLanguage: "英语", sourceText: "明天见", translatedText: "See you tomorrow")
        XCTAssertTrue(saved.save(first))
        XCTAssertTrue(saved.save(second))
        saved.configuration.service = .custom
        saved.configuration.targetLanguage = "法语"
        let reopened = openStore()
        let output = RecordingSpeechOutput()
        let model = TranslationViewModel(store: reopened, speechOutput: output, credentialService: UUID().uuidString)
        model.updateScenePhase(.active)
        model.sourceText = "还没发出的草稿"
        XCTAssertTrue(model.needsProviderSetup)
        let favorite = try XCTUnwrap(reopened.records.first(where: \.isFavorite))
        let recent = try XCTUnwrap(reopened.records.first)
        model.toggleSpeech(favorite)
        model.toggleSpeech(recent)
        XCTAssertEqual(output.turns.map(\.targetLanguage), ["日语", "英语"])
        XCTAssertEqual(output.spoken.map(\.speechString), ["また明日", "See you tomorrow"])
        XCTAssertEqual(model.speakingTurnID, recent.id)
        model.stopPlaybackIfHidden(among: [recent.id])
        XCTAssertEqual(output.stops, 1)
        model.stopPlaybackIfHidden(among: [favorite.id])
        XCTAssertNil(model.speakingTurnID)
        XCTAssertEqual(output.releases, 2)
        model.stopPlaybackIfHidden(among: reopened.records.map(\.id))
        XCTAssertEqual(output.spoken.count, 2)
        XCTAssertEqual(model.sourceText, "还没发出的草稿")
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertFalse(model.isTranslating)
        XCTAssertNil(model.activeDeviceRequest)
        XCTAssertTrue(model.turns.isEmpty)
        XCTAssertEqual(openStore().records, [second, first])
    }

    func testTurnHistoryStatusDistinguishesPrivateDeletedFailedAndUnconfirmedRecordsWithoutWriting() throws {
        let store = openStore()
        let saved = record("Saved", favorite: true)
        let privateTurn = record("Private")
        XCTAssertTrue(store.save(saved))
        store.keepsHistory = false
        XCTAssertTrue(store.save(privateTurn))
        XCTAssertEqual(store.historyStatus(for: saved.id), .saved(saved))
        XCTAssertEqual(store.historyStatus(for: privateTurn.id), .sessionOnly)
        store.keepsHistory = true
        XCTAssertEqual(store.historyStatus(for: privateTurn.id), .sessionOnly)
        let original = try Data(contentsOf: file)
        let unreadable = Data("unreadable history".utf8)
        try unreadable.write(to: file)
        store.reloadHistory()
        XCTAssertEqual(store.records, [saved])
        XCTAssertEqual(store.historyStatus(for: saved.id), .unconfirmed)
        let failed = record("Unsaved translation")
        XCTAssertFalse(store.save(failed))
        XCTAssertEqual(store.historyStatus(for: failed.id), .notSaved(.unreadable))
        XCTAssertEqual(try Data(contentsOf: file), unreadable)
        try original.write(to: file)
        store.reloadHistory()
        XCTAssertEqual(store.historyStatus(for: saved.id), .saved(saved))
        XCTAssertEqual(store.historyStatus(for: failed.id), .notSaved(.unreadable))
        XCTAssertEqual(try Data(contentsOf: file), original)
        store.delete(saved)
        XCTAssertEqual(store.historyStatus(for: saved.id), .sessionOnly)
        XCTAssertTrue(openStore().records.isEmpty)
    }

    func testErasingAllHistoryRequiresTheReviewedRecordsAndReadabilityToStillMatch() throws {
        let store = openStore()
        let first = record("First")
        XCTAssertTrue(store.save(first))
        let originalScope = store.historyEraseScope
        let writer = openStore()
        writer.toggleFavorite(first)
        XCTAssertEqual(store.deleteAll(ifUnchangedFrom: originalScope), .needsReview)
        XCTAssertEqual(openStore().records.first?.isFavorite, true)
        let starredScope = store.historyEraseScope
        XCTAssertTrue(writer.save(record("New")))
        XCTAssertEqual(store.deleteAll(ifUnchangedFrom: starredScope), .needsReview)
        XCTAssertEqual(openStore().records.count, 2)
        let current = store.historyEraseScope
        let intact = try Data(contentsOf: file)
        let damaged = Data("not JSON".utf8)
        try damaged.write(to: file)
        XCTAssertEqual(store.deleteAll(ifUnchangedFrom: current), .needsReview)
        XCTAssertEqual(try Data(contentsOf: file), damaged)
        let unreadable = store.historyEraseScope
        try intact.write(to: file)
        XCTAssertEqual(store.deleteAll(ifUnchangedFrom: unreadable), .needsReview)
        XCTAssertEqual(try Data(contentsOf: file), intact)
        XCTAssertEqual(store.deleteAll(ifUnchangedFrom: store.historyEraseScope), .erased)
        XCTAssertTrue(openStore().records.isEmpty)
        try damaged.write(to: file)
        store.reloadHistory()
        XCTAssertEqual(store.deleteAll(ifUnchangedFrom: store.historyEraseScope), .erased)
        XCTAssertNil(openStore().historyIssue)
    }

    func testRemovingHistoryRowStopsItsAudioAndClearingListDismissesItsPlaybackIssue() throws {
        let store = openStore()
        let first = record("first")
        let second = record("second")
        XCTAssertTrue(store.save(first))
        XCTAssertTrue(store.save(second))
        let output = RecordingSpeechOutput()
        let model = TranslationViewModel(store: store, speechOutput: output, credentialService: UUID().uuidString)
        model.updateScenePhase(.active)
        model.toggleSpeech(first)
        let utterance = try XCTUnwrap(output.spoken.last)
        store.delete(first)
        model.stopPlaybackIfHidden(among: store.records.map(\.id))
        XCTAssertNil(model.speakingTurnID)
        XCTAssertEqual(output.stops, 1)
        output.failure = .missingVoice(second.targetLanguage)
        model.toggleSpeech(second)
        output.onEnd?(utterance, .cancelled)
        model.stopPlaybackIfHidden(among: [second.id])
        XCTAssertEqual(model.playbackIssue?.turnID, second.id)
        store.deleteAll()
        model.stopPlaybackIfHidden(among: store.records.map(\.id))
        XCTAssertNil(model.playbackIssue)
        XCTAssertTrue(openStore().records.isEmpty)
        XCTAssertEqual(output.spoken.count, 1)
    }

    func testMigratesFavoritesAndOrderOnceWithoutReimportingAfterDeletion() throws {
        XCTAssertEqual(TranslationHistoryFile.legacyKey, key)
        let legacy = [record("recent", favorite: true), record("older")]
        let original = try JSONEncoder().encode(legacy)
        defaults.set(original, forKey: key)
        let store = openStore()
        XCTAssertEqual(store.records, legacy)
        XCTAssertNil(defaults.object(forKey: key))
        XCTAssertEqual(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup, true)
        XCTAssertEqual(try JSONDecoder().decode([TranslationRecord].self, from: Data(contentsOf: file)), legacy)
        store.delete(legacy[0])
        defaults.set(original, forKey: key)
        XCTAssertEqual(openStore().records, [legacy[1]])
        store.deleteAll()
        defaults.set(original, forKey: key)
        XCTAssertTrue(openStore().records.isEmpty)
        XCTAssertNil(defaults.object(forKey: key))
    }

    func testInvalidLegacyBytesSurviveWritesUntilExplicitClear() throws {
        let original = Data("unrecognized format".utf8)
        defaults.set(original, forKey: key)
        let store = openStore()
        XCTAssertEqual(store.historyIssue, .unreadable)
        XCTAssertFalse(store.save(record("new")))
        XCTAssertThrowsError(try store.readableHistoryCopy())
        XCTAssertEqual(defaults.data(forKey: key), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        store.deleteAll()
        XCTAssertNil(store.historyIssue)
        XCTAssertNil(defaults.object(forKey: key))
        XCTAssertTrue(store.save(record("after clear")))
        XCTAssertEqual(openStore().records.map(\.sourceText), ["after clear"])
    }

    private func conflictingRows() -> [TranslationRecord] {
        let first = record("unstarred")
        let second = TranslationRecord(id: first.id, sourceLanguage: "英语", targetLanguage: "中文", sourceText: "favorite", translatedText: "收藏译文", isFavorite: true)
        return [first, second]
    }

    private func assertConflictRecovery(_ store: TranslationStore) throws {
        XCTAssertEqual(store.historyIssue, .conflictingIDs)
        XCTAssertTrue(store.removableUnstarredIDs.isEmpty)
        XCTAssertThrowsError(try store.readableHistoryCopy())
        XCTAssertThrowsError(try store.favoritePhrasebookCopy())
        XCTAssertFalse(store.save(record("new")))
        let snapshot = try store.recoveredHistoryCopy()
        XCTAssertTrue(snapshot.summary.contains("可读取 2 条，跳过 0 条"))
        XCTAssertEqual(snapshot.entries.count, 2)
        guard snapshot.entries.count == 2 else { return }
        XCTAssertTrue(snapshot.entries[0].contains("原文：unstarred\n译文：测试"))
        XCTAssertFalse(snapshot.entries[0].contains("已收藏"))
        XCTAssertTrue(snapshot.entries[1].contains("已收藏\n英语 → 中文\n原文：favorite\n译文：收藏译文"))
    }

    func testConfirmedCleanupPreservesCurrentRowsWithConflictingIDs() throws {
        let rows = conflictingRows()
        let store = openStore()
        XCTAssertTrue(store.save(rows[0]))
        let confirmed = store.removableUnstarredIDs
        let original = try JSONEncoder().encode(rows)
        try original.write(to: file)
        let stale = try JSONEncoder().encode([record("older archive")])
        defaults.set(stale, forKey: key)
        XCTAssertNil(store.deleteUnstarred(confirmedIDs: confirmed))
        try assertConflictRecovery(store)
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertEqual(defaults.data(forKey: key), stale)
    }

    func testLegacyRowsWithConflictingIDsCanBeRecoveredWithoutMigration() throws {
        let original = try JSONEncoder().encode(conflictingRows())
        defaults.set(original, forKey: key)
        let store = openStore()
        XCTAssertTrue(store.records.isEmpty)
        try assertConflictRecovery(store)
        XCTAssertEqual(defaults.data(forKey: key), original)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        store.deleteAll()
        XCTAssertNil(defaults.object(forKey: key))
        XCTAssertTrue(store.save(record("after explicit clear")))
    }

    func testReplacementRejectsDuplicateIDsBeforeChangingFile() throws {
        let archive = TranslationHistoryFile(directory: directory)
        try archive.replace(with: [record("original")])
        let original = try Data(contentsOf: file)
        XCTAssertThrowsError(try archive.replace(with: conflictingRows()))
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testReadableExportContainsHistoryButNotProviderSettings() throws {
        let store = openStore()
        XCTAssertThrowsError(try store.readableHistoryCopy())
        store.configuration.baseURL = "https://private-provider.invalid"
        store.configuration.model = "private-model-fixture"
        let source = "See you\ntomorrow 👋"
        XCTAssertTrue(store.save(record(source, favorite: true)))
        let text = String(decoding: try store.readableHistoryCopy().data, as: UTF8.self)
        XCTAssertTrue(text.contains("英语 → 中文"))
        XCTAssertTrue(text.contains("已收藏"))
        XCTAssertTrue(text.contains("原文：" + source))
        XCTAssertTrue(text.contains("译文：测试"))
        XCTAssertFalse(text.contains("private-provider"))
        XCTAssertFalse(text.contains("private-model"))
        XCTAssertEqual(store.records.count, 1)
    }

    func testRecoveryExportsOnlyIntactCurrentRowsWithoutRepairingOrFallingBack() throws {
        let first = record("完整的第一条", favorite: true)
        let last = record("完整的末条")
        var firstRow = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(first)) as? [String: Any])
        firstRow["unrelated"] = "private-extra-field"
        let lastRow = try JSONSerialization.jsonObject(with: JSONEncoder().encode(last))
        let invalid = ["sourceText": "private-incomplete-row"]
        let rows: [Any] = [firstRow, invalid, NSNull(), lastRow]
        let bytes = try JSONSerialization.data(withJSONObject: rows)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try bytes.write(to: file)
        let stale = try JSONEncoder().encode([record("stale-defaults")])
        defaults.set(stale, forKey: key)
        let store = openStore()
        XCTAssertEqual(store.historyIssue, .unreadable)
        let snapshot = try store.recoveredHistoryCopy()
        let exported = String(decoding: snapshot.data, as: UTF8.self)
        XCTAssertTrue(exported.hasPrefix("历史恢复副本（不是完整备份）"))
        XCTAssertTrue(exported.contains("可读取 2 条，跳过 2 条"))
        XCTAssertTrue(exported.contains("已收藏"))
        let firstMatch = try XCTUnwrap(exported.range(of: first.sourceText))
        let lastMatch = try XCTUnwrap(exported.range(of: last.sourceText))
        XCTAssertLessThan(firstMatch.lowerBound, lastMatch.lowerBound)
        for excluded in ["private-extra-field", "private-incomplete-row", "stale-defaults"] { XCTAssertFalse(exported.contains(excluded)) }
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertThrowsError(try store.readableHistoryCopy())
        XCTAssertFalse(store.save(record("must not overwrite")))
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertEqual(defaults.data(forKey: key), stale)

        for unusable in [Data("[{".utf8), Data("{}".utf8), Data("[null,{}]".utf8), Data("[]".utf8)] {
            try unusable.write(to: file)
            XCTAssertThrowsError(try store.recoveredHistoryCopy())
            XCTAssertEqual(String(decoding: snapshot.data, as: UTF8.self), ([snapshot.summary] + snapshot.entries).joined(separator: "\n\n") + "\n")
            XCTAssertEqual(try Data(contentsOf: file), unusable)
            XCTAssertEqual(defaults.data(forKey: key), stale)
        }
    }

    func testLegacyHistoryRecoveryRespectsRetentionAndNeverMigratesOrErasesTheOriginal() throws {
        let retained = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record("retained")))
        let expired = try JSONSerialization.jsonObject(with: JSONEncoder().encode(record("outside-history-limit")))
        var rows: [Any] = [retained]
        rows.append(contentsOf: Array(repeating: NSNull(), count: TranslationHistoryFile.limit - 1))
        rows.append(expired)
        let bytes = try JSONSerialization.data(withJSONObject: rows)
        defaults.set(bytes, forKey: key)
        let store = openStore()
        let exported = String(decoding: try store.recoveredHistoryCopy().data, as: UTF8.self)
        XCTAssertTrue(exported.contains("可读取 1 条，跳过 \(TranslationHistoryFile.limit - 1) 条"))
        XCTAssertTrue(exported.contains("原文：retained"))
        XCTAssertFalse(exported.contains("outside-history-limit"))
        XCTAssertEqual(store.historyIssue, .unreadable)
        XCTAssertTrue(store.records.isEmpty)
        XCTAssertEqual(defaults.data(forKey: key), bytes)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        store.deleteAll()
        XCTAssertNil(defaults.data(forKey: key))
        XCTAssertThrowsError(try store.recoveredHistoryCopy())
    }

    func testReopenedHistoryExportsActualDirectionButRestoresAutomaticInput() throws {
        let turn = TranslationRecord(sourceLanguage: "自动识别", targetLanguage: "中文", sourceText: "Guten Morgen", translatedText: "早上好", reportedSource: .de)
        XCTAssertTrue(openStore().save(turn))
        let reopened = openStore()
        let restored = try XCTUnwrap(reopened.records.first)
        XCTAssertEqual(restored.sourceLanguage, "自动识别")
        XCTAssertEqual(restored.effectiveSourceLanguage, "德语")
        XCTAssertEqual(ReplyDirection(to: restored)?.target, .de)
        let exported = String(decoding: try reopened.readableHistoryCopy().data, as: UTF8.self)
        XCTAssertTrue(exported.contains("德语 → 中文"))
    }

    func testFavoritePhrasebookContainsOnlyStarredPairsInHistoryOrder() throws {
        let store = openStore()
        let first = record("First", favorite: true)
        let privateTurn = record("Not for sharing")
        let latest = TranslationRecord(sourceLanguage: "自动识别", targetLanguage: "中文", sourceText: "Bonjour", translatedText: "你好", isFavorite: true, reportedSource: .fr)
        for turn in [first, privateTurn, latest] { XCTAssertTrue(store.save(turn)) }
        let reopened = openStore()
        let before = try Data(contentsOf: file)
        let preview = try reopened.favoritePhrasebookCopy()
        XCTAssertEqual(preview.filename, "Mural-favorites.txt")
        XCTAssertEqual(preview.entries.count, 2)
        XCTAssertTrue(preview.summary.contains("2 条"))
        XCTAssertEqual(String(decoding: preview.data, as: UTF8.self),
                       "法语 → 中文\n原文：Bonjour\n译文：你好\n\n英语 → 中文\n原文：First\n译文：测试\n")
        XCTAssertEqual(try Data(contentsOf: file), before)
        reopened.toggleFavorite(first)
        reopened.toggleFavorite(latest)
        XCTAssertThrowsError(try reopened.favoritePhrasebookCopy())
        let all = try reopened.readableHistoryCopy()
        XCTAssertEqual(all.filename, "Mural-history.txt")
        XCTAssertEqual(all.entries.count, 3)
        XCTAssertTrue(all.entries.contains { $0.contains(privateTurn.sourceText) })
        XCTAssertEqual(String(decoding: all.data, as: UTF8.self), all.entries.joined(separator: "\n\n") + "\n")
        XCTAssertEqual(String(decoding: preview.data, as: UTF8.self), preview.entries.joined(separator: "\n\n") + "\n")
    }

    func testCleanupOnlyRemovesConfirmedIDsThatRemainUnstarred() throws {
        let store = openStore()
        let keep = record("Always starred", favorite: true)
        let starLater = record("New favorite")
        let remove = record("Only confirmed deletion")
        for turn in [keep, starLater, remove] { XCTAssertTrue(store.save(turn)) }
        let confirmed = store.removableUnstarredIDs
        XCTAssertEqual(confirmed, Set([starLater.id, remove.id]))

        let updated = openStore()
        updated.toggleFavorite(starLater)
        let added = record("After confirmation opened")
        XCTAssertTrue(updated.save(added))
        XCTAssertEqual(store.deleteUnstarred(confirmedIDs: confirmed), 1)
        XCTAssertEqual(store.deleteUnstarred(confirmedIDs: confirmed), 0)
        let reopened = openStore()
        XCTAssertEqual(reopened.records.map(\.id), [added.id, starLater.id, keep.id])
        XCTAssertEqual(reopened.removableUnstarredIDs, Set([added.id]))
    }

    func testPhrasebookExcludesRowsWithUnresolvedRemovalIntent() throws {
        let store = openStore()
        let keep = record("Share", favorite: true)
        let unstar = record("Unstar", favorite: true)
        let erase = record("Delete", favorite: true)
        for turn in [keep, unstar, erase] { XCTAssertTrue(store.save(turn)) }
        let original = try Data(contentsOf: file)
        try Data("unreadable".utf8).write(to: file)
        store.reloadHistory()
        store.toggleFavorite(unstar)
        store.delete(erase)
        try original.write(to: file)
        store.reloadHistory()
        XCTAssertEqual(store.exportableFavorites, [keep])
        XCTAssertEqual(store.records, [erase, unstar, keep])
        XCTAssertEqual(try Data(contentsOf: file), original)
    }

    func testCleanupCannotOverwriteUnreadableHistoryOrDiscardAFailedFavorite() throws {
        let store = openStore()
        let turn = record("Meant to keep")
        XCTAssertTrue(store.save(turn))
        let confirmed = store.removableUnstarredIDs
        let good = try Data(contentsOf: file)
        let corrupt = Data("unreadable".utf8)
        try corrupt.write(to: file)
        XCTAssertNil(store.deleteUnstarred(confirmedIDs: confirmed))
        XCTAssertEqual(try Data(contentsOf: file), corrupt)
        XCTAssertThrowsError(try store.favoritePhrasebookCopy())
        store.toggleFavorite(turn)
        XCTAssertEqual(store.failedHistoryEdits[turn.id], .setFavorite(true))
        try good.write(to: file)
        XCTAssertEqual(store.deleteUnstarred(confirmedIDs: confirmed), 0)
        XCTAssertEqual(try Data(contentsOf: file), good)
        store.retryHistoryEdit(.setFavorite(true), for: turn.id)
        XCTAssertEqual(openStore().records.first?.isFavorite, true)
    }

    func testHistorySearchMatchesEveryTermWithinOneBilingualRecordWithoutChangingHistory() throws {
        let station = TranslationRecord(sourceLanguage: "法语", targetLanguage: "中文", sourceText: "Au café de la gare", translatedText: "车站的咖啡馆在２楼。", isFavorite: true)
        let hotel = TranslationRecord(sourceLanguage: "法语", targetLanguage: "中文", sourceText: "Au café de l’hôtel", translatedText: "酒店的咖啡馆在２楼。")
        let store = openStore()
        XCTAssertTrue(store.save(station))
        XCTAssertTrue(store.save(hotel))
        let before = try Data(contentsOf: file)
        let reopened = openStore()
        func search(_ text: String) -> [TranslationRecord] { reopened.records.filter(HistoryQuery(text).matches) }
        XCTAssertEqual(search(" ２楼\nＣＡＦＥ \t车站  "), [station])
        XCTAssertEqual(search("2楼 hotel"), [hotel])
        XCTAssertEqual(search("酒店 gare"), [])
        XCTAssertEqual(search("2楼 2楼"), [hotel, station])
        XCTAssertEqual(search("  \n\u{3000}"), [hotel, station])
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    func testHistoryDaySectionsFollowTheLocalCalendarWithoutReorderingRecords() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai"))
        let locale = Locale(identifier: "zh_Hans_CN")
        func moment(_ year: Int, _ month: Int, _ day: Int, _ hour: Int, _ minute: Int) throws -> Date {
            try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute)))
        }
        func entry(_ text: String, at date: Date) -> TranslationRecord {
            TranslationRecord(sourceLanguage: "英语", targetLanguage: "中文", sourceText: text, translatedText: "测试", createdAt: date)
        }
        let now = try moment(2026, 11, 28, 9, 30)
        let tomorrow = entry("Clock moved back", at: try moment(2026, 11, 29, 8, 0))
        let morning = entry("Morning", at: try moment(2026, 11, 28, 9, 0))
        let midnight = entry("Midnight", at: try moment(2026, 11, 28, 0, 0))
        let lateYesterday = entry("Late", at: try moment(2026, 11, 27, 23, 59))
        let earlier = entry("Earlier", at: try moment(2026, 11, 20, 12, 0))
        let lastYear = entry("Last year", at: try moment(2025, 12, 31, 12, 0))
        let records = [tomorrow, morning, midnight, lateYesterday, earlier, lastYear]

        let sections = HistoryDaySection.sections(for: records, now: now, calendar: calendar, locale: locale)
        XCTAssertEqual(sections.map(\.records), [[tomorrow], [morning, midnight], [lateYesterday], [earlier], [lastYear]])
        XCTAssertEqual(sections.flatMap(\.records), records)
        XCTAssertEqual(Set(sections.map(\.id)).count, sections.count)
        XCTAssertEqual(sections[1].title, "今天")
        XCTAssertEqual(sections[2].title, "昨天")
        XCTAssertFalse(["今天", "昨天"].contains(sections[0].title))
        XCTAssertTrue(sections[0].title.contains("29"))
        XCTAssertTrue(sections[3].title.contains("20"))
        XCTAssertFalse(sections[3].title.contains("2026"))
        XCTAssertTrue(sections[4].title.contains("2025"))

        var western = calendar
        western.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let travelled = HistoryDaySection.sections(for: [morning, midnight, lateYesterday], now: now, calendar: western, locale: locale)
        XCTAssertEqual(travelled.map(\.records), [[morning, midnight, lateYesterday]])
        XCTAssertEqual(travelled.map(\.title), ["今天"])

        let unordered = HistoryDaySection.sections(for: [morning, lateYesterday, midnight], now: now, calendar: calendar, locale: locale)
        XCTAssertEqual(unordered.flatMap(\.records), [morning, lateYesterday, midnight])
        XCTAssertEqual(unordered.map(\.title), ["今天", "昨天", "今天"])
        XCTAssertEqual(Set(unordered.map(\.id)).count, 3)
        XCTAssertTrue(HistoryDaySection.sections(for: [], now: now, calendar: calendar, locale: locale).isEmpty)
    }

    func testRepeatedTranslationKeepsSeparateResultsAndFavoriteOwnership() throws {
        let store = openStore()
        let original = TranslationRecord(sourceLanguage: "英语", targetLanguage: "中文", sourceText: "Good morning", translatedText: "早上好", isFavorite: true)
        let revised = TranslationRecord(sourceLanguage: "英语", targetLanguage: "中文", sourceText: "Good morning", translatedText: "早安")

        XCTAssertTrue(store.save(original))
        XCTAssertTrue(store.save(revised))

        XCTAssertEqual(store.records, [revised, original])
        XCTAssertTrue(store.records[1].isFavorite)
        XCTAssertFalse(store.records[0].isFavorite)
        XCTAssertNotEqual(store.records[0].id, store.records[1].id)

        let reopened = openStore()
        XCTAssertEqual(reopened.records, [revised, original])
        let exported = String(decoding: try reopened.readableHistoryCopy().data, as: UTF8.self)
        XCTAssertTrue(exported.contains("译文：早安"))
        XCTAssertTrue(exported.contains("译文：早上好"))
    }

    func testHistoryRetainsTheLatestTwoHundredCompletions() throws {
        let store = openStore()
        for index in 0...TranslationHistoryFile.limit {
            XCTAssertTrue(store.save(record("source-\(index)")))
        }

        XCTAssertEqual(store.records.count, TranslationHistoryFile.limit)
        XCTAssertEqual(store.records.first?.sourceText, "source-\(TranslationHistoryFile.limit)")
        XCTAssertEqual(store.records.last?.sourceText, "source-1")
    }

    private func seedFullFavoriteHistory() throws -> [TranslationRecord] {
        let records = (0..<TranslationHistoryFile.limit).map { offset in
            TranslationRecord(sourceLanguage: "英语", targetLanguage: "中文", sourceText: "phrase-\(offset)", translatedText: "常用句",
                              createdAt: Date(timeIntervalSince1970: Double(500 - offset)), isFavorite: true)
        }
        try TranslationHistoryFile(directory: directory).replace(with: records)
        return records
    }

    func testFullHistoryOnlyEvictsTheOldestUnstarredRow() throws {
        var expected = try seedFullFavoriteHistory()
        let store = openStore()
        for index in [0, 1] {
            store.toggleFavorite(expected[index])
            expected[index].isFavorite = false
        }
        let new = record("New")
        XCTAssertTrue(store.save(new))
        expected.remove(at: 1)
        expected.insert(new, at: 0)
        XCTAssertEqual(openStore().records, expected)
    }

    func testFullFavoriteHistoryLeavesFileUntouchedUntilExplicitRetryCanFit() throws {
        var expected = try seedFullFavoriteHistory()
        let store = openStore()
        let before = try Data(contentsOf: file)
        let pending = TranslationRecord(sourceLanguage: "英语", targetLanguage: "中文", sourceText: "pending", translatedText: "待保存",
                                        createdAt: expected[1].createdAt.addingTimeInterval(-0.5))
        XCTAssertFalse(store.save(pending))
        store.retrySaving(pending)
        XCTAssertEqual(store.unsavedTurns, [pending.id: .fullOfFavorites])
        XCTAssertEqual(try Data(contentsOf: file), before)
        store.toggleFavorite(expected[0])
        expected[0].isFavorite = false
        store.retrySaving(pending)
        XCTAssertEqual(store.unsavedTurns, [pending.id: .outsideRetention])
        XCTAssertEqual(openStore().records, expected)
        let last = try XCTUnwrap(expected.last)
        store.toggleFavorite(last)
        XCTAssertFalse(store.records.contains(where: { $0.id == pending.id }))
        store.retrySaving(pending)
        store.retrySaving(pending)
        expected.removeLast()
        expected.insert(pending, at: 2)
        XCTAssertTrue(store.unsavedTurns.isEmpty)
        XCTAssertEqual(openStore().records, expected)
    }

    private func failFavoriteWrite(_ turn: TranslationRecord, in store: TranslationStore) throws {
        let original = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        store.toggleFavorite(turn)
        XCTAssertEqual(store.historyIssue, .notSaved)
        XCTAssertEqual(store.failedHistoryEdits[turn.id], .setFavorite(true))
        try FileManager.default.removeItem(at: file)
        try original.write(to: file)
    }

    func testFullHistorySkipsFailedFavoriteAndKeepsItAvailableForRetry() throws {
        var expected = try seedFullFavoriteHistory()
        let store = openStore()
        let oldest = expected.count - 1
        for index in [0, oldest] {
            store.toggleFavorite(expected[index])
            expected[index].isFavorite = false
        }
        let keep = expected[oldest]
        try failFavoriteWrite(keep, in: store)
        let incoming = record("New completion")
        XCTAssertTrue(store.save(incoming))
        expected[0] = incoming
        XCTAssertEqual(openStore().records, expected)
        XCTAssertEqual(store.failedHistoryEdits[keep.id], .setFavorite(true))
        store.retryHistoryEdit(.setFavorite(true), for: keep.id)
        expected[oldest].isFavorite = true
        XCTAssertEqual(openStore().records, expected)
        XCTAssertTrue(store.failedHistoryEdits.isEmpty)
    }

    func testFullProtectedHistoryDoesNotWriteUntilUserReleasesASlotAndRetries() throws {
        var expected = try seedFullFavoriteHistory()
        let store = openStore()
        let oldest = expected.count - 1
        store.toggleFavorite(expected[oldest])
        expected[oldest].isFavorite = false
        let keep = expected[oldest]
        try failFavoriteWrite(keep, in: store)
        let original = try Data(contentsOf: file)
        let incoming = record("Retry without translating again")
        XCTAssertFalse(store.save(incoming))
        store.retrySaving(incoming)
        XCTAssertEqual(store.unsavedTurns[incoming.id], .pendingFavorites)
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertTrue(store.removableUnstarredIDs.isEmpty)
        store.dismissHistoryEdit(for: keep.id)
        XCTAssertEqual(try Data(contentsOf: file), original)
        XCTAssertEqual(store.removableUnstarredIDs, [keep.id])
        store.retrySaving(incoming)
        expected.removeLast()
        expected.insert(incoming, at: 0)
        XCTAssertEqual(openStore().records, expected)
        XCTAssertTrue(store.unsavedTurns.isEmpty)
    }

    @available(iOS 18, *)
    func testFailedTurnCanBeSavedFromItsCardWithoutRetranslatingOrInterruptingPlayback() throws {
        let older = record("Existing", favorite: true)
        XCTAssertTrue(openStore().save(older))
        let corrupt = Data("unreadable".utf8)
        try corrupt.write(to: file)
        let store = openStore()
        let output = RecordingSpeechOutput()
        let model = TranslationViewModel(store: store, speechOutput: output, credentialService: UUID().uuidString)
        model.updateConfiguration { $0.service = .system; $0.sourceLanguage = "英语"; $0.targetLanguage = "中文" }
        model.updateScenePhase(.active)
        model.sourceText = "Good morning"
        model.translateNow()
        let job = try XCTUnwrap(model.deviceRequest)
        model.finishDeviceRequest(job, result: .success(.init("早上好")))
        let turn = try XCTUnwrap(model.turns.first)
        XCTAssertEqual(store.unsavedTurns, [turn.id: .unreadable])
        model.toggleSpeech(turn)
        model.sourceText = "Next draft"
        store.retrySaving(turn)
        XCTAssertEqual(try Data(contentsOf: file), corrupt)
        XCTAssertTrue(store.records.isEmpty)

        let newer = TranslationRecord(sourceLanguage: "英语", targetLanguage: "中文", sourceText: "Later", translatedText: "后来", createdAt: turn.createdAt.addingTimeInterval(60))
        try JSONEncoder().encode([newer, older]).write(to: file)
        store.reloadHistory()
        XCTAssertEqual(store.records, [newer, older])
        store.retrySaving(turn)
        store.retrySaving(turn)
        XCTAssertTrue(store.unsavedTurns.isEmpty)
        XCTAssertEqual(openStore().records, [newer, turn, older])
        XCTAssertEqual(model.turns, [turn])
        XCTAssertEqual(model.sourceText, "Next draft")
        XCTAssertNil(model.activeDeviceRequest)
        XCTAssertEqual(model.speakingTurnID, turn.id)
        XCTAssertEqual(output.turns, [turn])
        model.stopSpeaking()
    }

    func testFailedWriteRetriesDoNotSurviveOptOutClearOrRelaunch() throws {
        let store = openStore()
        let existing = record("Existing")
        XCTAssertTrue(store.save(existing))
        let saved = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        let failed = record("Failed write")
        XCTAssertFalse(store.save(failed))
        XCTAssertEqual(store.unsavedTurns[failed.id], .writeFailed)
        XCTAssertTrue(openStore().unsavedTurns.isEmpty)
        store.keepsHistory = false
        let privateTurn = record("Do not save")
        XCTAssertTrue(store.save(privateTurn))
        store.keepsHistory = true
        try FileManager.default.removeItem(at: file)
        try saved.write(to: file)
        store.retrySaving(failed)
        store.retrySaving(privateTurn)
        XCTAssertEqual(openStore().records, [existing])
        XCTAssertTrue(store.unsavedTurns.isEmpty)

        try Data("unreadable".utf8).write(to: file)
        store.reloadHistory()
        XCTAssertFalse(store.save(failed))
        let model = TranslationViewModel(store: store, credentialService: UUID().uuidString)
        model.clearConversation()
        XCTAssertTrue(store.unsavedTurns.isEmpty)
        XCTAssertFalse(store.save(failed))
        store.deleteAll()
        store.retrySaving(failed)
        XCTAssertTrue(store.unsavedTurns.isEmpty)
        XCTAssertTrue(openStore().records.isEmpty)
    }

    func testRetryDoesNotDisplaceNewerRecordsOrOverwriteAnAlreadySavedFavorite() throws {
        let turn = record("Original")
        let store = openStore()
        XCTAssertTrue(store.save(record("Seed")))
        try Data("unreadable".utf8).write(to: file)
        store.reloadHistory()
        XCTAssertFalse(store.save(turn))
        let newer = (1...TranslationHistoryFile.limit).map { offset in
            TranslationRecord(sourceLanguage: "英语", targetLanguage: "中文", sourceText: "Newer", translatedText: "新", createdAt: turn.createdAt.addingTimeInterval(Double(offset)))
        }.reversed()
        let full = Array(newer)
        try JSONEncoder().encode(full).write(to: file)
        store.retrySaving(turn)
        XCTAssertEqual(store.unsavedTurns[turn.id], .outsideRetention)
        XCTAssertEqual(openStore().records, full)

        var favorite = turn
        favorite.isFavorite = true
        try JSONEncoder().encode([favorite]).write(to: file)
        store.retrySaving(turn)
        XCTAssertTrue(store.unsavedTurns.isEmpty)
        XCTAssertEqual(openStore().records, [favorite])
    }

    func testUnreadableCurrentFileNeverFallsBackToStaleDefaults() throws {
        let store = openStore()
        XCTAssertTrue(store.save(record("current")))
        let original = try Data(contentsOf: file)
        let corrupt = Data("unreadable".utf8)
        try corrupt.write(to: file)
        defaults.set(try JSONEncoder().encode([record("stale")]), forKey: key)
        let reopened = openStore()
        XCTAssertEqual(reopened.historyIssue, .unreadable)
        XCTAssertTrue(reopened.records.isEmpty)
        XCTAssertFalse(reopened.save(record("new")))
        XCTAssertEqual(try Data(contentsOf: file), corrupt)
        XCTAssertNotNil(defaults.object(forKey: key))
        try original.write(to: file)
        reopened.reloadHistory()
        XCTAssertNil(reopened.historyIssue)
        XCTAssertEqual(reopened.records.map(\.sourceText), ["current"])
        XCTAssertNil(defaults.object(forKey: key))
    }

    func testFailedHistoryEditsRetryOnlyTheChosenIDAgainstFreshRecords() throws {
        let store = openStore()
        let first = record("Repeated")
        let second = record("Repeated")
        XCTAssertTrue(store.save(first))
        XCTAssertTrue(store.save(second))
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        store.toggleFavorite(first)
        store.delete(second)
        store.retryHistoryEdit(.delete, for: second.id)
        XCTAssertEqual(store.failedHistoryEdits, [first.id: .setFavorite(true), second.id: .delete])
        XCTAssertEqual(store.records, [second, first])

        try FileManager.default.removeItem(at: file)
        let newer = record("Added since the first attempt", favorite: true)
        let restored = [newer, second, first]
        let bytes = try JSONEncoder().encode(restored)
        try bytes.write(to: file)
        store.reloadHistory()
        store.retryHistoryEdit(.delete, for: first.id)
        XCTAssertEqual(store.records, restored)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
        XCTAssertTrue(openStore().failedHistoryEdits.isEmpty)

        store.retryHistoryEdit(.setFavorite(true), for: first.id)
        var favorite = first
        favorite.isFavorite = true
        XCTAssertEqual(openStore().records, [newer, second, favorite])
        XCTAssertEqual(store.failedHistoryEdits, [second.id: .delete])
        store.retryHistoryEdit(.delete, for: second.id)
        store.retryHistoryEdit(.delete, for: second.id)
        XCTAssertEqual(openStore().records, [newer, favorite])
        XCTAssertTrue(store.failedHistoryEdits.isEmpty)
    }

    func testDismissedOrAlreadyAppliedHistoryEditsNeverReplay() throws {
        let store = openStore()
        let favorite = record("Keep", favorite: true)
        let deleted = record("Removed before retry")
        let ignored = record("User dismissed deletion")
        for turn in [favorite, deleted, ignored] { XCTAssertTrue(store.save(turn)) }
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        store.toggleFavorite(favorite)
        store.delete(deleted)
        store.delete(ignored)
        store.dismissHistoryEdit(for: ignored.id)
        XCTAssertEqual(store.failedHistoryEdits, [favorite.id: .setFavorite(false), deleted.id: .delete])

        var updated = favorite
        updated.isFavorite = false
        let restored = [ignored, updated]
        let encoder = JSONEncoder()
        encoder.outputFormatting = .prettyPrinted
        let bytes = try encoder.encode(restored)
        try FileManager.default.removeItem(at: file)
        try bytes.write(to: file)
        store.retryHistoryEdit(.setFavorite(false), for: favorite.id)
        store.retryHistoryEdit(.delete, for: deleted.id)
        store.retryHistoryEdit(.delete, for: ignored.id)
        XCTAssertTrue(store.failedHistoryEdits.isEmpty)
        XCTAssertNil(store.historyIssue)
        XCTAssertEqual(store.records, restored)
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }

    func testFailedMigrationKeepsLegacyForRetryAndFailedEditDoesNotPublish() throws {
        let legacy = [record("existing")]
        let bytes = try JSONEncoder().encode(legacy)
        defaults.set(bytes, forKey: key)
        let obstruction = directory.deletingLastPathComponent().appendingPathComponent(directory.lastPathComponent, isDirectory: false)
        try Data().write(to: obstruction)
        let store = openStore()
        XCTAssertNotNil(store.historyIssue)
        XCTAssertEqual(defaults.data(forKey: key), bytes)
        try FileManager.default.removeItem(at: obstruction)
        store.reloadHistory()
        XCTAssertNil(store.historyIssue)
        XCTAssertEqual(store.records, legacy)
        let saved = try Data(contentsOf: file)
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        store.toggleFavorite(legacy[0])
        XCTAssertEqual(store.historyIssue, .notSaved)
        XCTAssertEqual(store.records, legacy)
        store.deleteAll()
        XCTAssertEqual(store.historyIssue, .notDeleted)
        XCTAssertEqual(store.records, legacy)
        try FileManager.default.removeItem(at: file)
        try saved.write(to: file)
        store.reloadHistory()
        XCTAssertEqual(store.records, legacy)
    }
}
