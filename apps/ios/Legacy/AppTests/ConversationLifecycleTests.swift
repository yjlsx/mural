import XCTest
import MuralCore
@testable import Mural

@MainActor
final class ConversationLifecycleTests: XCTestCase {
    private var suite: String!
    private var store: TranslationStore!
    private var api: ControlledConversationAPI!
    private var transport: TestConversationTransport!
    private var player: TestConversationPlayer!
    private var model: ConversationViewModel!

    override func setUp() async throws {
        suite = "mural-conversation-lifecycle-\(UUID())"
        store = TranslationStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite)))
        api = ControlledConversationAPI()
        transport = TestConversationTransport()
        player = TestConversationPlayer()
        model = ConversationViewModel(store: store, api: api, transport: transport, player: player, credentialReader: { _ in "fixture" })
    }

    override func tearDown() async throws {
        model.interrupt(reason: "Test cleanup")
        api.cleanup()
        await settleConversationTasks()
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    func testInvalidSettingsDoNotRequestPermissionOrNetwork() async {
        let invalid = ConversationViewModel(store: store, api: api, transport: transport, player: player, credentialReader: { _ in nil })
        await invalid.start()
        XCTAssertEqual(invalid.state, .failed)
        XCTAssertTrue(transport.sessions.isEmpty)
        XCTAssertTrue(api.requests.isEmpty)
    }

    func testConfirmedSourceIsSavedBeforeTranslationCompletes() async throws {
        await model.start()
        try transport.commit()
        XCTAssertEqual(store.conversationRecords.first?.segment.text, "Hello")
        XCTAssertNil(store.conversationRecords.first?.translations.first?.text)
        await settleConversationTasks()
        XCTAssertEqual(api.requests.count, 1)
    }

    func testUnknownLanguagePreservesOriginalWithoutRequest() async throws {
        await model.start()
        try transport.commit(language: "unknown")
        await settleConversationTasks()
        XCTAssertEqual(store.conversationRecords.first?.segment.text, "Hello")
        XCTAssertTrue(store.conversationRecords.first?.translations.isEmpty == true)
        XCTAssertTrue(api.requests.isEmpty)
    }

    func testSameLanguageDifferentSpeakersStayDistinct() async throws {
        await model.start()
        try transport.commit(speaker: "1")
        try transport.commit(speaker: "2")
        XCTAssertEqual(model.records.reversed().map { $0.segment.speakerID }, ["1", "2"])
        XCTAssertEqual(Set(model.records.map(\.id)).count, 2)
    }

    func testManualRetryDoesNotRepeatSuccessOrActiveRequest() async throws {
        await model.start()
        try transport.commit()
        await settleConversationTasks()
        transport.emit("{\"finished\":true}")
        let id = try XCTUnwrap(model.records.first?.id)
        model.retry(id: id, target: .zh)
        XCTAssertEqual(api.requests.count, 1)
        api.fail(0)
        await settleConversationTasks()
        model.retry(id: id, target: .zh)
        await settleConversationTasks()
        XCTAssertEqual(api.requests.count, 2)
        api.complete(1, text: "你好")
        await settleConversationTasks()
        model.retry(id: id, target: .zh)
        await settleConversationTasks()
        XCTAssertEqual(api.requests.count, 2)
        XCTAssertEqual(model.records.first?.translations.first?.text, "你好")
    }

    func testOutOfOrderCompletionsSpeakInSourceOrder() async throws {
        await model.start()
        try transport.commit(text: "First")
        try transport.commit(text: "Second")
        await settleConversationTasks()
        api.complete(1, text: "第二句")
        await settleConversationTasks()
        XCTAssertTrue(player.played.isEmpty)
        api.complete(0, text: "第一句")
        await settleConversationTasks()
        XCTAssertEqual(player.played.map(\.text), ["第一句"])
        player.complete(0)
        XCTAssertEqual(player.played.map(\.text), ["第一句", "第二句"])
        XCTAssertTrue(transport.capturing)
    }

    func testFailedFirstTranslationDoesNotBlockSecondSpeech() async throws {
        await model.start()
        try transport.commit(text: "First")
        try transport.commit(text: "Second")
        await settleConversationTasks()
        api.complete(1, text: "第二句")
        api.fail(0)
        await settleConversationTasks()
        XCTAssertEqual(player.played.map(\.text), ["第二句"])
    }

    func testGracefulStopKeepsDrainTranslationsButNeverRestartsSpeech() async throws {
        await model.start()
        try transport.commit(text: "First")
        await model.stop()
        XCTAssertEqual(model.state, .finishing)
        try transport.commit(text: "Drain")
        transport.emit("{\"finished\":true}")
        await settleConversationTasks()
        api.complete(0, text: "第一句")
        api.complete(1, text: "最后一句")
        await settleConversationTasks()
        XCTAssertEqual(model.state, .ended)
        XCTAssertEqual(model.records.count, 2)
        XCTAssertTrue(model.records.allSatisfy { $0.translations.first?.status == .completed })
        XCTAssertTrue(player.played.isEmpty)
        XCTAssertFalse(transport.capturing)
    }

    func testBackgroundCancelsLateTranslationAndSpeechCallbacks() async throws {
        await model.start()
        try transport.commit()
        await settleConversationTasks()
        model.interrupt(reason: "后台中断")
        api.complete(0, text: "不应保存")
        await settleConversationTasks()
        XCTAssertEqual(model.records.first?.translations.first?.status, .cancelled)
        XCTAssertNil(model.records.first?.translations.first?.text)
        XCTAssertTrue(player.played.isEmpty)
        XCTAssertFalse(transport.capturing)
    }

    func testRestartRejectsOldSessionResults() async throws {
        await model.start()
        let oldSession = try XCTUnwrap(transport.sessions.last)
        try transport.commit(text: "Old")
        await settleConversationTasks()
        model.interrupt(reason: "重启")
        await model.start()
        transport.emit("{\"tokens\":[{\"text\":\"stale\",\"is_final\":true},{\"text\":\"<end>\",\"is_final\":true}]}", sessionID: oldSession)
        api.complete(0, text: "旧结果")
        await settleConversationTasks()
        XCTAssertEqual(model.records.map { $0.segment.text }, ["Old"])
        XCTAssertNil(model.records.first?.translations.first?.text)
        XCTAssertEqual(model.state, .listening)
    }

    func testNewSessionDoesNotDisplayRecordsFromPreviousSession() async throws {
        await model.start()
        try transport.commit(text: "Old")
        let oldSession = try XCTUnwrap(model.displayedSessionID)
        model.interrupt(reason: "重启")
        await model.start()
        let newSession = try XCTUnwrap(model.displayedSessionID)

        XCTAssertNotEqual(newSession, oldSession)
        XCTAssertEqual(model.records.filter { $0.id.sessionID == newSession }.count, 0)
        XCTAssertEqual(model.records.filter { $0.id.sessionID == oldSession }.count, 1)
    }

    func testDeletedHistoryIsNotResurrectedByCompletion() async throws {
        await model.start()
        try transport.commit()
        await settleConversationTasks()
        store.deleteAllConversationRecords()
        api.complete(0)
        await settleConversationTasks()
        XCTAssertTrue(store.conversationRecords.isEmpty)
        XCTAssertTrue(model.records.isEmpty)
        XCTAssertTrue(model.partialTranslations.isEmpty)
        XCTAssertTrue(player.played.isEmpty)
    }

    func testDeletingSpeakingRecordStopsItAndPlaysNextRetainedRecord() async throws {
        await model.start()
        try transport.commit(text: "First")
        try transport.commit(text: "Second")
        await settleConversationTasks()
        api.complete(0, text: "第一句")
        api.complete(1, text: "第二句")
        await settleConversationTasks()
        let first = try XCTUnwrap(model.records.last?.id)
        let second = try XCTUnwrap(model.records.first?.id)
        model.deleteRecord(id: first)
        await settleConversationTasks()
        XCTAssertEqual(model.records.map(\.id), [second])
        XCTAssertEqual(model.records.first?.playbackStatus, .speaking)
        XCTAssertEqual(player.currentItem?.segmentID, second)
        player.complete(0)
        XCTAssertEqual(model.records.first?.playbackStatus, .speaking)
        XCTAssertEqual(player.currentItem?.segmentID, second)
        player.complete(1)
        XCTAssertEqual(model.records.first?.playbackStatus, .spoken)
        XCTAssertTrue(transport.capturing)
    }

    func testDeletingAllHistoryDirectlyStopsCurrentSpeechWithoutEndingCapture() async throws {
        await model.start()
        try transport.commit()
        await settleConversationTasks()
        api.complete(0, text: "你好")
        await settleConversationTasks()
        XCTAssertEqual(model.records.first?.playbackStatus, .speaking)
        store.deleteAllConversationRecords()
        await settleConversationTasks()
        XCTAssertTrue(model.records.isEmpty)
        XCTAssertNil(player.currentItem)
        player.complete(0)
        XCTAssertTrue(model.records.isEmpty)
        XCTAssertTrue(transport.capturing)
        XCTAssertEqual(model.state, .listening)
    }

    func testStoppingSpeechKeepsConversationListeningAndHistory() async throws {
        await model.start()
        try transport.commit()
        await settleConversationTasks()
        api.complete(0, text: "你好")
        await settleConversationTasks()

        XCTAssertEqual(model.records.first?.playbackStatus, .speaking)
        model.stopSpeaking()
        await settleConversationTasks()

        XCTAssertEqual(model.state, .listening)
        XCTAssertEqual(model.records.first?.playbackStatus, .cancelled)
        XCTAssertEqual(model.records.first?.segment.text, "Hello")
        XCTAssertNil(model.errorMessage)
        XCTAssertTrue(transport.capturing)
    }

    func testDeletingQueuedRecordReleasesSpeechCapacityImmediately() async throws {
        await model.start()
        try transport.commit(text: "First")
        try transport.commit(text: "Second")
        await settleConversationTasks()
        api.complete(0, text: String(repeating: "x", count: 1000))
        api.complete(1, text: String(repeating: "y", count: 1000))
        await settleConversationTasks()
        let second = try XCTUnwrap(model.records.first?.id)
        model.deleteRecord(id: second)
        try transport.commit(text: "Third")
        await settleConversationTasks()
        api.complete(2, text: String(repeating: "z", count: 1000))
        await settleConversationTasks()
        XCTAssertEqual(model.records.first?.playbackStatus, .queued)
        player.complete(0)
        XCTAssertEqual(model.records.first?.playbackStatus, .speaking)
        XCTAssertEqual(player.played.count, 2)
        XCTAssertEqual(player.played.last?.text, String(repeating: "z", count: 1000))
    }

    func testPartialTranslationIsNeverPersistedOrSpoken() async throws {
        await model.start()
        try transport.commit()
        await settleConversationTasks()
        api.requests[0].partial?("未完成")
        XCTAssertEqual(model.partialTranslations.values.first, "未完成")
        XCTAssertNil(store.conversationRecords.first?.translations.first?.text)
        XCTAssertTrue(player.played.isEmpty)
        api.complete(0, text: "完整译文")
        await settleConversationTasks()
        XCTAssertTrue(model.partialTranslations.isEmpty)
        XCTAssertEqual(store.conversationRecords.first?.translations.first?.text, "完整译文")
    }

    func testLongSessionReleasesCompletedTrackingAndEvictedPartials() async throws {
        store.conversationPreferences.playbackLanguage = nil
        await model.start()
        for index in 0..<500 {
            try transport.commit(text: "source \(index)")
            await settleConversationTasks()
            api.complete(index)
            await settleConversationTasks()
        }
        XCTAssertEqual(model.records.count, 200)
        XCTAssertEqual(model.records.first?.segment.text, "source 499")
        XCTAssertEqual(model.records.last?.segment.text, "source 300")
        XCTAssertTrue(model.partialTranslations.isEmpty)
    }

    func testDrainTimeoutPreservesCommittedHistory() async throws {
        var timeout: CheckedContinuation<Void, Error>?
        let timed = ConversationViewModel(store: store, api: api, transport: transport, player: player, credentialReader: { _ in "fixture" }, sleep: { _ in
            try await withCheckedThrowingContinuation { timeout = $0 }
        })
        await timed.start()
        try transport.commit()
        await timed.stop()
        await settleConversationTasks()
        timeout?.resume(); timeout = nil
        await settleConversationTasks()
        XCTAssertEqual(timed.state, .ended)
        XCTAssertFalse(transport.capturing)
        XCTAssertEqual(store.conversationRecords.first?.segment.text, "Hello")
        timed.interrupt(reason: "Test cleanup")
    }

    func testDrainDeadlineIncludesBlockedPCMSend() async throws {
        var deadline: CheckedContinuation<Void, Error>?
        var finish: CheckedContinuation<Void, Error>?
        let timed = ConversationViewModel(store: store, api: api, transport: transport, player: player, credentialReader: { _ in "fixture" }, sleep: { _ in
            try await withCheckedThrowingContinuation { deadline = $0 }
        })
        transport.finish = { try await withCheckedThrowingContinuation { finish = $0 } }
        await timed.start()
        try transport.commit()
        let stop = Task { await timed.stop() }
        await settleConversationTasks()
        deadline?.resume(); deadline = nil
        await settleConversationTasks()
        XCTAssertEqual(timed.state, .ended)
        XCTAssertFalse(transport.capturing)
        finish?.resume(throwing: CancellationError()); finish = nil
        await stop.value
        XCTAssertEqual(store.conversationRecords.first?.segment.text, "Hello")
        timed.interrupt(reason: "Test cleanup")
    }

    func testRepeatedStopDoesNotCancelDrain() async throws {
        await model.start()
        try transport.commit()
        await model.stop()
        await model.stop()
        XCTAssertEqual(model.state, .finishing)
        transport.emit("{\"finished\":true}")
        await settleConversationTasks()
        api.complete(0, text: "你好")
        await settleConversationTasks()
        XCTAssertEqual(model.state, .ended)
        XCTAssertEqual(model.records.first?.translations.first?.status, .completed)
        XCTAssertTrue(player.played.isEmpty)
    }

    func testFullTranslationQueuePreservesOriginalForManualRetry() async throws {
        await model.start()
        for index in 0..<33 { try transport.commit(text: "source \(index)") }
        XCTAssertEqual(model.records.count, 33)
        XCTAssertEqual(model.records.first?.segment.text, "source 32")
        XCTAssertEqual(model.records.first?.translations.first?.status, .manualRequired)
        await settleConversationTasks()
        XCTAssertEqual(api.requests.count, 2)
    }
}
