import XCTest
@testable import MuralCore

final class SonioxTranscriptDecoderTests: XCTestCase {
    private let session = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!

    private func token(_ text: String, final: Bool = true, speaker: String? = "1", language: String? = "en") -> [String: Any] {
        var result: [String: Any] = ["text": text, "is_final": final, "start_ms": 100, "end_ms": 200, "confidence": 0.97]
        if let speaker { result["speaker"] = speaker }
        if let language { result["language"] = language }
        return result
    }

    private func message(_ tokens: [[String: Any]], finished: Bool = false) throws -> Data {
        try JSONSerialization.data(withJSONObject: ["tokens": tokens, "finished": finished, "final_audio_proc_ms": 200, "total_audio_proc_ms": 250])
    }

    func testNonFinalReplacesPreviousProvisional() throws {
        var decoder = SonioxTranscriptDecoder(sessionID: session)
        let first = try decoder.consume(message: message([token("Hel", final: false)]))
        let second = try decoder.consume(message: message([token("Hello", final: false)]))
        XCTAssertTrue(first.segments.isEmpty)
        XCTAssertTrue(second.segments.isEmpty)
        XCTAssertEqual(first.currentSpans.map(\.text), ["Hel"])
        XCTAssertEqual(second.currentSpans.map(\.text), ["Hello"])
    }

    func testFinalTokensAcrossMessagesCommitAtEndMarker() throws {
        var decoder = SonioxTranscriptDecoder(sessionID: session)
        XCTAssertTrue(try decoder.consume(message: message([token("Hello")])).segments.isEmpty)
        XCTAssertTrue(try decoder.consume(message: message([token(" world")])).segments.isEmpty)
        let update = try decoder.consume(message: message([token("<end>")]))
        XCTAssertEqual(update.segments.map(\.text), ["Hello world"])
        XCTAssertEqual(update.segments.first?.id, ConversationSegmentID(sessionID: session, sequence: 0))
        XCTAssertEqual(update.segments.first?.startMS, 100)
        XCTAssertEqual(update.segments.first?.endMS, 200)
        XCTAssertTrue(update.currentSpans.isEmpty)
    }

    func testEndTimeKeepsMaximumAcrossFinalTokensAndMissingTimestamps() throws {
        var decoder = SonioxTranscriptDecoder(sessionID: session)
        var first = token("Hello")
        first.removeValue(forKey: "end_ms")
        _ = try decoder.consume(message: message([first]))
        var later = token(" world")
        later["end_ms"] = 500
        _ = try decoder.consume(message: message([later]))
        var earlier = token("!")
        earlier["end_ms"] = 300
        let update = try decoder.consume(message: message([earlier, token("<end>")]))
        XCTAssertEqual(update.segments.first?.text, "Hello world!")
        XCTAssertEqual(update.segments.first?.startMS, 100)
        XCTAssertEqual(update.segments.first?.endMS, 500)
    }

    func testSpeakerAndLanguageChangesSplitSegments() throws {
        var decoder = SonioxTranscriptDecoder(sessionID: session)
        let update = try decoder.consume(message: message([
            token("Hello", speaker: "1"), token("Good day", speaker: "2"),
            token("你好", speaker: "2", language: "zh"), token("<end>")
        ]))
        XCTAssertEqual(update.segments.map(\.text), ["Hello", "Good day", "你好"])
        XCTAssertEqual(update.segments.map(\.speakerID), ["1", "2", "2"])
        XCTAssertEqual(update.segments.map(\.languageCode), ["en", "en", "zh"])
        XCTAssertEqual(update.segments.map { $0.id.sequence }, [0, 1, 2])
    }

