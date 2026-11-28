import XCTest
@testable import MuralCore

final class TwoPersonRoutingTests: XCTestCase {
    func testEachSpeakerUsesTheOtherPersonsLanguageAndVoice() {
        let settings = TwoPersonPreferences(
            speakerALanguage: "英语", speakerBLanguage: "中文",
            speakerAVoiceIdentifier: "english-voice", speakerBVoiceIdentifier: "chinese-voice",
            speakerARate: .slow, speakerBRate: .fast
        )
        let provider = TranslationConfiguration(baseURL: "https://example.com/custom/v2", model: "my-model")
        let a = settings.translationConfiguration(for: .a, provider: provider)
        let b = settings.translationConfiguration(for: .b, provider: provider)
        XCTAssertEqual(a.sourceLanguage, "英语")
        XCTAssertEqual(a.targetLanguage, "中文")
        XCTAssertEqual(b.sourceLanguage, "中文")
        XCTAssertEqual(b.targetLanguage, "英语")
        XCTAssertEqual(a.baseURL, "https://example.com/custom/v2")
        XCTAssertEqual(b.model, "my-model")
        XCTAssertEqual(settings.outputSpeech(for: .a, autoSpeak: true).voiceIdentifier, "chinese-voice")
        XCTAssertEqual(settings.outputSpeech(for: .b, autoSpeak: true).rate, .slow)
        XCTAssertFalse(settings.outputSpeech(for: .a, autoSpeak: false).autoSpeak)
    }

    func testExplicitDistinctSupportedLanguagesAreRequired() {
        XCTAssertTrue(TwoPersonPreferences().isValid)
        XCTAssertFalse(TwoPersonPreferences(speakerALanguage: "自动识别").isValid)
        XCTAssertFalse(TwoPersonPreferences(speakerALanguage: "中文", speakerBLanguage: "中文").isValid)
        XCTAssertFalse(TwoPersonPreferences(speakerBLanguage: "unsupported").isValid)
    }

    func testReplyDirectionFromTitles() {
        let direction = ReplyDirection(sourceTitle: "中文", targetTitle: "英语")
        XCTAssertEqual(direction?.source, .zh)
        XCTAssertEqual(direction?.target, .en)
        XCTAssertNil(ReplyDirection(sourceTitle: "中文", targetTitle: "中文"))
        XCTAssertNil(ReplyDirection(sourceTitle: "自动识别", targetTitle: "中文"))
    }
}
