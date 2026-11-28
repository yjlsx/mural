import XCTest
import MuralCore

final class LiveConversationTests: XCTestCase {
    func testAgreementCanShrinkAndNeverSplitsAGrapheme() {
        for (previous, current, repeated, tentative) in [
            ("", "我订了票", "", "我订了票"),
            ("我订了票", "我订了票，明天走", "我订了票", "，明天走"),
            ("我订了票", "我退了票", "我", "退了票"),
            ("会面👩‍💻", "会面👩‍🔧", "会面", "👩‍🔧"),
            ("book a train", "book", "book", ""),
            ("old", "", "", "")
        ] {
            let caption = LiveCaption(previous: previous, current: current)
            XCTAssertEqual(caption.repeated, repeated)
            XCTAssertEqual(caption.tentative, tentative)
            XCTAssertEqual(caption.repeated + caption.tentative, current)
        }
    }

    func testReplyReversesOriginalTurnAndNeverGuessesAnUnknownLanguage() {
        let direct = TranslationRecord(sourceLanguage: "日语", targetLanguage: "中文", sourceText: "はい", translatedText: "是")
        XCTAssertEqual(ReplyDirection(to: direct)?.source, .zh)
        XCTAssertEqual(ReplyDirection(to: direct)?.target, .ja)
        let automatic = TranslationRecord(sourceLanguage: "自动识别", targetLanguage: "英语", sourceText: "嗨", translatedText: "Hi")
        XCTAssertNil(ReplyDirection(to: automatic))
        XCTAssertNil(ReplyDirection(to: automatic, choosing: .en))
        XCTAssertEqual(ReplyDirection(to: automatic, choosing: .zh)?.target, .zh)
    }

    func testCardLanesCompareBothLanguagesAndDoNotAlternateOrGuess() throws {
        let first = try XCTUnwrap(TurnLanguagePair(source: "英语", target: "中文"))
        XCTAssertEqual(first.lane(relativeTo: nil), .forward)
        XCTAssertEqual(first.lane(relativeTo: first), .forward)
        XCTAssertEqual(TurnLanguagePair(source: "中文", target: "英语")?.lane(relativeTo: first), .reverse)
        XCTAssertEqual(TurnLanguagePair(source: "日语", target: "中文")?.lane(relativeTo: first), .neutral)
        XCTAssertEqual(TurnLanguagePair(source: "中文", target: "日语")?.lane(relativeTo: first), .neutral)
        XCTAssertNil(TurnLanguagePair(source: "自动识别", target: "中文"))
        XCTAssertNil(TurnLanguagePair(source: "中文", target: "中文"))
        XCTAssertNil(TurnLanguagePair(source: "英语", target: "未知"))
    }

    func testPreviewMustEndAtAWordBoundaryOfTheRevisedTranscript() {
        for (source, transcript, expected) in [
            ("", "Hello", false), ("Two tickets", "Two tickets", true),
            ("I can", "I can help", true), ("I can", "I cannot", false), ("I can", "I can’t", false),
            ("Pay 5", "Pay 50", false), ("Pay 5", "Pay 5.50", false), ("Pay 5", "Pay 5,000", false),
            ("٢", "٢٫٥", false), ("💼5", "💼50", false), ("💼车票", "💼车票。", true),
            ("明天", "明天下午", true), ("Two tickets", "Two tickets?", true),
            ("café", "cafe\u{301}ine", false), ("café", "cafe\u{301}！", true),
            ("👩", "👩‍💻来了", false), ("Take the train", "Take the bus", false)
        ] {
            XCTAssertEqual(LiveCaption.canCarryPreview(from: source, into: transcript), expected, "\(source) → \(transcript)")
        }
    }

    func testPendingSourceExcerptShowsOnlyNewTextAfterACompatiblePreview() {
        let cases: [(String, String, String?)] = [
            ("", "Hello", nil), ("Hello", "", nil), ("Two tickets", "Two tickets", nil),
            ("Two tickets", "Two tickets \n", nil), ("Two tickets", "Two tickets \n  for tomorrow", "for tomorrow"),
            ("I can", "I can’t", nil), ("Pay 5", "Pay 5.50", nil), ("Meet today", "Meet tomorrow", nil),
            ("café", "cafe\u{301} 明早", "明早"), ("明天", "明天下午", "下午")
        ]
        for (source, transcript, expected) in cases {
            XCTAssertEqual(LiveCaption.pendingSourceExcerpt(after: source, in: transcript), expected, "\(source) → \(transcript)")
        }
    }