    func testFinishedFlushesOnlyConfirmedText() throws {
        var decoder = SonioxTranscriptDecoder(sessionID: session)
        _ = try decoder.consume(message: message([token("Hello"), token(" unconfirmed", final: false)]))
        let update = try decoder.consume(message: Data(#"{"finished":true}"#.utf8))
        XCTAssertEqual(update.segments.map(\.text), ["Hello"])
        XCTAssertTrue(update.currentSpans.isEmpty)
        XCTAssertTrue(update.finished)
    }

    func testCurrentSpansKeepConfirmedPrefixUntilCommit() throws {
        var decoder = SonioxTranscriptDecoder(sessionID: session)
        _ = try decoder.consume(message: message([token("Hello"), token(" wor", final: false)]))
        let revised = try decoder.consume(message: message([token(" world", final: false)]))
        XCTAssertEqual(revised.currentSpans.map(\.text), ["Hello world"])
        let committed = try decoder.consume(message: message([token(" world"), token("<end>")]))
        XCTAssertEqual(committed.segments.map(\.text), ["Hello world"])
        XCTAssertTrue(committed.currentSpans.isEmpty)
    }

    func testMissingSpeakerStillTranslatesKnownLanguage() throws {
        var decoder = SonioxTranscriptDecoder(sessionID: session)
        let update = try decoder.consume(message: message([token("Hello", speaker: nil), token("<end>")]))
        XCTAssertNil(update.segments.first?.speakerID)
        XCTAssertEqual(update.segments.first?.languageCode, "en")
        XCTAssertEqual(ConversationPreferences().targets(for: update.segments.first?.languageCode), [.zh])
    }

    func testProviderErrorAndMalformedMessageFail() throws {
        let malformed = ["not json", "{}", #"{"tokens":[{"text":"Hello"}]}"#, #"{"tokens":[{"text":1,"is_final":true}]}"#, #"{"tokens":[{"text":"Hello","is_final":true,"speaker":1}]}"#]
        for value in malformed {
            var decoder = SonioxTranscriptDecoder(sessionID: session)
            XCTAssertThrowsError(try decoder.consume(message: Data(value.utf8))) { error in
                XCTAssertEqual(error as? SonioxTranscriptDecoder.Failure, .malformed)
            }
        }
        var decoder = SonioxTranscriptDecoder(sessionID: session)
        XCTAssertThrowsError(try decoder.consume(message: Data(#"{"error_code":401,"error_type":"auth_error","error_message":"secret must not be published"}"#.utf8))) { error in
            XCTAssertEqual(error as? SonioxTranscriptDecoder.Failure, .provider(code: 401))
            XCTAssertFalse(String(describing: error).contains("secret"))
        }
    }

    func testProviderErrorMessageWithoutCodeIsReportedAsProviderFailure() throws {
        var decoder = SonioxTranscriptDecoder(sessionID: session)
        let data = Data(#"{"error_message":"服务暂时不可用"}"#.utf8)

        XCTAssertThrowsError(try decoder.consume(message: data)) { error in
            XCTAssertEqual(error as? SonioxTranscriptDecoder.Failure, .provider(code: nil))
        }
    }

    func testLimitsRejectWithoutTruncation() throws {
        let oversized = try [
            Data(repeating: 32, count: 262_145),
            message(Array(repeating: token("x"), count: 2049)),
            message([token(String(repeating: "x", count: 16_385))])
        ]
        for data in oversized {
            var decoder = SonioxTranscriptDecoder(sessionID: session)
            _ = try decoder.consume(message: message([token("kept")]))
            XCTAssertThrowsError(try decoder.consume(message: data)) { error in
                XCTAssertEqual(error as? SonioxTranscriptDecoder.Failure, .tooLarge)
            }
            let update = try decoder.consume(message: message([token("<end>")]))
            XCTAssertEqual(update.segments.map(\.text), ["kept"])
            XCTAssertEqual(update.segments.first?.id.sequence, 0)
        }
    }

    func testRejectedMessageCannotCommitAnEarlierTokenFromTheSameMessage() throws {
        var decoder = SonioxTranscriptDecoder(sessionID: session)
        _ = try decoder.consume(message: message([token("before")]))
        XCTAssertThrowsError(try decoder.consume(message: message([token("<end>"), token(String(repeating: "x", count: 16_385))])))
        let update = try decoder.consume(message: message([token("<end>")]))
        XCTAssertEqual(update.segments.map(\.text), ["before"])
        XCTAssertEqual(update.segments.first?.id.sequence, 0)
    }

    func testMessagesAfterFinishedCannotCreateSegments() throws {
        var decoder = SonioxTranscriptDecoder(sessionID: session)
        _ = try decoder.consume(message: message([token("Hello")], finished: true))
        XCTAssertThrowsError(try decoder.consume(message: message([token("new"), token("<end>")]))) { error in
            XCTAssertEqual(error as? SonioxTranscriptDecoder.Failure, .terminated)
        }
    }

    func testUnknownFieldsDoNotChangeConfirmedResult() throws {
        var decoder = SonioxTranscriptDecoder(sessionID: session)
        let update = try decoder.consume(message: Data(#"{"tokens":[{"text":"Hello","is_final":true,"speaker":"1","language":"en","unknown":3}],"finished":true,"future":{"mode":true}}"#.utf8))
        XCTAssertEqual(update.segments.map(\.text), ["Hello"])
    }
}
