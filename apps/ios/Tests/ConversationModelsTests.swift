import XCTest
@testable import MuralCore

final class ConversationModelsTests: XCTestCase {
    func testRecordRoundTripPreservesIndependentTargetStatuses() throws {
        let session = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let record = ConversationRecord(
            segment: TranscriptSegment(id: ConversationSegmentID(sessionID: session, sequence: 4), speakerID: "2", languageCode: "en", text: "Hello", startMS: 100, endMS: 400),
            translations: [
                ConversationTranslation(targetLanguage: .zh, status: .completed, text: "你好"),
                ConversationTranslation(targetLanguage: .ja, status: .failed, errorMessage: "请求失败")
            ],
            speakerName: "Alex",
            createdAt: Date(timeIntervalSince1970: 100),
            playbackStatus: .spoken
        )
        let decoded = try JSONDecoder().decode(ConversationRecord.self, from: JSONEncoder().encode(record))
        XCTAssertEqual(decoded, record)
        XCTAssertEqual(decoded.id.sessionID, session)
        XCTAssertEqual(decoded.id.sequence, 4)
        XCTAssertEqual(decoded.segment.speakerID, "2")
        XCTAssertEqual(decoded.translations.map(\.status), [.completed, .failed])
        XCTAssertEqual(decoded.translations.map(\.text), ["你好", nil])
    }

    func testIncompleteTextCannotBecomePersistedTranslation() throws {
        let translation = ConversationTranslation(targetLanguage: .zh, status: .translating, text: "partial")
        XCTAssertNil(translation.text)
        let payload = Data(#"{"targetLanguage":"zh","status":"translating","text":"partial"}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(ConversationTranslation.self, from: payload).text)
        XCTAssertNil(ConversationTranslation(targetLanguage: .zh, status: .completed, text: " \n ").text)
    }

    func testCurrentPartialUpdateDoesNotReplaceCompleteText() {
        let partial = ConversationTranslationUpdate(targetLanguage: .zh, status: .translating, text: "unfinished", partialText: "你")
        XCTAssertNil(partial.text)
        XCTAssertEqual(partial.partialText, "你")
        let completed = ConversationTranslationUpdate(targetLanguage: .zh, status: .completed, text: "你好", partialText: "obsolete")
        XCTAssertEqual(completed.text, "你好")
        XCTAssertNil(completed.partialText)
    }

    func testCurrentSessionSelectionFiltersOldHistoryAndRestoresSourceOrder() {
        let old = UUID(uuidString: "00000000-0000-0000-0000-000000000010")!
        let current = UUID(uuidString: "00000000-0000-0000-0000-000000000020")!
        func record(_ session: UUID, _ sequence: Int, _ text: String) -> ConversationRecord {
            ConversationRecord(segment: TranscriptSegment(id: ConversationSegmentID(sessionID: session, sequence: sequence), speakerID: "1", languageCode: "en", text: text))
        }
        let records = [record(current, 2, "third"), record(old, 0, "old"), record(current, 0, "first"), record(current, 1, "second")]

        XCTAssertEqual(ConversationRecordSelection.currentSession(records, sessionID: current).map { $0.segment.text }, ["first", "second", "third"])
        XCTAssertTrue(ConversationRecordSelection.currentSession(records, sessionID: nil).isEmpty)
    }
}