    func testNumericContinuationCannotCarryTheOldAmountTimeDateOrRange() {
        for (source, transcript) in [
            ("Payer 5", "Payer 5\u{202F}000 €"), ("Цена 5", "Цена 5\u{00A0}000"),
            ("Total 12", "Total 12 3"), ("CHF 1’", "CHF 1’250"),
            ("Arrive at 17", "Arrive at 17:30"), ("Arrive at 17:", "Arrive at 17:30"),
            ("集合１７", "集合１７：３０"), ("الساعة ١٧:", "الساعة ١٧:٣٠"),
            ("Date 12", "Date 12/05"), ("Date 12/", "Date 12/05"),
            ("3", "3–5 tickets"), ("3-", "3-5 tickets"),
            ("Tip 15", "Tip 15%"), ("Tax 7", "Tax 7\u{202F}%"), ("割引５", "割引５％"),
            ("خصم ١٥", "خصم ١٥٪"), ("Spread 5", "Spread 5‰"), ("Spread 5", "Spread 5‱"),
            ("One 1", "One 1½"), ("Area 2", "Area 2²"), ("Range 3", "Range 3 – 5"),
            ("Range 3 –", "Range 3 – 5"), ("Train 17", "Train 17: 30"), ("Train 17 :", "Train 17 : 30"),
            ("Date 12", "Date 12 / 05"), ("Prix 5", "Prix 5\u{202F},\u{00A0}50")
        ] {
            XCTAssertFalse(LiveCaption.canCarryPreview(from: source, into: transcript), transcript)
            XCTAssertNil(LiveCaption.pendingSourceExcerpt(after: source, in: transcript), transcript)
        }
        for (source, transcript, excerpt) in [
            ("Pay 5", "Pay 5 euros", "euros"), ("Arrive at 17", "Arrive at 17 tomorrow", "tomorrow"),
            ("Pay 5", "Pay 5.", "."), ("Tickets:", "Tickets:2", "2"), ("Line 1", "Line 1\n2 more lines", "2 more lines"),
            ("Tip 15%", "Tip 15% today", "today"), ("Gate 5", "Gate 5 – upstairs", "– upstairs"),
            ("Line 1", "Line 1: \n2 people", ": \n2 people"), ("Pay 5", "Pay 5\u{00A0}euros", "euros")
        ] {
            XCTAssertTrue(LiveCaption.canCarryPreview(from: source, into: transcript), transcript)
            XCTAssertEqual(LiveCaption.pendingSourceExcerpt(after: source, in: transcript), excerpt, transcript)
        }
    }

    func testPendingSourceExcerptTruncatesOnlyAfterAWholeGrapheme() {
        let excerpt = String(repeating: "👩‍💻", count: 24)
        XCTAssertEqual(LiveCaption.pendingSourceExcerpt(after: "Hello", in: "Hello " + excerpt), excerpt)
        XCTAssertEqual(LiveCaption.pendingSourceExcerpt(after: "Hello", in: "Hello " + excerpt + "!"), excerpt + "…")
    }

    func testSystemSourceSurvivesHistoryRoundTripWithoutChangingTheInputMode() throws {
        let original = TranslationRecord(sourceLanguage: "自动识别", targetLanguage: "中文", sourceText: "Bom dia", translatedText: "早上好", isFavorite: true, reportedSource: .pt)
        let restored = try JSONDecoder().decode(TranslationRecord.self, from: JSONEncoder().encode(original))
        XCTAssertEqual(restored, original)
        XCTAssertEqual(restored.sourceLanguage, "自动识别")
        XCTAssertEqual(restored.effectiveSourceLanguage, "葡萄牙语")
        XCTAssertEqual(ReplyDirection(to: restored)?.source, .zh)
        XCTAssertEqual(ReplyDirection(to: restored)?.target, .pt)
        XCTAssertEqual(ReplyDirection(to: restored, choosing: .it)?.target, .it)
        XCTAssertNil(ReplyDirection(to: restored, choosing: .zh))

        let explicit = TranslationRecord(sourceLanguage: "日语", targetLanguage: "中文", sourceText: "はい", translatedText: "是", reportedSource: .en)
        XCTAssertEqual(explicit.effectiveSourceLanguage, "日语")
        XCTAssertEqual(ReplyDirection(to: explicit, choosing: .en)?.target, .ja)
    }

    func testLegacyUnknownAndSameLanguageReportsStillOfferManualReply() throws {
        var fields: [String: Any] = ["id": UUID().uuidString, "createdAt": 0, "isFavorite": true, "sourceLanguage": "自动识别", "targetLanguage": "中文", "sourceText": "旧原文", "translatedText": "旧译文"]
        let codes: [String?] = [nil, "future-language", "zh"]
        for code in codes {
            if let code { fields["reportedSourceCode"] = code }
            let record = try JSONDecoder().decode(TranslationRecord.self, from: JSONSerialization.data(withJSONObject: fields))
            XCTAssertTrue(record.isFavorite)
            XCTAssertEqual(record.effectiveSourceLanguage, "自动识别")
            XCTAssertNil(ReplyDirection(to: record))
            XCTAssertEqual(ReplyDirection(to: record, choosing: .fr)?.target, .fr)
        }
    }
}
