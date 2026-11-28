import AVFoundation
import Combine
import XCTest
import MuralCore
@testable import Mural

@MainActor
final class TurnPlaybackTests: XCTestCase {
    private let first = TranslationRecord(sourceLanguage: "日语", targetLanguage: "英语", sourceText: "はい", translatedText: "Yes")
    private let second = TranslationRecord(sourceLanguage: "英语", targetLanguage: "日语", sourceText: "Thank you", translatedText: "ありがとう")

    private func makeModel(_ output: RecordingSpeechOutput) -> TranslationViewModel {
        let name = "TurnPlaybackTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        let store = TranslationStore(defaults: defaults, historyDirectory: makeHistoryDirectory())
        let model = TranslationViewModel(store: store, recognizer: NoMicrophone(), speechOutput: output, credentialService: name)
        model.updateScenePhase(.active)
        return model
    }

    func testSwitchingAndReplayingIgnoresLateCallbacksEvenForTheSameTurn() throws {
        let output = RecordingSpeechOutput()
        let model = makeModel(output)
        model.updateConfiguration { $0.targetLanguage = "德语" }
        model.updateSpeechPreferences { $0.rate = .slow }
        model.toggleSpeech(first)
        let original = try XCTUnwrap(output.spoken.last)
        model.toggleSpeech(second)
        let reply = try XCTUnwrap(output.spoken.last)
        model.toggleSpeech(first)
        let replay = try XCTUnwrap(output.spoken.last)
        XCTAssertEqual(output.turns, [first, second, first])
        XCTAssertEqual(output.spoken.map(\.speechString), ["Yes", "ありがとう", "Yes"])
        XCTAssertEqual(output.rates, [.slow, .slow, .slow])
        XCTAssertEqual(output.stops, 2)
        XCTAssertEqual(output.releases, 2)

        output.onEnd?(original, .finished)
        output.onEnd?(reply, .cancelled)
        XCTAssertEqual(model.speakingTurnID, first.id)
        XCTAssertNil(model.playbackIssue)
        XCTAssertEqual(output.releases, 2)
        output.onEnd?(replay, .finished)
        output.onEnd?(replay, .cancelled)
        XCTAssertNil(model.playbackIssue)
        model.stopSpeaking()
        XCTAssertNil(model.speakingTurnID)
        XCTAssertEqual(output.releases, 3)
        XCTAssertEqual(output.stops, 2)
    }

    func testMediaResetStopsSelectedTurnAndRetiredPlayerCannotStopItsReplay() throws {
        let output = RecordingSpeechOutput()
        let model = makeModel(output)
        model.toggleSpeech(first)
        let original = try XCTUnwrap(output.spoken.last)
        model.mediaServicesWereReset()
        XCTAssertEqual(output.discardedPlayers, 1)
        XCTAssertNil(model.speakingTurnID)
        XCTAssertEqual(model.playbackIssue?.turnID, first.id)
        XCTAssertTrue(model.playbackIssue?.message.contains("系统音频服务已重启") == true)
        output.onEnd?(original, .cancelled)
        XCTAssertEqual(output.spoken.count, 1)
        model.toggleSpeech(first)
        output.onEnd?(original, .finished)
        XCTAssertEqual(output.turns, [first, first])
        XCTAssertEqual(model.speakingTurnID, first.id)
        XCTAssertNil(model.playbackIssue)
        XCTAssertTrue(model.store.records.isEmpty)
    }

    func testPinnedStopOnlyStopsTheDisplayedTurnAndCannotReplayIt() {
        let output = RecordingSpeechOutput()
        let model = makeModel(output)
        model.toggleSpeech(first)
        XCTAssertEqual(model.speakingTurn, first)
        model.toggleSpeech(second)
        model.stopPlayback(of: first.id)
        XCTAssertEqual(model.speakingTurn, second)
        XCTAssertEqual(output.stops, 1)
        model.stopPlayback(of: second.id)
        model.stopPlayback(of: second.id)
        XCTAssertNil(model.speakingTurn)
        XCTAssertNil(model.playbackIssue)
        XCTAssertEqual(output.stops, 2)
        XCTAssertEqual(output.releases, 2)
        XCTAssertEqual(output.turns, [first, second])
        XCTAssertTrue(model.store.records.isEmpty)
    }

