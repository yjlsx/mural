import XCTest
@testable import MuralCore

final class StreamCompletionTests: XCTestCase {
    private func feed(_ payload: String, into decoder: inout TranslationStreamDecoder) throws {
        for byte in payload.utf8 { _ = try decoder.consume(byte: byte) }
    }

    func testDisconnectedPartialStreamCannotBecomeACompletedTranslation() throws {
        var decoder = TranslationStreamDecoder()
        try feed("data: {\"choices\":[{\"delta\":{\"content\":\"half\"}}]}\n\n", into: &decoder)
        XCTAssertThrowsError(try decoder.finish())
    }

    func testDoneMarkerWithoutStopReasonCannotBecomeACompletedTranslation() throws {
        var decoder = TranslationStreamDecoder()
        try feed("data: {\"choices\":[{\"delta\":{\"content\":\"half\"}}]}\n\ndata: [DONE]\n\n", into: &decoder)
        XCTAssertTrue(decoder.isTerminal)
        XCTAssertFalse(decoder.isComplete)
        XCTAssertThrowsError(try decoder.finish()) { error in
            XCTAssertEqual(error as? TranslationStreamDecoder.Failure, .incomplete)
        }
    }

    func testNamedErrorIsTerminalRegardlessOfBodyOrFieldOrder() throws {
        let stop = #"data: {"choices":[{"delta":{"content":"不得发表"},"finish_reason":"stop"}]}"#
        for frame in [
            "event:error\ndata: {\"message\":\"private detail\"}", "data: private detail\nevent: error",
            "event: error\ndata: [DONE]", "\(stop)\nevent: error", "event: error"
        ] {
            var decoder = TranslationStreamDecoder()
            try feed("data: {\"choices\":[{\"delta\":{\"content\":\"半句\"}}]}\n\n", into: &decoder)
            XCTAssertThrowsError(try feed(frame + "\n\n", into: &decoder)) {
                XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, .provider)
            }
            XCTAssertTrue(decoder.isTerminal)
            XCTAssertFalse(decoder.isComplete)
            try feed(stop + "\n\n", into: &decoder)
            XCTAssertThrowsError(try decoder.finish()) { XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, .provider) }
        }
    }

    func testErrorAtEOFAndSuccessfulNamedMessageUseTheDispatchedEventType() throws {
        var truncated = TranslationStreamDecoder()
        try feed("event: error\r\ndata: private detail", into: &truncated)
        XCTAssertThrowsError(try truncated.finish()) { XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, .provider) }

        for lastField in ["event: message", "event:", "event"] {
            var decoder = TranslationStreamDecoder()
            let event = "event: error\n\(lastField)\n: heartbeat\ndata: {\"choices\":[{\"delta\":{\"content\":\"完整\"},\"finish_reason\":\"stop\"}]}\n\n"
            try feed(event, into: &decoder)
            XCTAssertEqual(try decoder.finish(), "完整")
        }
    }

    func testMixedTextDeltasPreserveNegationAndMatchCompletedJSON() throws {
        let events = [
            #"{"choices":[{"delta":{"role":"assistant","content":null}}]}"#,
            #"{"choices":[{"delta":{"content":"我"}}]}"#,
            #"{"choices":[{"delta":{"content":[{"type":"text","text":"不"},{"text":"太"}]}}]}"#,
            #"{"choices":[{"delta":{"content":[]}}]}"#,
            #"{"choices":[{"delta":{"content":"同意。"},"finish_reason":"stop"}]}"#
        ]
        let stream = events.map { "data: \($0)\n\n" }.joined()
        var decoder = TranslationStreamDecoder()
        let updates = try stream.utf8.compactMap { try decoder.consume(byte: $0) }
        XCTAssertEqual(updates, ["我", "我不太", "我不太同意。"])
        let completed = #"{"choices":[{"message":{"content":[{"type":"text","text":"我"},{"text":"不太"},{"type":"output_text","text":"同意。"}]},"finish_reason":"stop"}]}"#
        XCTAssertEqual(try TranslationStreamDecoder.completedText(from: Data(completed.utf8)), "我不太同意。")
        XCTAssertEqual(try decoder.finish(), "我不太同意。")
    }

    func testInvalidContentOrRefusalDoesNotCommitAnEarlierPartialOnStop() throws {
        let examples: [(String, TranslationStreamDecoder.Failure)] = [
            (#"{"content":[{"text":"可见"},{"type":"text"}]}"#, .malformed),
            (#"{"content":[{"type":"reasoning","text":"非译文"}]}"#, .malformed),
            (#"{"content":{"text":"不支持的结构"}}"#, .malformed),
            (#"{"content":[{"type":"refusal","refusal":"未翻译"}]}"#, .refused),
            (#"{"content":"不可保存","refusal":"未翻译"}"#, .refused),
            (#"{"content":"不可保存","refusal":true}"#, .malformed)
        ]
        for (message, expected) in examples {
            var decoder = TranslationStreamDecoder()
            try feed("data: {\"choices\":[{\"delta\":{\"content\":\"临时\"}}]}\n\n", into: &decoder)
            XCTAssertThrowsError(try feed("data: {\"choices\":[{\"delta\":\(message),\"finish_reason\":\"stop\"}]}\n\n", into: &decoder)) {
                XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, expected)
            }
            XCTAssertFalse(decoder.isComplete)
            XCTAssertThrowsError(try decoder.finish())
            let complete = Data("{\"choices\":[{\"message\":\(message),\"finish_reason\":\"stop\"}]}".utf8)
            XCTAssertThrowsError(try TranslationStreamDecoder.completedText(from: complete)) {
                XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, expected)
            }
        }
    }

    func testTokenLimitIsNotACompletedTranslationEvenWithDoneMarker() {
        var decoder = TranslationStreamDecoder()
        XCTAssertThrowsError(try feed("data: {\"choices\":[{\"delta\":{\"content\":\"half\"},\"finish_reason\":\"length\"}]}\n\ndata: [DONE]\n\n", into: &decoder)) {
            XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, .outputLimit)
        }
    }

    func testRefusalIsAProtocolSignalNotAKeywordInTheTranslation() throws {
        for field in ["null", "\"\""] {
            let choice = "{\"message\":{\"content\":\"refusal\",\"refusal\":\(field)},\"finish_reason\":\"stop\"}"
            let payload = "{\"choices\":[\(choice)]}"
            XCTAssertEqual(try TranslationStreamDecoder.completedText(from: Data(payload.utf8)), "refusal")
            var decoder = TranslationStreamDecoder()
            try feed("data: \(payload)\n\n", into: &decoder)
            XCTAssertEqual(try decoder.finish(), "refusal")
        }
    }

    func testStopWithoutTrailingBlankLineIsAccepted() throws {
        var decoder = TranslationStreamDecoder()
        try feed("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"完整\"},\"finish_reason\":\"stop\"}]}", into: &decoder)
        XCTAssertEqual(try decoder.finish(), "完整")
        XCTAssertTrue(decoder.isComplete)
    }

    func testCRLFCommentsAndUnicodeAreDecodedWithoutMixingChoices() throws {
        var decoder = TranslationStreamDecoder()
        try feed(": heartbeat\r\n\r\ndata: {\"choices\":[{\"index\":1,\"delta\":{\"content\":\"wrong\"}},{\"index\":0,\"delta\":{\"content\":\"中文😀\"},\"finish_reason\":\"stop\"}]}\r\n\r\ndata: [DONE]\r\n\r\n", into: &decoder)
        XCTAssertEqual(try decoder.finish(), "中文😀")
    }

    func testCROnlyLineEndingsSeparateSSEEvents() throws {
        var decoder = TranslationStreamDecoder()
        try feed("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"Hello\"}}]}\r\rdata: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\" world\"},\"finish_reason\":\"stop\"}]}\r", into: &decoder)

        XCTAssertEqual(try decoder.finish(), "Hello world")
    }

    func testUTF8BOMAtStreamStartDoesNotCorruptFirstEvent() throws {
        var decoder = TranslationStreamDecoder()
        try feed("\u{FEFF}data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"完成\"},\"finish_reason\":\"stop\"}]}\n\n", into: &decoder)

        XCTAssertEqual(try decoder.finish(), "完成")
    }

    func testOtherChoiceCannotPolluteThePrimaryTranslation() throws {
        var decoder = TranslationStreamDecoder()
        try feed("data: {\"choices\":[{\"index\":1,\"delta\":{\"content\":\"wrong\"}}]}\n\n", into: &decoder)
        try feed("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"right\"},\"finish_reason\":\"stop\"}]}\n\n", into: &decoder)
        XCTAssertEqual(try decoder.finish(), "right")
    }

    func testFinalMessageReplacesRatherThanAppendsToEarlierCaptions() throws {
        let choice = #"{"index":0,"message":{"content":[{"type":"text","text":"不"},{"text":"可以。"}]},"finish_reason":"stop"}"#
        let frame = "{\"choices\":[\(choice)]}"
        let final = try TranslationStreamDecoder.completedText(from: Data(frame.utf8))
        XCTAssertEqual(final, "不可以。")
        for prefix in ["", "data: {\"choices\":[{\"delta\":{\"content\":\"可以。\"}}]}\n\n"] {
            var decoder = TranslationStreamDecoder()
            try feed(prefix, into: &decoder)
            let updates = try "data: \(frame)\n\n".utf8.compactMap { try decoder.consume(byte: $0) }
            XCTAssertEqual(updates, [final])
            XCTAssertTrue(decoder.isComplete)
            XCTAssertEqual(try decoder.finish(), final)
        }
    }

    func testUnusableFinalMessageCannotFallBackToTheDisplayedDraft() throws {
        let frames: [(String, TranslationStreamDecoder.Failure)] = [
            (#"{"message":{"content":" "},"finish_reason":"stop"}"#, .empty),
            (#"{"message":{"content":"\u2067\u200d\u2069"},"finish_reason":"stop"}"#, .empty),
            (#"{"message":{"refusal":"private"},"finish_reason":"stop"}"#, .refused),
            (#"{"delta":{"content":"private"},"finish_reason":"content_filter"}"#, .refused),
            (#"{"message":"private","finish_reason":"stop"}"#, .malformed),
            (#"{"message":null,"finish_reason":"stop"}"#, .malformed),
            (#"{"message":{"content":"unconfirmed"},"finish_reason":null}"#, .incomplete)
        ]
        for (choice, expected) in frames {
            var decoder = TranslationStreamDecoder()
            try feed("data: {\"choices\":[{\"delta\":{\"content\":\"可以。\"}}]}\n\n", into: &decoder)
            XCTAssertThrowsError(try feed("data: {\"choices\":[\(choice)]}\n\n", into: &decoder)) {
                XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, expected)
            }
            try feed("data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n", into: &decoder)
            XCTAssertThrowsError(try decoder.finish()) { XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, expected) }
        }
    }

    func testInvisibleOnlyOutputIsNotACaptionButFormattingInRealTextIsPreserved() throws {
        let prefix = #"{"choices":[{"delta":{"content":"\u2067\u200d"}}]}"#
        let stop = #"{"choices":[{"delta":{"content":"\u2069"},"finish_reason":"stop"}]}"#
        let empty = #"{"choices":[{"message":{"content":"\t\u0000\ufe0f\u2069"},"finish_reason":"stop"}]}"#
        XCTAssertThrowsError(try TranslationStreamDecoder.completedText(from: Data(empty.utf8))) {
            XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, .empty)
        }
        var decoder = TranslationStreamDecoder()
        let updates = try "data: \(prefix)\n\ndata: \(stop)\n\n".utf8.compactMap { try decoder.consume(byte: $0) }
        XCTAssertTrue(updates.isEmpty)
        XCTAssertTrue(decoder.isTerminal)
        XCTAssertFalse(decoder.isComplete)
        XCTAssertThrowsError(try decoder.finish()) { XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, .empty) }

        decoder = TranslationStreamDecoder()
        let caption = #"{"choices":[{"delta":{"content":"مرحبا 👩‍💻"}}]}"#
        let visible = "\u{2067}\u{200d}مرحبا 👩‍💻"
        let captured = try "data: \(prefix)\n\ndata: \(caption)\n\ndata: \(stop)\n\n".utf8.compactMap { try decoder.consume(byte: $0) }
        XCTAssertEqual(captured, [visible, visible + "\u{2069}"])
        XCTAssertEqual(try decoder.finish(), visible + "\u{2069}")
    }

    func testConflictingCompletionIDsFailBeforePublishingTheOtherTextOrAcceptingItsStop() throws {
        for ending in [#""delta":{"content":"other"}"#, #""delta":{},"finish_reason":"stop""#, #""message":{"content":"replacement"},"finish_reason":"stop""#] {
            var decoder = TranslationStreamDecoder()
            try feed("data: {\"id\":\"first\",\"choices\":[{\"delta\":{\"content\":\"draft\"}}]}\n\n", into: &decoder)
            try feed("data: {\"choices\":[{\"delta\":{}}]}\n\n", into: &decoder)
            var updates: [String] = []
            XCTAssertThrowsError(try "data: {\"id\":\"second\",\"choices\":[{\(ending)}]}\n\n".utf8.forEach { byte in
                if let update = try decoder.consume(byte: byte) { updates.append(update) }
            }) { XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, .mixedResponses) }
            XCTAssertTrue(updates.isEmpty)
            XCTAssertTrue(decoder.isTerminal)
            XCTAssertThrowsError(try decoder.finish()) { XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, .mixedResponses) }
        }
    }

    func testMissingCompletionIDsAndChangingSSEEventIDsDoNotBreakOneAnswer() throws {
        var decoder = TranslationStreamDecoder()
        for (index, field) in ["", "\"id\":\"stable\",", "\"id\":null,", "\"id\":\"\",", "\"id\":\"stable\",", ""].enumerated() {
            try feed("id: event-\(index)\ndata: {\(field)\"choices\":[{\"delta\":{\"content\":\"a\"}}]}\n\n", into: &decoder)
        }
        try feed("data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n", into: &decoder)
        XCTAssertEqual(try decoder.finish(), "aaaaaa")
    }

    func testMalformedOrAmbiguousChoiceCannotBeTreatedAsPrimary() throws {
        let primary = #"{"index":0,"message":{"content":"yes"},"finish_reason":"stop"}"#
        let indexless = #"{"message":{"content":"no"},"finish_reason":"stop"}"#
        let invalid = ["null", "{}", "[\(primary),\(primary)]", "[\(indexless),\(primary)]"] +
            ["null", "true", "false", "\"1\"", "-1", "0.5"].map { "[{\"index\":\($0),\"message\":{\"content\":\"wrong\"},\"finish_reason\":\"stop\"}]" }
        for choices in invalid {
            let frame = "{\"choices\":\(choices)}"
            XCTAssertThrowsError(try TranslationStreamDecoder.completedText(from: Data(frame.utf8))) {
                XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, .malformed)
            }
            var decoder = TranslationStreamDecoder()
            try feed("data: {\"choices\":[],\"usage\":{}}\n\n", into: &decoder)
            XCTAssertThrowsError(try feed("data: \(frame)\n\n", into: &decoder)) {
                XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, .malformed)
            }
        }
    }

    func testNonAssistantRolesAndCallMessagesCannotFinalizeAnEarlierCaption() throws {
        let messages = [
            #"{"role":"user","content":"echo"}"#, #"{"role":"tool","content":"private result"}"#,
            #"{"role":"assistant","content":"private","tool_calls":[{"index":0}]}"#,
            #"{"content":null,"function_call":{"name":"lookup"}}"#
        ]
        for message in messages {
            let final = "{\"choices\":[{\"message\":\(message),\"finish_reason\":\"stop\"}]}"
            XCTAssertThrowsError(try TranslationStreamDecoder.completedText(from: Data(final.utf8))) {
                XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, .notTranslation)
            }
            for frame in [final, "{\"choices\":[{\"delta\":\(message),\"finish_reason\":null}]}"] {
                var decoder = TranslationStreamDecoder()
                try feed("data: {\"choices\":[{\"delta\":{\"content\":\"半句\"}}]}\n\n", into: &decoder)
                XCTAssertThrowsError(try feed("data: \(frame)\n\n", into: &decoder)) {
                    XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, .notTranslation)
                }
                try feed("data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n", into: &decoder)
                XCTAssertThrowsError(try decoder.finish()) { XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, .notTranslation) }
            }
        }
        let ordinary = #"{"choices":[{"index":1,"message":{"role":"tool"}},{"index":0,"message":{"role":"assistant","content":"完成","function_call":null,"tool_calls":[]},"finish_reason":"stop"}]}"#
        XCTAssertEqual(try TranslationStreamDecoder.completedText(from: Data(ordinary.utf8)), "完成")
    }

    func testDoneAfterAnUnsupportedFinishReasonDoesNotMaskFailure() throws {
        var decoder = TranslationStreamDecoder()
        XCTAssertThrowsError(try feed("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"partial\"},\"finish_reason\":\"tool_calls\"}]}\n\ndata: [DONE]\n\n", into: &decoder)) { error in
            XCTAssertEqual(error as? TranslationStreamDecoder.Failure, .notTranslation)
        }
    }

    private func frame(delta: String? = nil, stop: Bool = false) throws -> String {
        var choice: [String: Any] = ["index": 0, "delta": delta.map { ["content": $0] } ?? [String: String]()]
        if stop { choice["finish_reason"] = "stop" }
        let data = try JSONSerialization.data(withJSONObject: ["choices": [choice]])
        return "data: \(String(decoding: data, as: UTF8.self))\n\n"
    }

    private func captions(for deltas: [String], stops: Bool = true, in decoder: inout TranslationStreamDecoder) throws -> [String] {
        var frames = try deltas.map { try frame(delta: $0) }
        if stops { frames.append(try frame(stop: true)) }
        return try frames.joined().utf8.compactMap { try decoder.consume(byte: $0) }
    }

    private func snapshot(_ content: String) throws -> Data {
        let choice: [String: Any] = ["index": 0, "message": ["role": "assistant", "content": content], "finish_reason": "stop"]
        return try JSONSerialization.data(withJSONObject: ["choices": [choice]])
    }

    func testReasoningPreambleSplitAcrossDeltasNeverBecomesACaptionOrTheTranslation() throws {
        var decoder = TranslationStreamDecoder()
        let deltas = ["\n<Thi", "nk>先分析语气", "，再决定措辞。</thi", "nk>\n\n你好", "，世界。"]
        XCTAssertEqual(try captions(for: deltas, in: &decoder), ["你好", "你好，世界。"])
        XCTAssertTrue(decoder.isComplete)
        XCTAssertEqual(try decoder.finish(), "你好，世界。")
    }

    func testReasoningPreambleIsRemovedFromCompleteAndStreamedFinalMessages() throws {
        let reply = try snapshot("<think>\nprivate plan\n</think>\n\n你好。<think>正文</think>")
        XCTAssertEqual(try TranslationStreamDecoder.completedText(from: reply), "你好。<think>正文</think>")
        XCTAssertEqual(
            try TranslationStreamDecoder.completedText(from: reply, stripsReasoningPreamble: false),
            "<think>\nprivate plan\n</think>\n\n你好。<think>正文</think>"
        )
        var decoder = TranslationStreamDecoder()
        try feed("data: \(String(decoding: reply, as: UTF8.self))\n\n", into: &decoder)
        XCTAssertEqual(try decoder.finish(), "你好。<think>正文</think>")
    }

    func testReasoningWithoutAnAnswerIsReportedInsteadOfBeingShownOrCalledEmpty() throws {
        for deltas in [["<think>只有思考"], ["<think>想完了</think>", " \n"]] {
            var decoder = TranslationStreamDecoder()
            XCTAssertEqual(try captions(for: deltas, in: &decoder), [])
            XCTAssertFalse(decoder.isComplete)
            XCTAssertThrowsError(try decoder.finish()) {
                XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, .reasoningOnly)
            }
        }
        for content in ["<think>只有思考", "<THINK>想完了</THINK>\n"] {
            let reply = try snapshot(content)
            XCTAssertThrowsError(try TranslationStreamDecoder.completedText(from: reply)) {
                XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, .reasoningOnly)
            }
            var decoder = TranslationStreamDecoder()
            XCTAssertThrowsError(try feed("data: \(String(decoding: reply, as: UTF8.self))\n\n", into: &decoder)) {
                XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, .reasoningOnly)
            }
        }
        var disconnected = TranslationStreamDecoder()
        XCTAssertEqual(try captions(for: ["<think>想到一半"], stops: false, in: &disconnected), [])
        XCTAssertThrowsError(try disconnected.finish()) {
            XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, .incomplete)
        }
    }

    func testOrdinaryTranslationsThatResembleATagAreDeliveredUnchanged() throws {
        let examples: [([String], [String])] = [
            (["<", "b>粗体</b>"], ["<b>粗体</b>"]),
            (["  ", "<thin", "ker> 思考者"], ["  <thinker> 思考者"]),
            (["标签 ", "<think>", "x</think> 保留"], ["标签 ", "标签 <think>", "标签 <think>x</think> 保留"]),
            (["<"], ["<"]),
            (["<thin"], ["<thin"])
        ]
        for (deltas, expected) in examples {
            var decoder = TranslationStreamDecoder()
            XCTAssertEqual(try captions(for: deltas, in: &decoder), expected)
            XCTAssertTrue(decoder.isComplete)
            XCTAssertEqual(try decoder.finish(), deltas.joined())
        }
        var disconnected = TranslationStreamDecoder()
        XCTAssertEqual(try captions(for: ["<"], stops: false, in: &disconnected), [])
        XCTAssertThrowsError(try disconnected.finish()) {
            XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, .incomplete)
        }
    }

    func testSourceThatQuotesTheTagKeepsEveryCharacterOfItsTranslation() throws {
        XCTAssertTrue(TranslationText.mentionsReasoningTag("Wrap it in <THINK> tags."))
        XCTAssertFalse(TranslationText.mentionsReasoningTag("I think so. </think> <thinking>"))
        var decoder = TranslationStreamDecoder(stripsReasoningPreamble: false)
        let deltas = ["<think>", "标签</think>", "包起来"]
        XCTAssertEqual(try captions(for: deltas, in: &decoder), ["<think>", "<think>标签</think>", "<think>标签</think>包起来"])
        XCTAssertEqual(try decoder.finish(), "<think>标签</think>包起来")
    }

    func testCompatibleFinishReasonsHandleCaseInsensitiveStopEndTurnAndMaxTokens() throws {
        for reason in ["STOP", "end_turn", "END_TURN"] {
            var decoder = TranslationStreamDecoder()
            try feed("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"你好\"},\"finish_reason\":\"\(reason)\"}]}\n\n", into: &decoder)
            XCTAssertTrue(decoder.isComplete, reason)
            XCTAssertEqual(try decoder.finish(), "你好")
            let json = Data("{\"choices\":[{\"message\":{\"content\":\"你好\"},\"finish_reason\":\"\(reason)\"}]}".utf8)
            XCTAssertEqual(try TranslationStreamDecoder.completedText(from: json), "你好")
        }
        for limitReason in ["LENGTH", "max_tokens"] {
            var decoder = TranslationStreamDecoder()
            XCTAssertThrowsError(try feed("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"半句\"},\"finish_reason\":\"\(limitReason)\"}]}\n\n", into: &decoder)) {
                XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, .outputLimit)
            }
        }
    }

    func testSeparateReasoningFieldsReportReasoningOnlyWhenContentIsEmptyAndKeepVisibleAnswer() throws {
        var streamOnlyReasoning = TranslationStreamDecoder()
        try feed("data: {\"choices\":[{\"index\":0,\"delta\":{\"reasoning_content\":\"Analyzing...\",\"content\":null}}]}\n\n", into: &streamOnlyReasoning)
        try feed("data: {\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n", into: &streamOnlyReasoning)
        XCTAssertThrowsError(try streamOnlyReasoning.finish()) {
            XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, .reasoningOnly)
        }

        let jsonOnlyReasoning = Data(#"{"choices":[{"message":{"role":"assistant","reasoning":"Internal thoughts","content":null},"finish_reason":"stop"}]}"#.utf8)
        XCTAssertThrowsError(try TranslationStreamDecoder.completedText(from: jsonOnlyReasoning)) {
            XCTAssertEqual($0 as? TranslationStreamDecoder.Failure, .reasoningOnly)
        }

        var streamWithAnswer = TranslationStreamDecoder()
        try feed("data: {\"choices\":[{\"index\":0,\"delta\":{\"reasoning_content\":\"Thinking...\"}}]}\n\n", into: &streamWithAnswer)
        try feed("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"两张票\"},\"finish_reason\":\"stop\"}]}\n\n", into: &streamWithAnswer)
        XCTAssertEqual(try streamWithAnswer.finish(), "两张票")
    }
}
