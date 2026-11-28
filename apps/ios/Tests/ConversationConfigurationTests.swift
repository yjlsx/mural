import XCTest
@testable import MuralCore

final class ConversationConfigurationTests: XCTestCase {
    func testTranslationLanguagesHaveUniqueNamesAndExplicitLocaleMappings() {
        XCTAssertEqual(Set(ConversationLanguage.allCases.map(\.title)).count, ConversationLanguage.allCases.count)
        XCTAssertEqual(ConversationLanguage.allCases.map(\.rawValue), ["zh", "en", "ja", "ko", "fr", "de", "es", "ru", "pt", "it", "ar", "hi", "th", "vi"])
        XCTAssertEqual(ConversationLanguage.zh.translationLocaleIdentifier, "zh-Hans")
        XCTAssertEqual(ConversationLanguage.allCases.map(\.speechLocaleIdentifier), [
            "zh-CN", "en-US", "ja-JP", "ko-KR", "fr-FR", "de-DE", "es-ES", "ru-RU",
            "pt-BR", "it-IT", "ar-SA", "hi-IN", "th-TH", "vi-VN"
        ])
    }

    func testWSSConfigurationRejectsCredentialsAndQuery() {
        let valid = RealtimeSpeechConfiguration(webSocketURL: " wss://voice.example.com/custom/stream ", model: "speech-1")
        XCTAssertEqual(valid.validatedURL?.absoluteString, "wss://voice.example.com/custom/stream")
        XCTAssertTrue(valid.isValid)
        for address in ["ws://localhost/stream", "https://voice.example.com/stream", "wss://user:secret@voice.example.com/stream", "wss://voice.example.com/stream?key=secret", "wss://voice.example.com/stream#fragment", "wss:///stream", " "] {
            XCTAssertFalse(RealtimeSpeechConfiguration(webSocketURL: address).isValid, address)
        }
        XCTAssertFalse(RealtimeSpeechConfiguration(model: " \n ").isValid)
    }

    func testReceiverLanguagesAreNotSpeakerIdentities() {
        XCTAssertTrue(ConversationPreferences(receiverLanguages: [.zh, .en]).isValid)
        let three = ConversationPreferences(receiverLanguages: [.zh, .en, .ja])
        XCTAssertTrue(three.isValid)
        XCTAssertEqual(three.targets(for: "en"), [.zh, .ja])
        XCTAssertFalse(ConversationPreferences(receiverLanguages: [.zh]).isValid)
        XCTAssertFalse(ConversationPreferences(receiverLanguages: [.zh, .en, .ja, .ko]).isValid)
        let duplicates = ConversationPreferences(receiverLanguages: [.zh, .en, .zh])
        XCTAssertTrue(duplicates.isValid)
        XCTAssertEqual(duplicates.targets(for: "en"), [.zh])
        XCTAssertFalse(ConversationPreferences(receiverLanguages: [.zh, .zh]).isValid)
    }

    func testUnknownSourceProducesNoTargets() {
        let preferences = ConversationPreferences()
        XCTAssertEqual(preferences.targets(for: nil), [])
        XCTAssertEqual(preferences.targets(for: "xx"), [])
        XCTAssertEqual(preferences.targets(for: "zh-CN"), [])
        XCTAssertEqual(preferences.targets(for: "ja"), [.zh, .en])
    }

    func testPlaybackMustBeOneOfReceiverLanguages() {
        XCTAssertTrue(ConversationPreferences(playbackLanguage: nil).isValid)
        XCTAssertTrue(ConversationPreferences(playbackLanguage: .en).isValid)
        XCTAssertFalse(ConversationPreferences(playbackLanguage: .ja).isValid)
    }

    func testConfigurationEncodingContainsNoCredentialFields() throws {
        let data = try JSONEncoder().encode(RealtimeSpeechConfiguration())
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), ["webSocketURL", "model"])
        let preferences = ConversationPreferences(voices: ["zh": ConversationVoiceSettings(voiceIdentifier: "test-voice", rate: .slow)])
        XCTAssertEqual(try JSONDecoder().decode(ConversationPreferences.self, from: JSONEncoder().encode(preferences)), preferences)
    }
}