    func testSlowReplayRestartsOnlyTheSelectedTranslationWithoutChangingPreferences() throws {
        let output = RecordingSpeechOutput()
        let model = makeModel(output)
        model.updateSpeechPreferences { $0.rate = .fast; $0.selectVoice("chosen-English-voice", for: .en) }
        let settings = model.store.speechPreferences
        var slowSettings = settings
        slowSettings.rate = .slow
        model.sourceText = "未发送的草稿"
        model.toggleSpeech(first)
        let original = try XCTUnwrap(output.spoken.last)
        model.replaySlowly(first)
        let slow = try XCTUnwrap(output.spoken.last)
        XCTAssertFalse(original === slow)
        XCTAssertTrue(model.isSlowReplay)
        XCTAssertEqual(output.spoken.map(\.speechString), [first.translatedText, first.translatedText])
        output.onEnd?(original, .cancelled)
        XCTAssertEqual(model.speakingTurnID, first.id)
        model.toggleSpeech(second)
        output.onEnd?(slow, .finished)
        XCTAssertEqual(model.speakingTurnID, second.id)
        XCTAssertFalse(model.isSlowReplay)
        XCTAssertEqual(output.turns, [first, first, second])
        XCTAssertEqual(output.playbackPreferences, [settings, slowSettings, settings])
        XCTAssertEqual(model.speechPreferences, settings)
        XCTAssertEqual(model.store.speechPreferences, settings)
        XCTAssertEqual(model.sourceText, "未发送的草稿")
        XCTAssertTrue(model.store.records.isEmpty)
    }

    func testPlaybackExcerptFitsOneLineWithoutSplittingGraphemesOrChangingSpeech() {
        let head = String(repeating: "票", count: 39) + "👩🏽‍💻"
        for (source, expected) in [("\n  Hello\n\tworld!  ", "Hello world!"), (head + "  \n", head), (head + "见", head + "…")] {
            let turn = TranslationRecord(sourceLanguage: "英语", targetLanguage: "中文", sourceText: "Test", translatedText: source)
            XCTAssertEqual(turn.playbackExcerpt, expected)
            XCTAssertEqual(turn.translatedText, source)
        }
    }

    func testFailureBelongsToSelectedTurnAndRetryDoesNotRewriteTranslation() {
        let output = RecordingSpeechOutput()
        let model = makeModel(output)
        model.sourceText = "未发送的草稿"
        model.errorMessage = "独立的翻译提示"
        model.toggleSpeech(first)
        output.failure = .missingVoice(second.targetLanguage)
        model.toggleSpeech(second)
        XCTAssertNil(model.speakingTurnID)
        XCTAssertEqual(model.playbackIssue?.turnID, second.id)
        XCTAssertTrue(model.playbackIssue?.message.contains("日语") == true)
        XCTAssertEqual(model.errorMessage, "独立的翻译提示")
        XCTAssertEqual(output.spoken.count, 1)
        XCTAssertEqual(output.releases, 1)

        output.failure = nil
        model.toggleSpeech(second)
        XCTAssertNil(model.playbackIssue)
        XCTAssertEqual(model.speakingTurnID, second.id)
        model.toggleSpeech(second)
        XCTAssertNil(model.speakingTurnID)
        XCTAssertEqual(output.releases, 2)
        XCTAssertEqual(model.sourceText, "未发送的草稿")
        XCTAssertTrue(model.store.records.isEmpty)
    }

    func testPlaybackStopsOnOutputChangeButNotOnUnrelatedRouteNotifications() throws {
        let output = RecordingSpeechOutput()
        output.outputRoute = .headphones
        let model = makeModel(output)
        model.toggleSpeech(first)
        let original = try XCTUnwrap(output.spoken.last)
        model.audioRouteChanged(.categoryChange)
        model.audioRouteChanged(.newDeviceAvailable)
        XCTAssertEqual(model.speakingTurnID, first.id)
        XCTAssertEqual(output.stops, 0)

        output.outputRoute = .speaker
        model.audioRouteChanged(.override)
        model.audioRouteChanged(.routeConfigurationChange)
        XCTAssertNil(model.speakingTurnID)
        XCTAssertEqual(model.playbackIssue?.turnID, first.id)
        let routeIssue = try XCTUnwrap(model.playbackIssue)
        output.onEnd?(original, .cancelled)
        model.interruptAudio()
        model.updateScenePhase(.inactive)
        model.updateScenePhase(.active)
        XCTAssertEqual(model.playbackIssue, routeIssue)
        XCTAssertEqual(output.stops, 1)
        XCTAssertEqual(output.releases, 1)
        XCTAssertEqual(output.spoken.count, 1)

        model.toggleSpeech(first)
        output.onEnd?(original, .cancelled)
        model.audioRouteChanged(.categoryChange)
        XCTAssertEqual(model.speakingTurnID, first.id)
        XCTAssertNil(model.playbackIssue)
        XCTAssertEqual(output.spoken.map(\.speechString), ["Yes", "Yes"])
        XCTAssertTrue(model.store.records.isEmpty)
        model.stopSpeaking()
    }

