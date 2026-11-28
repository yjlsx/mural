import AVFoundation
import XCTest
import MuralCore
@testable import Mural

@MainActor
final class ConversationSpeechPlayerTests: XCTestCase {
    private func item(_ sequence: Int = 0, voice: String? = nil) -> ConversationSpeechItem {
        ConversationSpeechItem(segmentID: ConversationSegmentID(sessionID: UUID(), sequence: sequence), targetLanguage: .zh, text: "你好", voiceIdentifier: voice)
    }

    func testSharedCapturePlaybackNeverSwitchesToPlaybackOnlyCategory() throws {
        let synth = TestConversationSynthesizer()
        var acquisitions = 0, releases = 0
        let player = ConversationSpeechPlayer(synthesizer: synth, activateStandalone: { acquisitions += 1 }, releaseStandalone: { releases += 1 })
        try player.play(item(), audioMode: .sharedCapture)
        player.stop()
        XCTAssertEqual(acquisitions, 0)
        XCTAssertEqual(releases, 0)
    }

    func testMissingVoiceFallsBackToTargetLanguage() throws {
        let synth = TestConversationSynthesizer()
        let player = ConversationSpeechPlayer(synthesizer: synth, activateStandalone: {}, releaseStandalone: {})
        try player.play(item(voice: "nonexistent-fixture"), audioMode: .sharedCapture)
        XCTAssertEqual(synth.utterances.first?.voice?.language.prefix(2), "zh")
        player.stop()
    }

    func testStopAndLateDelegateCallbackCannotCompleteNewItem() throws {
        let synth = TestConversationSynthesizer()
        let player = ConversationSpeechPlayer(synthesizer: synth, activateStandalone: {}, releaseStandalone: {})
        var completed: [ConversationSegmentID] = []
        player.onCompletion = { id, success in if success { completed.append(id) } }
        try player.play(item(0), audioMode: .sharedCapture)
        let old = try XCTUnwrap(synth.utterances.first)
        player.stop()
        let current = item(1)
        try player.play(current, audioMode: .sharedCapture)
        synth.onFinish?(old, true)
        XCTAssertTrue(completed.isEmpty)
        synth.onFinish?(try XCTUnwrap(synth.utterances.last), true)
        XCTAssertEqual(completed, [current.segmentID])
    }

    func testStandaloneCompletionReleasesOnlyOwnedSession() throws {
        let synth = TestConversationSynthesizer()
        var releases = 0
        let player = ConversationSpeechPlayer(synthesizer: synth, activateStandalone: {}, releaseStandalone: { releases += 1 })
        try player.play(item(), audioMode: .standalonePlayback)
        synth.onFinish?(try XCTUnwrap(synth.utterances.last), true)
        XCTAssertEqual(releases, 1)
        player.stop()
        XCTAssertEqual(releases, 1)
    }

    func testDeletingManuallySpokenHistoryReleasesOwnedAudioOnlyOnce() throws {
        let suite = "mural-deleted-manual-speech-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = TranslationStore(defaults: defaults)
        let segment = conversationSegment(0, sessionID: UUID())
        store.saveConversationRecord(ConversationRecord(segment: segment, translations: [
            ConversationTranslation(targetLanguage: .zh, status: .completed, text: "你好")
        ]))
        let synth = TestConversationSynthesizer()
        var acquisitions = 0, releases = 0
        let player = ConversationSpeechPlayer(synthesizer: synth, activateStandalone: { acquisitions += 1 }, releaseStandalone: { releases += 1 })
        let model = ConversationViewModel(store: store, transport: TestConversationTransport(), player: player, credentialReader: { _ in nil })
        defer { model.interrupt(reason: "Test cleanup") }
        model.speak(id: segment.id, target: .zh)
        let old = try XCTUnwrap(synth.utterances.first)
        XCTAssertEqual(store.conversationRecords.first?.playbackStatus, .speaking)
        XCTAssertEqual(acquisitions, 1)
        model.deleteRecord(id: segment.id)
        XCTAssertEqual(releases, 1)
        XCTAssertTrue(store.conversationRecords.isEmpty)
        XCTAssertTrue(model.records.isEmpty)
        synth.onFinish?(old, true)
        player.stop()
        XCTAssertEqual(releases, 1)
        XCTAssertTrue(store.conversationRecords.isEmpty)
    }
}

@MainActor
private final class TestConversationSynthesizer: ConversationSpeechSynthesizing {
    var onFinish: ((AVSpeechUtterance, Bool) -> Void)?
    var utterances: [AVSpeechUtterance] = []
    func speak(_ utterance: AVSpeechUtterance) { utterances.append(utterance) }
    func stop() {}
}
