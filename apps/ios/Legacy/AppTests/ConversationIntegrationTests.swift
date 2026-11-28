import AVFoundation
import XCTest
import MuralCore
@testable import Mural

@MainActor
final class ConversationIntegrationTests: XCTestCase {
    func testConversationPipelineProducesAllTargetTranslationsAndSelectedSpeech() async throws {
        let suite = "mural-conversation-integration-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TranslationStore(defaults: defaults)
        store.conversationPreferences = ConversationPreferences(receiverLanguages: [.zh, .en, .ja], playbackLanguage: .zh)
        let api = ControlledConversationAPI(), transport = TestConversationTransport(), player = TestConversationPlayer()
        let model = ConversationViewModel(store: store, api: api, transport: transport, player: player, credentialReader: { _ in "fixture" })
        defer { model.interrupt(reason: "Test cleanup"); api.cleanup() }
        await model.start()
        try transport.commit(text: "Hello", speaker: "1", language: "en")
        try transport.commit(text: "你好", speaker: "2", language: "zh")
        try transport.commit(text: "こんにちは", speaker: "3", language: "ja")
        await settleConversationTasks()
        for index in 0..<6 {
            XCTAssertGreaterThan(api.requests.count, index)
            api.complete(index, text: "translated \(index)")
            await settleConversationTasks()
        }
        let records = Array(model.records.reversed())
        XCTAssertEqual(records.map { $0.segment.speakerID }, ["1", "2", "3"])
        XCTAssertEqual(records.map { $0.translations.map(\.targetLanguage) }, [[.zh, .ja], [.en, .ja], [.zh, .en]])
        XCTAssertTrue(records.allSatisfy { $0.translations.allSatisfy { $0.status == .completed } })
        XCTAssertEqual(player.played.map(\.text), ["translated 0"])
        player.complete(0)
        XCTAssertEqual(player.played.map(\.text), ["translated 0", "translated 4"])
        XCTAssertTrue(player.played.allSatisfy { $0.targetLanguage == .zh })
        XCTAssertTrue(transport.capturing)
    }

    func testSwitchingModesReleasesPreviousMicrophoneOwner() async throws {
        let suite = "mural-microphone-owner-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TranslationStore(defaults: defaults)
        let api = ControlledConversationAPI(), transport = TestConversationTransport()
        let conversation = ConversationViewModel(store: store, api: api, transport: transport, player: TestConversationPlayer(), credentialReader: { _ in "fixture" })
        var permission: CheckedContinuation<Bool, Never>?
        let requested = expectation(description: "Single speech permission requested")
        let recognizer = SpeechRecognizer(authorize: {
            await withCheckedContinuation { permission = $0; requested.fulfill() }
        })
        let single = TranslationViewModel(store: store, api: api, recognizer: recognizer)
        let coordinator = TranslationSessionCoordinator(single: single, conversation: conversation)
        single.beginListening()
        await fulfillment(of: [requested], timeout: 2)
        coordinator.select(.conversation)
        permission?.resume(returning: true); permission = nil
        await settleConversationTasks()
        XCTAssertFalse(single.isStarting)
        XCTAssertFalse(recognizer.isListening)
        await conversation.start()
        XCTAssertTrue(transport.capturing)
        coordinator.select(.single)
        XCTAssertFalse(transport.capturing)
        XCTAssertEqual(conversation.state, .failed)
        api.cleanup()
    }

    func testWordsTabStopsConversationCapture() async throws {
        let suite = "mural-words-tab-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TranslationStore(defaults: defaults)
        let api = ControlledConversationAPI(), transport = TestConversationTransport()
        let conversation = ConversationViewModel(store: store, api: api, transport: transport, player: TestConversationPlayer(), credentialReader: { _ in "fixture" })
        let single = TranslationViewModel(store: store, api: api)
        defer { conversation.interrupt(reason: "Test cleanup"); api.cleanup() }
        await conversation.start()
        XCTAssertTrue(transport.capturing)
        TranslationSessionCoordinator(single: single, conversation: conversation).select(.words)
        XCTAssertFalse(transport.capturing)
        XCTAssertFalse(single.isListening)
    }

    func testSettingsChangeCancelsActiveSessionBeforePersistingNewSettings() async throws {
        let suite = "mural-conversation-settings-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TranslationStore(defaults: defaults)
        let api = ControlledConversationAPI(), transport = TestConversationTransport(), player = TestConversationPlayer()
        let model = ConversationViewModel(store: store, api: api, transport: transport, player: player, credentialReader: { _ in "fixture" })
        defer { model.interrupt(reason: "Test cleanup"); api.cleanup() }
        await model.start()
        try transport.commit()
        await settleConversationTasks()
        model.updateRealtimeConfiguration { $0.webSocketURL = "wss://example.com/new-endpoint" }
        XCTAssertFalse(transport.capturing)
        XCTAssertEqual(store.realtimeConfiguration.webSocketURL, "wss://example.com/new-endpoint")
        api.complete(0, text: "stale")
        await settleConversationTasks()
        XCTAssertNil(model.records.first?.translations.first?.text)
        XCTAssertTrue(player.played.isEmpty)
    }

    func testLateSingleSpeechDelegateDoesNotDeactivateConversationAudio() async throws {
        let suite = "mural-late-single-audio-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var releases = 0
        let model = TranslationViewModel(store: TranslationStore(defaults: defaults), releaseSpeechAudio: { releases += 1 })
        model.suspend()
        model.speechSynthesizer(AVSpeechSynthesizer(), didCancel: AVSpeechUtterance(string: "old"))
        await settleConversationTasks()
        XCTAssertEqual(releases, 0)
    }
}