    func testTypingReplyWithExplicitReturnLanguageNeedsNoProviderAndDoesNotStopAudio() throws {
        let output = RecordingSpeechOutput()
        let model = makeModel(output)
        model.updateConfiguration { $0.service = .custom }
        let turn = TranslationRecord(sourceLanguage: "自动识别", targetLanguage: "英语", sourceText: "是", translatedText: "Yes")
        XCTAssertNil(ReplyDirection(to: turn))
        let direction = try XCTUnwrap(ReplyDirection(to: turn, choosing: .zh))
        model.toggleSpeech(turn)
        XCTAssertTrue(model.needsProviderSetup)
        XCTAssertTrue(model.prepareTypedReply(direction))
        XCTAssertEqual(model.configuration.sourceLanguage, "英语")
        XCTAssertEqual(model.configuration.targetLanguage, "中文")
        XCTAssertEqual(model.speakingTurnID, turn.id)
        XCTAssertEqual(output.stops, 0)
        XCTAssertFalse(model.isTranslating)
        XCTAssertNil(model.activeDeviceRequest)
        XCTAssertTrue(model.store.records.isEmpty)
        model.stopSpeaking()
    }

    func testManualPlaybackWithoutAnActiveOutputReleasesSessionAndAllowsRetry() {
        let output = RecordingSpeechOutput()
        let model = makeModel(output)
        output.routeAtActivation = TurnOutputRoute([])
        model.toggleSpeech(second)
        XCTAssertEqual(model.playbackIssue?.turnID, second.id)
        XCTAssertNil(model.speakingTurnID)
        XCTAssertEqual(output.releases, 1)
        XCTAssertTrue(output.spoken.isEmpty)
        output.routeAtActivation = .headphones
        model.audioRouteChanged(.newDeviceAvailable)
        XCTAssertTrue(output.spoken.isEmpty)
        model.toggleSpeech(second)
        XCTAssertNil(model.playbackIssue)
        XCTAssertEqual(output.spoken.map(\.speechString), ["ありがとう"])
        model.stopSpeaking()
    }

    @available(iOS 18, *)
    func testAutomaticPlaybackFailureKeepsTheCompletedTurnAndManualReplayDoesNotSaveAgain() throws {
        let output = RecordingSpeechOutput()
        let model = makeModel(output)
        model.updateConfiguration { $0.service = .system; $0.sourceLanguage = "自动识别"; $0.targetLanguage = "日语" }
        model.updateSpeechPreferences { $0.autoSpeak = true }
        output.failure = .unavailableOutput
        model.sourceText = "Thank you"
        model.translateNow()
        let request = try XCTUnwrap(model.deviceRequest)
        model.finishDeviceRequest(request, result: .success(.init("ありがとう", sourceLanguage: .init(identifier: "en-US"))))
        let turn = try XCTUnwrap(model.turns.first)
        XCTAssertEqual(turn.effectiveSourceLanguage, "英语")
        XCTAssertEqual(model.playbackIssue?.turnID, turn.id)
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.turnRecovery)
        XCTAssertEqual(output.releases, 0)

