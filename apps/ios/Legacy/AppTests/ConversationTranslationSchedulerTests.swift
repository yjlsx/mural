import XCTest
import MuralCore
@testable import Mural

@MainActor
final class ConversationTranslationSchedulerTests: XCTestCase {
    func testAtMostTwoRequestsRunConcurrently() async {
        let api = ControlledConversationAPI()
        let scheduler = ConversationTranslationScheduler(api: api)
        defer { scheduler.cancelAll(); api.cleanup() }
        let session = UUID()
        for index in 0..<4 {
            XCTAssertTrue(scheduler.enqueue(segment: conversationSegment(index, sessionID: session), targets: [.zh], configuration: .init(), apiKey: "fixture"))
        }
        await settleConversationTasks()
        XCTAssertEqual(api.requests.map(\.text), ["source 0", "source 1"])
        api.complete(0)
        await settleConversationTasks()
        XCTAssertEqual(api.requests.map(\.text), ["source 0", "source 1", "source 2"])
    }

    func testThirtyWaitingSegmentsRemainBounded() async {
        let api = ControlledConversationAPI()
        let scheduler = ConversationTranslationScheduler(api: api)
        defer { scheduler.cancelAll(); api.cleanup() }
        let session = UUID()
        for index in 0..<32 {
            XCTAssertTrue(scheduler.enqueue(segment: conversationSegment(index, sessionID: session), targets: [.zh], configuration: .init(), apiKey: "fixture"))
        }
        XCTAssertFalse(scheduler.enqueue(segment: conversationSegment(32, sessionID: session), targets: [.zh], configuration: .init(), apiKey: "fixture"))
        await settleConversationTasks()
        XCTAssertEqual(api.requests.count, 2)
    }

    func testMultiTargetSegmentCannotExceedWaitingSegmentLimit() async {
        let api = ControlledConversationAPI()
        let scheduler = ConversationTranslationScheduler(api: api)
        defer { scheduler.cancelAll(); api.cleanup() }
        let session = UUID()
        for index in 0..<32 {
            XCTAssertTrue(scheduler.enqueue(segment: conversationSegment(index, sessionID: session), targets: [.zh], configuration: .init(), apiKey: "fixture"))
        }
        XCTAssertFalse(scheduler.enqueue(segment: conversationSegment(32, sessionID: session), targets: [.zh, .ja], configuration: .init(), apiKey: "fixture"))
        await settleConversationTasks()
        XCTAssertEqual(api.requests.count, 2)
    }

    func testLanguageFanOutDeduplicatesTargetsAndSkipsSource() async {
        let api = ControlledConversationAPI()
        let scheduler = ConversationTranslationScheduler(api: api)
        defer { scheduler.cancelAll(); api.cleanup() }
        let config = TranslationConfiguration(baseURL: "https://example.com/custom/v1", model: "owner-model")
        XCTAssertTrue(scheduler.enqueue(segment: conversationSegment(0, sessionID: UUID()), targets: [.zh, .en, .ja, .zh], configuration: config, apiKey: "fixture"))
        await settleConversationTasks()
        XCTAssertEqual(api.requests.map { $0.configuration.targetLanguage }, ["中文", "日语"])
        XCTAssertEqual(api.requests.map { $0.configuration.sourceLanguage }, ["英语", "英语"])
        XCTAssertTrue(api.requests.allSatisfy { $0.configuration.baseURL == "https://example.com/custom/v1" && $0.configuration.model == "owner-model" })
    }

    func testOneFailureDoesNotOverwriteAnotherSuccessOrRetryAutomatically() async {
        let api = ControlledConversationAPI()
        let scheduler = ConversationTranslationScheduler(api: api)
        defer { scheduler.cancelAll(); api.cleanup() }
        var outcomes: [ConversationLanguage: ConversationTranslationStatus] = [:]
        scheduler.onUpdate = { _, update in outcomes[update.targetLanguage] = update.status }
        _ = scheduler.enqueue(segment: conversationSegment(0, sessionID: UUID()), targets: [.zh, .ja], configuration: .init(), apiKey: "fixture")
        await settleConversationTasks()
        api.complete(0, text: "你好")
        api.fail(1)
        await settleConversationTasks()
        XCTAssertEqual(outcomes[.zh], .completed)
        XCTAssertEqual(outcomes[.ja], .failed)
        XCTAssertEqual(api.requests.count, 2)
    }

    func testManualRetryDoesNotDuplicateActiveRequest() async {
        let api = ControlledConversationAPI()
        let scheduler = ConversationTranslationScheduler(api: api)
        defer { scheduler.cancelAll(); api.cleanup() }
        let segment = conversationSegment(0, sessionID: UUID())
        XCTAssertTrue(scheduler.retry(segment: segment, target: .zh, configuration: .init(), apiKey: "fixture"))
        XCTAssertFalse(scheduler.retry(segment: segment, target: .zh, configuration: .init(), apiKey: "fixture"))
        await settleConversationTasks()
        XCTAssertEqual(api.requests.count, 1)
    }
}
