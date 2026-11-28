import XCTest
@testable import MuralCore

final class TranslationSourceSplitTests: XCTestCase {
    func testFormattingOnlyInputHasNoBudgetOrSplitButRealMultilingualTextKeepsFormatting() {
        let formatting = "\t\u{2067}\u{200d}\u{0000}\u{fe0f}\u{2069}\n"
        let empty = TranslationInput(String(repeating: formatting, count: 1_200))
        XCTAssertTrue(empty.content.isEmpty)
        XCTAssertEqual(empty.characterCount, 0)
        XCTAssertFalse(empty.canSubmit)
        XCTAssertNil(TranslationSourceSplit.boundary(for: empty))
        for body in ["\u{2067}مرحبا\u{2069}", "👩🏽‍💻", "क्‍ष", "？"] {
            let input = TranslationInput("\t" + body + "\n")
            XCTAssertTrue(input.canSubmit)
            XCTAssertTrue(input.content.utf8.elementsEqual(body.utf8))
            XCTAssertEqual(input.characterCount, body.count)
        }
    }

    func testBudgetCountsGraphemesAndInternalWhitespaceButNotPastedMargins() {
        let limit = TranslationConfiguration.maximumInputCharacters
        let padding = String(repeating: "\r\n\u{3000}", count: limit)
        let body = String(repeating: "👩🏽‍💻", count: limit - 4) + "A\n e\u{301}"
        let input = TranslationInput(padding + body + padding)
        XCTAssertEqual(input.characterCount, limit)
        XCTAssertEqual(String(input.content), body)
        XCTAssertTrue(input.canSubmit)
        XCTAssertTrue(TranslationInput(padding + body + "!" + padding).exceedsLimit)
        XCTAssertFalse(TranslationInput(padding).canSubmit)
    }

    func testSplitIndicesReferToOriginalPaddedDraftAndBothPiecesFit() throws {
        let limit = TranslationConfiguration.maximumInputCharacters
        let margin = String(repeating: "\t", count: limit + 1)
        let body = String(repeating: "界", count: limit) + "。尾句"
        let source = margin + body + margin
        let cut = try XCTUnwrap(TranslationSourceSplit.boundary(in: source))
        let front = String(source[..<cut]), back = String(source[cut...])
        XCTAssertTrue(front.hasPrefix(margin))
        XCTAssertTrue(back.hasSuffix(margin))
        XCTAssertEqual(front + back, source)
        XCTAssertTrue(TranslationInput(front).canSubmit)
        XCTAssertTrue(TranslationInput(back).canSubmit)
    }

    func testSplitPrefersSentenceOrWordBoundariesAndPreservesBothPiecesExactly() throws {
        for (text, expected) in [("First sentence. Next sentence.", "First sentence."), ("前面这句。后面那句。", "前面这句。"),
                                 ("abc\r\ndef", "abc\r\n"), ("Bonjour amis", "Bonjour"), ("12.50 euros", "12.50 ")] {
            let boundary = try XCTUnwrap(TranslationSourceSplit.boundary(in: text))
            XCTAssertEqual(String(text[..<boundary]), expected)
            XCTAssertEqual(String(text[..<boundary]) + String(text[boundary...]), text)
        }
    }

    func testSplitKeepsQuotedSentencesAndLocalizedTerminatorsWithTheFrontDraft() throws {
        let examples = [("彼は「本当！？」", "次の駅です。"), ("قال: «متى؟»", " بعد خمس دقائق"),
                        ("कहाँ जाना है।", " अगले स्टेशन पर"), ("He said “Go.”", " Then he left."),
                        ("Wait…", " not yet."), ("「『行く。』」", "次はどこですか。")]
        for (front, back) in examples {
            let source = "\t" + front + back + "\r\n"
            let cut = try XCTUnwrap(TranslationSourceSplit.boundary(in: source))
            XCTAssertEqual(String(source[..<cut]), "\t" + front, source)
            XCTAssertEqual(String(source[cut...]), back + "\r\n", source)
        }
    }