        output.failure = nil
        model.toggleSpeech(turn)
        XCTAssertEqual(model.speakingTurnID, turn.id)
        XCTAssertEqual(output.spoken.map(\.speechString), ["ありがとう"])
        XCTAssertEqual(output.turns.last?.targetLanguage, "日语")
        XCTAssertEqual(model.store.records.map(\.id), [turn.id])
        model.stopSpeaking()
    }

    @available(iOS 18, *)
    func testMicrophoneStopsDeliberatelyButAudioInterruptionOffersReplayAfterForegroundReturn() throws {
        let output = RecordingSpeechOutput()
        let model = makeModel(output)
        model.updateConfiguration { $0.service = .system }
        model.toggleSpeech(first)
        model.toggleListening()
        XCTAssertEqual(model.speechPhase, .starting)
        XCTAssertNil(model.speakingTurnID)
        XCTAssertNil(model.playbackIssue)
        model.toggleSpeech(second)
        XCTAssertEqual(output.spoken.count, 1)
        model.toggleListening()
        model.toggleSpeech(second)
        model.interruptAudio()
        let interrupted = try XCTUnwrap(model.playbackIssue)
        XCTAssertEqual(interrupted.turnID, second.id)
        model.updateScenePhase(.background)
        model.toggleSpeech(first)
        model.updateScenePhase(.active)
        XCTAssertNil(model.speakingTurnID)
        XCTAssertEqual(model.playbackIssue, interrupted)
        XCTAssertEqual(output.spoken.count, 2)
        XCTAssertEqual(output.releases, 2)
    }

    func testManualPlaybackChecksForSpeakerBeforeSpeakingAndWaitsForAnotherTap() throws {
        let output = RecordingSpeechOutput()
        output.outputRoute = .headphones
        output.routeAtActivation = .speaker
        let model = makeModel(output)
        model.sourceText = "未发送的草稿"
        model.toggleSpeech(second)
        XCTAssertTrue(output.spoken.isEmpty)
        XCTAssertNil(model.speakingTurnID)
        let issue = try XCTUnwrap(model.playbackIssue)
        XCTAssertEqual(issue.turnID, second.id)
        XCTAssertTrue(issue.message.contains("iPhone 扬声器"))
        XCTAssertEqual(output.releases, 1)
        model.audioRouteChanged(.oldDeviceUnavailable)
        XCTAssertTrue(output.spoken.isEmpty)
        XCTAssertEqual(model.playbackIssue, issue)
        model.toggleSpeech(second)
        XCTAssertEqual(output.spoken.map(\.speechString), [second.translatedText])
        XCTAssertEqual(model.speakingTurnID, second.id)
        XCTAssertNil(model.playbackIssue)
        XCTAssertEqual(model.sourceText, "未发送的草稿")
        XCTAssertTrue(model.store.records.isEmpty)
    }

    func testManualSpeakerGuardAllowsBluetoothProfileChangeButNotAddedSpeaker() {
        let output = RecordingSpeechOutput()
        output.outputRoute = TurnOutputRoute([("call", .bluetoothHFP)])
        output.routeAtActivation = TurnOutputRoute([("music", .bluetoothA2DP)])
        let model = makeModel(output)
        model.toggleSpeech(first)
        XCTAssertEqual(model.speakingTurnID, first.id)
        output.routeAtActivation = TurnOutputRoute([("music", .bluetoothA2DP), ("speaker", .builtInSpeaker)])
        model.toggleSpeech(second)
        XCTAssertNil(model.speakingTurnID)
        XCTAssertEqual(model.playbackIssue?.turnID, second.id)
        XCTAssertEqual(output.spoken.map(\.speechString), [first.translatedText])
        XCTAssertEqual(output.stops, 1)
        XCTAssertEqual(output.releases, 2)
    }

    func testUnidentifiedPortCannotAuthorizeAutomaticAudioOrHideAnAddedSpeaker() {
        let unidentified = TurnOutputRoute([("known", .headphones), ("", .usbAudio)])
        XCTAssertFalse(unidentified.isIdentified)
        XCTAssertEqual(TurnOutputRoute.speaker.newSharedDestinations(after: TurnOutputRoute([("", .headphones)])), ["iPhone 扬声器"])
        XCTAssertEqual(TurnOutputRoute.speaker.newSharedDestinations(after: TurnOutputRoute([])), ["iPhone 扬声器"])
        XCTAssertTrue(TurnOutputRoute.speaker.newSharedDestinations(after: .speaker).isEmpty)
    }

    func testSharedOutputConfirmationIsBoundToTheTurnAndExactDestination() throws {
        let output = RecordingSpeechOutput()
        let model = makeModel(output)
        let room = TurnOutputRoute([("room", .airPlay)])
        let hall = TurnOutputRoute([("hall", .airPlay)])
        model.sourceText = "Unsent draft"
        output.outputRoute = .headphones
        output.routeAtActivation = room
        model.toggleSpeech(first)
        XCTAssertTrue(try XCTUnwrap(model.playbackIssue).message.contains("AirPlay"))
        output.outputRoute = .headphones
        model.toggleSpeech(second)
        XCTAssertEqual(model.playbackIssue?.turnID, second.id)
        output.outputRoute = hall
        output.routeAtActivation = hall
        model.replaySlowly(second)
        XCTAssertEqual(model.playbackIssue?.turnID, second.id)
        XCTAssertTrue(output.spoken.isEmpty)
        XCTAssertEqual(output.releases, 3)
        output.outputRoute = .headphones
        model.replaySlowly(second)
        XCTAssertEqual(output.spoken.map(\.speechString), [second.translatedText])
        XCTAssertEqual(output.rates.last, .slow)
        XCTAssertNil(model.playbackIssue)
        XCTAssertEqual(model.sourceText, "Unsent draft")
        XCTAssertTrue(model.store.records.isEmpty)
    }

    func testInterruptionRevokesConfirmationAndSharedPortTypesCannotHideBehindAnExistingUID() {
        let output = RecordingSpeechOutput()
        let model = makeModel(output)
        for (type, label) in [(AVAudioSession.Port.carAudio, "车载音响"), (.HDMI, "HDMI"), (.displayPort, "DisplayPort"), (.lineOut, "线路输出")] {
            output.outputRoute = TurnOutputRoute([("adapter", .headphones)])
            output.routeAtActivation = TurnOutputRoute([("adapter", type)])
            model.toggleSpeech(first)
            XCTAssertTrue(model.playbackIssue?.message.contains(label) == true)
            model.interruptAudio()
            model.toggleSpeech(first)
            XCTAssertTrue(output.spoken.isEmpty)
            XCTAssertEqual(model.playbackIssue?.turnID, first.id)
            model.stopSpeaking()
        }
    }

    func testSceneChangeBeforeSystemCancellationKeepsReplayOnOriginalTurnOnly() throws {
        let output = RecordingSpeechOutput()
        let model = makeModel(output)
        model.toggleSpeech(first)
        let original = try XCTUnwrap(output.spoken.last)
        model.updateScenePhase(.inactive)
        output.onEnd?(original, .cancelled)
        model.interruptAudio()
        model.updateScenePhase(.background)
        model.updateScenePhase(.active)
        XCTAssertEqual(model.playbackIssue?.turnID, first.id)
        XCTAssertNil(model.speakingTurnID)
        XCTAssertEqual(output.turns, [first])
        XCTAssertEqual(output.releases, 1)
        XCTAssertEqual(output.stops, 1)

        model.toggleSpeech(second)
        output.onEnd?(original, .cancelled)
        XCTAssertNil(model.playbackIssue)
        XCTAssertEqual(model.speakingTurnID, second.id)
        model.toggleSpeech(second)
        XCTAssertNil(model.playbackIssue)
    }

    @available(iOS 18, *)
    func testUnexpectedSpeechCancellationDoesNotCancelNextTranslationOrReplayAutomatically() throws {
        let output = RecordingSpeechOutput()
        let model = makeModel(output)
        model.updateConfiguration { $0.service = .system }
        model.updateSpeechPreferences { $0.autoSpeak = true }
        model.toggleSpeech(first)
        let original = try XCTUnwrap(output.spoken.last)
        model.sourceText = "下一句"
        model.translateNow()
        let pending = try XCTUnwrap(model.deviceRequest)

        output.onEnd?(original, .cancelled)
        output.onEnd?(original, .finished)
        XCTAssertEqual(model.playbackIssue?.turnID, first.id)
        XCTAssertNil(model.speakingTurnID)
        XCTAssertEqual(output.stops, 0)
        XCTAssertEqual(output.releases, 1)
        XCTAssertEqual(model.deviceRequest?.id, pending.id)
        model.finishDeviceRequest(pending, result: .success(.init("Next sentence")))
        XCTAssertEqual(model.playbackIssue?.turnID, first.id)
        XCTAssertEqual(output.turns, [first])

        model.toggleSpeech(first)
        let replay = try XCTUnwrap(output.spoken.last)
        XCTAssertFalse(original === replay)
        XCTAssertEqual(replay.speechString, first.translatedText)
        XCTAssertNil(model.playbackIssue)
        output.onEnd?(original, .cancelled)
        XCTAssertEqual(model.speakingTurnID, first.id)
        output.onEnd?(replay, .finished)
        XCTAssertNil(model.playbackIssue)
        XCTAssertEqual(model.sourceText, "下一句")
        XCTAssertEqual(model.store.records.map(\.translatedText), ["Next sentence"])
    }

    @available(iOS 18, *)
    func testTypingNextTurnStartsBlankAndDoesNotInterruptPreviousPlayback() throws {
        let output = RecordingSpeechOutput()
        let model = makeModel(output)
        model.updateConfiguration { $0.service = .system; $0.sourceLanguage = "英语"; $0.targetLanguage = "日语" }
        model.updateSpeechPreferences { $0.autoSpeak = false }
        model.sourceText = "Thank you"
        model.translateNow()
        let request = try XCTUnwrap(model.deviceRequest)
        model.finishDeviceRequest(request, result: .success(.init("ありがとう")))
        let turn = try XCTUnwrap(model.turns.first)
        model.toggleSpeech(turn)
        model.prepareKeyboardInput()
        XCTAssertEqual(model.sourceText, "")
        model.sourceText = "Next question"
        model.prepareKeyboardInput()
        XCTAssertEqual(model.sourceText, "Next question")
        XCTAssertEqual(model.speakingTurnID, turn.id)
        XCTAssertEqual(output.stops, 0)
        XCTAssertEqual(model.turns.map(\.sourceText), ["Thank you"])
        XCTAssertTrue(model.parkedDrafts.isEmpty)
        model.stopSpeaking()
    }

    @available(iOS 18, *)
    func testSubmittingEditingAndCancellingAnotherTurnKeepTheSelectedAudio() throws {
        let output = RecordingSpeechOutput()
        let model = makeModel(output)
        model.updateConfiguration { $0.service = .system }
        model.updateSpeechPreferences { $0.autoSpeak = true }
        model.toggleSpeech(first)
        let playing = try XCTUnwrap(output.spoken.first)

        model.sourceText = "明天见"
        model.translateNow()
        let edited = try XCTUnwrap(model.deviceRequest)
        model.sourceText = "周一见"
        model.finishDeviceRequest(edited, result: .success(.init("Stale")))
        model.translateNow()
        let cancelled = try XCTUnwrap(model.deviceRequest)
        model.cancelPendingTranslation()
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        XCTAssertEqual(model.sourceText, "周一见")
        model.finishDeviceRequest(cancelled, result: .success(.init("Late")))
        XCTAssertTrue(model.turns.isEmpty)
        XCTAssertEqual(model.speakingTurnID, first.id)
        XCTAssertEqual(output.stops, 0)

        model.translateNow()
        let retry = try XCTUnwrap(model.deviceRequest)
        output.onEnd?(playing, .finished)
        model.finishDeviceRequest(retry, result: .success(.init("See you Monday")))
        XCTAssertEqual(model.store.records.map(\.translatedText), ["See you Monday"])
        XCTAssertEqual(output.turns, [first])
        XCTAssertNil(model.speakingTurnID)
        XCTAssertEqual(output.releases, 1)
    }

    @available(iOS 18, *)
    func testManualPlaybackDuringTranslationSuppressesOnlyThatTurnsAutomaticReading() throws {
        let output = RecordingSpeechOutput()
        let model = makeModel(output)
        model.updateConfiguration { $0.service = .system }
        model.updateSpeechPreferences { $0.autoSpeak = true }
        model.sourceText = "你好"
        model.translateNow()
        let pending = try XCTUnwrap(model.deviceRequest)
        model.toggleSpeech(second)
        model.toggleSpeech(second)
        model.finishDeviceRequest(pending, result: .success(.init("Hello")))
        XCTAssertEqual(output.turns, [second])
        XCTAssertNil(model.speakingTurnID)

        model.sourceText = "再见"
        model.translateNow()
        model.finishDeviceRequest(try XCTUnwrap(model.deviceRequest), result: .success(.init("Goodbye")))
        let next = try XCTUnwrap(model.turns.last)
        XCTAssertEqual(output.turns, [second, next])
        XCTAssertEqual(model.speakingTurnID, next.id)
        XCTAssertEqual(model.turns.map(\.translatedText), ["Hello", "Goodbye"])
    }

    @available(iOS 18, *)
    func testCompletedSlowReplayDoesNotRearmPendingAutoSpeechOrSlowDownTheNextTurn() throws {
        let output = RecordingSpeechOutput()
        let model = makeModel(output)
        model.updateConfiguration { $0.service = .system }
        model.updateSpeechPreferences { $0.autoSpeak = true; $0.rate = .fast }
        model.sourceText = "你好"
        model.translateNow()
        let pending = try XCTUnwrap(model.deviceRequest)
        model.replaySlowly(second)
        output.onEnd?(try XCTUnwrap(output.spoken.last), .finished)
        XCTAssertFalse(model.isSlowReplay)
        model.finishDeviceRequest(pending, result: .success(.init("Hello")))
        XCTAssertNil(model.speakingTurnID)
        model.sourceText = "再见"
        model.translateNow()
        model.finishDeviceRequest(try XCTUnwrap(model.deviceRequest), result: .success(.init("Goodbye")))
        XCTAssertEqual(output.spoken.map(\.speechString), [second.translatedText, "Goodbye"])
        XCTAssertEqual(output.rates, [.slow, .fast])
        XCTAssertFalse(model.isSlowReplay)
    }

    func testPlaybackInterruptedByLeavingTheAppIsReportedOnceAfterReturningAndOnlyWhileStillShown() throws {
        let output = RecordingSpeechOutput()
        let model = makeModel(output)
        var events: [ConversationStatusEvent] = []
        let feedback = model.statusEvents.sink { events.append($0) }
        model.toggleSpeech(first)
        model.updateScenePhase(.inactive)
        let issue = try XCTUnwrap(model.playbackIssue)
        model.updateScenePhase(.background)
        XCTAssertTrue(events.isEmpty)
        model.updateScenePhase(.active)
        XCTAssertEqual(events, [.notice(issue.message)])
        XCTAssertNil(events.last?.haptic)

        model.toggleSpeech(first)
        XCTAssertEqual(model.speakingTurnID, first.id)
        model.updateScenePhase(.inactive)
        model.stopSpeaking()
        model.updateScenePhase(.active)
        XCTAssertNil(model.playbackIssue)
        XCTAssertEqual(events.count, 1)
        withExtendedLifetime(feedback) {}
    }

    @available(iOS 18, *)
    func testStatusFeedbackStaysQuietForTranslationsReadAloudAndReportsAPlaybackFailureOnce() throws {
        let output = RecordingSpeechOutput()
        let model = makeModel(output)
        var events: [ConversationStatusEvent] = []
        let feedback = model.statusEvents.sink { events.append($0) }
        model.updateConfiguration { $0.service = .system; $0.sourceLanguage = "中文"; $0.targetLanguage = "英语" }
        model.updateSpeechPreferences { $0.autoSpeak = true }
        model.sourceText = "你好"
        model.translateNow()
        model.finishDeviceRequest(try XCTUnwrap(model.deviceRequest), result: .success(.init("Hello")))
        XCTAssertEqual(model.speakingTurnID, model.turns.last?.id)
        XCTAssertEqual(events, [.completed(targetLanguage: "英语", readAloud: true)])
        XCTAssertNil(events.last?.announcement)
        XCTAssertEqual(events.last?.haptic, .success)

        model.stopSpeaking()
        output.failure = .unavailableOutput
        model.sourceText = "再见"
        model.translateNow()
        model.finishDeviceRequest(try XCTUnwrap(model.deviceRequest), result: .success(.init("Goodbye")))
        let issue = try XCTUnwrap(model.playbackIssue)
        XCTAssertEqual(issue.turnID, model.turns.last?.id)
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events.last, .failed(issue.message))
        XCTAssertEqual(events.last?.announcement, issue.message)
        XCTAssertEqual(events.last?.haptic, .error)
        XCTAssertEqual(model.turns.map(\.translatedText), ["Hello", "Goodbye"])
        withExtendedLifetime(feedback) {}
    }

    @available(iOS 18, *)
    func testChangedRouteAtActivationSkipsAutomaticSpeechButManualTapUsesNewRoute() throws {
        let output = RecordingSpeechOutput()
        output.outputRoute = .headphones
        let model = makeModel(output)
        model.updateConfiguration { $0.service = .system }
        model.updateSpeechPreferences { $0.autoSpeak = true }
        model.sourceText = "你好"
        model.translateNow()
        output.routeAtActivation = .speaker
        model.finishDeviceRequest(try XCTUnwrap(model.deviceRequest), result: .success(.init("Hello")))
        let turn = try XCTUnwrap(model.turns.first)
        XCTAssertTrue(output.spoken.isEmpty)
        XCTAssertNil(model.speakingTurnID)
        XCTAssertEqual(output.releases, 1)
        XCTAssertEqual(model.playbackIssue?.turnID, turn.id)
        model.toggleSpeech(turn)
        XCTAssertEqual(output.spoken.map(\.speechString), ["Hello"])
        XCTAssertEqual(model.speakingTurnID, turn.id)
        XCTAssertNil(model.playbackIssue)
        XCTAssertEqual(model.store.records, [turn])
    }

    @available(iOS 18, *)
    func testUnknownStartingOutputDoesNotAuthorizeLaterAutomaticPlayback() throws {
        let output = RecordingSpeechOutput()
        output.outputRoute = TurnOutputRoute([])
        let model = makeModel(output)
        model.updateConfiguration { $0.service = .system }
        model.updateSpeechPreferences { $0.autoSpeak = true }
        model.sourceText = "你好"
        model.translateNow()
        output.outputRoute = .speaker
        model.finishDeviceRequest(try XCTUnwrap(model.deviceRequest), result: .success(.init("Hello")))
        XCTAssertTrue(output.turns.isEmpty)
        XCTAssertEqual(output.releases, 0)
        XCTAssertEqual(model.turns.map(\.translatedText), ["Hello"])
    }

    @available(iOS 18, *)
    func testForegroundReturnBeforeDeviceResultDoesNotRearmTheSpeaker() throws {
        let output = RecordingSpeechOutput()
        let model = makeModel(output)
        model.updateConfiguration { $0.service = .system }
        model.updateSpeechPreferences { $0.autoSpeak = true }
        model.sourceText = "你好"
        model.translateNow()
        let pending = try XCTUnwrap(model.deviceRequest)
        model.updateScenePhase(.inactive)
        model.updateScenePhase(.active)
        model.finishDeviceRequest(pending, result: .success(.init("Hello")))
        let turn = try XCTUnwrap(model.turns.first)
        XCTAssertTrue(output.spoken.isEmpty)
        XCTAssertEqual(model.store.records, [turn])
        model.toggleSpeech(turn)
        XCTAssertEqual(output.turns, [turn])
        XCTAssertTrue(model.speechPreferences.autoSpeak)
    }

    func testSystemUtteranceUsesTranslatedTextMatchingVoiceAndSelectedRate() throws {
        let hasEnglishVoice = AVSpeechSynthesisVoice.speechVoices().contains { SpeechVoiceCatalog.matchesLanguage($0.language, locale: "en-US") }
        guard hasEnglishVoice else { throw XCTSkip("No English synthesis voice installed on this runner") }
        let utterance = try SystemTurnSpeechOutput.makeUtterance(for: first, preferences: SpeechPreferences(rate: .slow))
        XCTAssertEqual(utterance.speechString, first.translatedText)
        let voice = try XCTUnwrap(utterance.voice)
        XCTAssertTrue(SpeechVoiceCatalog.matchesLanguage(voice.language, locale: "en-US"))
        XCTAssertEqual(utterance.rate, Float(SpeechRate.slow.value), accuracy: 0.001)
    }

    func testSystemUtteranceUsesSelectedTargetVoiceAndFallsBackWithinThatLanguage() throws {
        let options = SpeechVoiceCatalog.options(for: .en)
        let defaultID = SpeechVoiceCatalog.voice(for: first.targetLanguage, preferences: SpeechPreferences())?.identifier
        guard let chosen = options.first(where: { $0.id != defaultID }) ?? options.first else { throw XCTSkip("No English voice installed on this runner") }
        var preferences = SpeechPreferences(rate: .slow)
        preferences.selectVoice(chosen.id, for: .en, locale: chosen.language)
        preferences.selectVoice("other-language-choice", for: .ja)
        let selected = try SystemTurnSpeechOutput.makeUtterance(for: first, preferences: preferences)
        XCTAssertEqual(selected.voice?.identifier, chosen.id)
        preferences.selectVoice("removed-voice", for: .en, locale: chosen.language)
        let regional = try SystemTurnSpeechOutput.makeUtterance(for: first, preferences: preferences)
        let expectedRegion = Locale.Language(identifier: chosen.language).maximalIdentifier
        XCTAssertEqual(regional.voice?.identifier, options.first { Locale.Language(identifier: $0.language).maximalIdentifier == expectedRegion }?.id)
        XCTAssertEqual(preferences.preferredVoice(for: .en), "removed-voice")
        preferences.selectVoice("removed-voice", for: .en)
        let fallback = try SystemTurnSpeechOutput.makeUtterance(for: first, preferences: preferences)
        XCTAssertTrue(SpeechVoiceCatalog.matchesLanguage(try XCTUnwrap(fallback.voice).language, locale: "en-US"))
        XCTAssertEqual(fallback.speechString, first.translatedText)
    }

    func testVoiceSelectionNeverTreatsSharedPrefixOrUnknownTargetAsAMatch() {
        XCTAssertTrue(SpeechVoiceCatalog.matchesLanguage("en-GB", locale: "en-US"))
        XCTAssertFalse(SpeechVoiceCatalog.matchesLanguage("arn-CL", locale: "ar-SA"))
        XCTAssertFalse(SpeechVoiceCatalog.matchesLanguage("hil-PH", locale: "hi-IN"))
        XCTAssertNil(SpeechVoiceCatalog.voice(for: "未识别", preferences: SpeechPreferences()))
        let unknown = TranslationRecord(sourceLanguage: "英语", targetLanguage: "未识别", sourceText: "Hi", translatedText: "译文")
        XCTAssertThrowsError(try SystemTurnSpeechOutput().preparePlayback(for: unknown, preferences: SpeechPreferences())) { error in
            XCTAssertTrue(error.localizedDescription.contains("未识别"))
        }
    }
}

