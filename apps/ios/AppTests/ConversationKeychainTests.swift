import XCTest
import Security
import MuralCore
@testable import Mural

@MainActor
final class ConversationKeychainTests: XCTestCase {
    private func service() -> String {
        let name = "com.mural.tests.\(UUID().uuidString)"
        addTeardownBlock {
            try TranslationKeychain.remove(credential: .translation, service: name)
            try TranslationKeychain.remove(credential: .realtimeSpeech, service: name)
            try TranslationKeychain.remove(credential: .learning, service: name)
        }
        return name
    }

    func testCredentialSlotsAreIndependent() throws {
        let name = service()
        try TranslationKeychain.save("translation-fixture", service: name)
        try TranslationKeychain.save("speech-fixture", credential: .realtimeSpeech, service: name)
        try TranslationKeychain.save("learning-fixture", credential: .learning, service: name)
        XCTAssertEqual(TranslationKeychain.read(credential: .learning, service: name), "learning-fixture")
        try TranslationKeychain.remove(credential: .learning, service: name)
        XCTAssertNil(TranslationKeychain.read(credential: .learning, service: name))
        XCTAssertEqual(TranslationKeychain.read(service: name), "translation-fixture")
        XCTAssertEqual(TranslationKeychain.read(credential: .realtimeSpeech, service: name), "speech-fixture")
        try TranslationKeychain.remove(credential: .realtimeSpeech, service: name)
        XCTAssertNil(TranslationKeychain.read(credential: .realtimeSpeech, service: name))
        XCTAssertEqual(TranslationKeychain.read(service: name), "translation-fixture")
    }

    func testOnlyItemNotFoundMeansMissingAndFailedReadsNeverReleaseAKey() throws {
        let endpoint = try XCTUnwrap(URL(string: "https://example.invalid/v1/chat/completions"))
        let data = try JSONEncoder().encode(["endpoint": endpoint.absoluteString, "key": "fixture"])
        for status in [errSecInteractionNotAllowed, errSecNotAvailable, errSecAuthFailed, errSecItemNotFound] {
            let result = TranslationKeychain.resolveAccess(status: status, data: data, for: endpoint)
            XCTAssertEqual(result.status, status == errSecItemNotFound ? .missing : .unavailable)
            XCTAssertFalse(result.status.isPresent)
            XCTAssertNil(result.key)
        }
        XCTAssertEqual(TranslationKeychain.resolveAccess(status: errSecSuccess, data: nil, for: endpoint).status, .unavailable)
        for invalid in [Data(), Data([0xff])] {
            let result = TranslationKeychain.resolveAccess(status: errSecSuccess, data: invalid, for: endpoint)
            XCTAssertEqual(result.status, .unbound)
            XCTAssertTrue(result.status.isPresent)
            XCTAssertNil(result.key)
        }
    }

    func testLegacyOrMismatchedKeyIsNeverUsedForTranslation() throws {
        let name = service()
        let first = try XCTUnwrap(URL(string: "https://one.invalid/v1/chat/completions"))
        let second = try XCTUnwrap(URL(string: "https://one.invalid/v2/chat/completions"))
        XCTAssertEqual(TranslationKeychain.providerAccess(for: first, service: name).status, .missing)
        try TranslationKeychain.save("legacy-fixture", service: name)
        let legacy = TranslationKeychain.providerAccess(for: first, service: name)
        XCTAssertEqual(legacy.status, .unbound)
        XCTAssertNil(legacy.key)
        try TranslationKeychain.saveProviderKey("new-fixture", for: second, service: name)
        let metadata = TranslationKeychain.providerAccess(for: nil, service: name)
        XCTAssertEqual(metadata.status, .bound(second.absoluteString))
        XCTAssertNil(metadata.key)
        XCTAssertNil(TranslationKeychain.providerAccess(for: first, service: name).key)
        XCTAssertEqual(TranslationKeychain.providerAccess(for: second, service: name).key, "new-fixture")
    }

    func testSecretsAreAbsentFromDefaultsAndHistory() throws {
        let name = service()
        let suite = "MuralSecretTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        try TranslationKeychain.save("translation-secret-fixture", service: name)
        try TranslationKeychain.save("realtime-secret-fixture", credential: .realtimeSpeech, service: name)
        let store = TranslationStore(defaults: defaults, historyDirectory: makeHistoryDirectory())
        store.realtimeConfiguration = RealtimeSpeechConfiguration()
        store.saveConversationRecord(ConversationRecord(segment: TranscriptSegment(id: ConversationSegmentID(sessionID: UUID(), sequence: 0), speakerID: "1", languageCode: "en", text: "Hello")))
        for value in defaults.persistentDomain(forName: suite)?.values ?? Dictionary<String, Any>().values {
            if let data = value as? Data {
                let text = String(decoding: data, as: UTF8.self)
                XCTAssertFalse(text.contains("translation-secret-fixture"))
                XCTAssertFalse(text.contains("realtime-secret-fixture"))
            }
        }
    }
}