    func testPunctuationCannotPushEitherPieceOverTheBudget() throws {
        let limit = TranslationConfiguration.maximumInputCharacters
        let source = String(repeating: "文", count: limit - 1) + "。」" + String(repeating: "後", count: limit - 1)
        let cut = try XCTUnwrap(TranslationSourceSplit.boundary(in: source))
        let front = String(source[..<cut]), back = String(source[cut...])
        XCTAssertEqual(front.count, limit)
        XCTAssertEqual(back.count, limit)
        XCTAssertEqual(front + back, source)
    }

    func testOversizedUnspacedInputSplitsOnGraphemesAndCanBeSplitAgain() throws {
        let limit = TranslationConfiguration.maximumInputCharacters
        let text = String(repeating: "👩🏽‍💻", count: limit * 2 + 1)
        let first = try XCTUnwrap(TranslationSourceSplit.boundary(in: text))
        XCTAssertEqual(text[..<first].count, limit)
        let remaining = String(text[first...])
        let next = try XCTUnwrap(TranslationSourceSplit.boundary(in: remaining))
        XCTAssertLessThanOrEqual(remaining[..<next].count, limit)
        XCTAssertLessThanOrEqual(remaining[next...].count, limit)
        XCTAssertEqual(String(text[..<first]) + String(remaining[..<next]) + String(remaining[next...]), text)
    }

    func testSentencePreferenceNeverAddsAnUnnecessaryThirdPiece() throws {
        let limit = TranslationConfiguration.maximumInputCharacters
        let prefix = String(repeating: "界", count: limit - 51) + "。"
        let source = "\r\n" + prefix + String(repeating: "👩🏽‍💻", count: limit + 50) + "\t"
        let cut = try XCTUnwrap(TranslationSourceSplit.boundary(in: source))
        let front = String(source[..<cut]), back = String(source[cut...])
        XCTAssertEqual(TranslationInput(front).characterCount, limit)
        XCTAssertEqual(TranslationInput(back).characterCount, limit)
        XCTAssertEqual(front + back, source)
    }

    func testSentenceCanEndBeforeTheBudgetFloorWhenTheGapIsOnlyWhitespace() throws {
        let limit = TranslationConfiguration.maximumInputCharacters
        let sentence = String(repeating: "前", count: limit - 41) + "。"
        let source = sentence + String(repeating: "\u{3000}", count: 40) + String(repeating: "后", count: limit)
        let cut = try XCTUnwrap(TranslationSourceSplit.boundary(in: source))
        XCTAssertEqual(String(source[..<cut]), sentence)
        XCTAssertTrue(TranslationInput(String(source[cut...])).canSubmit)
    }

    func testLongDraftCanBeReducedToThreeSubmittablePiecesWithoutLosingText() throws {
        let limit = TranslationConfiguration.maximumInputCharacters
        let nearLimit = String(repeating: "界", count: limit - 51) + "。"
        let source = nearLimit + nearLimit + String(repeating: "文", count: limit + 100)
        var remaining = source
        var pieces: [String] = []
        for _ in 0..<2 {
            let cut = try XCTUnwrap(TranslationSourceSplit.boundary(in: remaining))
            pieces.append(String(remaining[..<cut]))
            remaining = String(remaining[cut...])
        }
        pieces.append(remaining)
        XCTAssertTrue(pieces.allSatisfy { TranslationInput($0).canSubmit })
        XCTAssertEqual(pieces.joined(), source)
    }

    func testNeverOffersBlankPieces() throws {
        for text in ["", "  \n", " 一\n", "👨‍👨‍👧‍👧"] { XCTAssertNil(TranslationSourceSplit.boundary(in: text)) }
        let padded = "    一 二   "
        let boundary = try XCTUnwrap(TranslationSourceSplit.boundary(in: padded))
        XCTAssertEqual(padded[..<boundary].trimmingCharacters(in: .whitespacesAndNewlines), "一")
        XCTAssertEqual(padded[boundary...].trimmingCharacters(in: .whitespacesAndNewlines), "二")
    }
}