private extension TurnOutputRoute {
    static let speaker = Self([("speaker", .builtInSpeaker)])
    static let headphones = Self([("headphones", .headphones)])
}

@MainActor
final class RecordingSpeechOutput: TurnSpeechOutput {
    var onEnd: ((AVSpeechUtterance, TurnSpeechEnd) -> Void)?
    var outputRoute = TurnOutputRoute.speaker
    var routeAtActivation: TurnOutputRoute?
    var failure: TurnSpeechError?
    var turns: [TranslationRecord] = []
    var playbackPreferences: [SpeechPreferences] = []
    var rates: [SpeechRate] { playbackPreferences.map(\.rate) }
    var spoken: [AVSpeechUtterance] = []
    var stops = 0
    var releases = 0
    private(set) var discardedPlayers = 0

    func preparePlayback(for turn: TranslationRecord, preferences: SpeechPreferences) throws -> AVSpeechUtterance {
        if let failure { throw failure }
        if let routeAtActivation { outputRoute = routeAtActivation }
        turns.append(turn)
        playbackPreferences.append(preferences)
        return AVSpeechUtterance(string: turn.translatedText)
    }

    func speak(_ utterance: AVSpeechUtterance) { spoken.append(utterance) }
    func stop() {
        stops += 1
        if let last = spoken.last { onEnd?(last, .cancelled) }
    }
    func releaseAudio() { releases += 1 }
    func discardPlaybackAfterMediaReset() { discardedPlayers += 1 }
}

@MainActor
private final class NoMicrophone: SpeechCapturing {
    var permissionStep: SpeechPermissionStep { .blocked(.microphoneDenied) }
    var inputRoute: CaptureInputRoute { CaptureInputRoute([]) }
    func requestAccess() async -> SpeechPermissionIssue? { .microphoneDenied }
    func start(locale: Locale, onDeviceOnly: Bool, receive: @escaping @MainActor @Sendable (SpeechCaptureEvent) -> Void) throws -> Set<String> { XCTFail("Unexpected microphone access"); return [] }
    func endInput() {}
    func cancel() {}
    func discardCaptureAfterMediaReset() {}
}
