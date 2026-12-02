import AVFoundation
import Combine
import Speech
import Translation
import UIKit
import UniformTypeIdentifiers
import XCTest
import MuralCore
@testable import Mural

extension TranslationViewModel {
    func toggleListening(reply: ReplyDirection? = nil) { performRecordingControl(recordingControl, reply: reply) }
}

@MainActor
final class TranslationLifecycleTests: XCTestCase {
    private func makeModel(api: SuspendedTranslationAPI, recognizer: (any SpeechCapturing)? = nil, audioReadyTimeout: Duration = .seconds(8), firstTextTimeout: Duration = .seconds(30), finalResultTimeout: Duration = .seconds(2), previewInterval: Duration = .milliseconds(1200), speechOutput: (any TurnSpeechOutput)? = nil, credentialService: String = "com.mural.tests.\(UUID().uuidString)", credentialReader: @escaping TranslationKeychain.ProviderReader = TranslationKeychain.providerAccess(for:service:)) -> TranslationViewModel {
        let name = "MuralTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        addTeardownBlock { try TranslationKeychain.remove(service: credentialService) }
        let model = TranslationViewModel(store: TranslationStore(defaults: defaults, historyDirectory: makeHistoryDirectory()), api: api, recognizer: recognizer, audioReadyTimeout: audioReadyTimeout, firstTextTimeout: firstTextTimeout, finalResultTimeout: finalResultTimeout, previewInterval: previewInterval, speechOutput: speechOutput, credentialService: credentialService, credentialReader: credentialReader)
        XCTAssertNoThrow(try model.saveTranslationKey("test-fixture"))
        model.updateConfiguration { $0.sourceLanguage = "自动识别"; $0.targetLanguage = "中文" }
        model.updateSpeechPreferences { $0.autoSpeak = false; $0.automaticMicrophoneLanguage = .en }
        model.updateScenePhase(.active)
        return model
    }

    func testExplicitCopyWritesOnlyTheSelectedTextWithLocalScopeAndItemExpiration() {
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("Copy must not translate") })
        model.sourceText = "An unrelated private draft"
        let text = " 明天见 👋\nÀ demain ! "
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        let now = Date.now
        var writes = 0
        let copied = model.copy(text, now: now) { items, options in
            writes += 1
            XCTAssertEqual(items.count, 1)
            XCTAssertEqual(items.first as? [String: String], [UTType.utf8PlainText.identifier: text])
            XCTAssertEqual(options[.localOnly] as? Bool, true)
            XCTAssertEqual(options[.expirationDate] as? Date, now.addingTimeInterval(600))
            board.setItems(items, options: options)
        }
        XCTAssertEqual(writes, 1)
        XCTAssertTrue(copied)
        XCTAssertEqual(board.string, text)
        XCTAssertEqual(model.noticeMessage, "已复制到本机剪贴板，请在 10 分钟内粘贴。")
        XCTAssertEqual(TranslationViewModel.copiedNotice, model.noticeMessage)
        let copiedNothing = model.copy("") { _, _ in XCTFail("An empty copy must not overwrite the clipboard") }
        XCTAssertFalse(copiedNothing)
        model.noticeMessage = nil
        var historyWrites = 0
        let copiedFromHistory = model.copy(text, now: now, showsNotice: false) { items, options in
            historyWrites += 1
            XCTAssertEqual(items.first as? [String: String], [UTType.utf8PlainText.identifier: text])
            XCTAssertEqual(options[.localOnly] as? Bool, true)
            XCTAssertEqual(options[.expirationDate] as? Date, now.addingTimeInterval(600))
        }
        XCTAssertTrue(copiedFromHistory)
        XCTAssertEqual(historyWrites, 1)
        XCTAssertNil(model.noticeMessage, "A copy made on the history page must not leave a notice in the conversation")
        XCTAssertEqual(model.sourceText, "An unrelated private draft")
        XCTAssertTrue(model.store.records.isEmpty)
    }

    func testDisplayReadsUseSnapshotButStartingSpeechChecksCurrentKey() throws {
        let service = "com.mural.tests.\(UUID().uuidString)"
        let capture = ScriptedSpeechCapture()
        capture.authorize = { XCTFail("No permission prompt without a current key"); return false }
        let api = SuspendedTranslationAPI { XCTFail("No request without a current key") }
        let model = makeModel(api: api, recognizer: capture, credentialService: service)
        try TranslationKeychain.remove(service: service)
        for index in 1...32 {
            model.sourceText = "Draft \(index)"
            XCTAssertTrue(model.hasTranslationKey)
            XCTAssertTrue(model.hasProviderKey)
            XCTAssertFalse(model.needsProviderSetup)
            XCTAssertTrue(model.deliveryDescription.contains("api.openai.com"))
        }
        model.toggleListening()
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertTrue(model.needsProviderSetup)
        XCTAssertFalse(model.hasTranslationKey)
        XCTAssertTrue(capture.onDeviceOnlyRequests.isEmpty)
        XCTAssertEqual(model.sourceText, "Draft 32")
    }

    func testPermissionGrantDoesNotStartMicAfterKeyDisappears() async {
        let service = "com.mural.tests.\(UUID().uuidString)"
        let capture = ScriptedSpeechCapture()
        capture.permissionStep = .askRecognition
        capture.authorize = {
            do { try TranslationKeychain.remove(service: service) }
            catch { XCTFail("Unable to remove the test key: \(error)") }
            return true
        }
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("Unexpected request") }, recognizer: capture, credentialService: service)
        let stopped = expectation(description: "Pending recording declined")
        let observer = model.$speechPhase.dropFirst().first(where: { $0 == .idle }).sink { _ in stopped.fulfill() }
        model.toggleListening()
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertTrue(capture.onDeviceOnlyRequests.isEmpty)
        XCTAssertTrue(model.needsProviderSetup)
        withExtendedLifetime(observer) {}
    }

    func testUnreadableKeychainPreservesKeyConsentAndDraftUntilExplicitRetry() async throws {
        let service = "com.mural.tests.\(UUID().uuidString)"
        var unreadable = false
        let api = SuspendedTranslationAPI { XCTFail("Status checks must not send anything") }
        let capture = ScriptedSpeechCapture()
        capture.authorize = { XCTFail("No permission prompt before a key can be read"); return false }
        let model = makeModel(api: api, recognizer: capture, credentialService: service, credentialReader: { endpoint, name in
            unreadable ? (.unavailable, nil) : TranslationKeychain.providerAccess(for: endpoint, service: name)
        })
        let config = model.configuration
        let endpoint = try XCTUnwrap(config.endpointURL)
        let modelsURL = try XCTUnwrap(config.modelsURL)
        let hint = TranslationKeychain.KeychainError.unavailable.localizedDescription
        model.sourceText = "Two tickets, please."
        unreadable = true
        model.translateNow()
        model.toggleListening()
        XCTAssertTrue(model.keychainUnavailable && model.needsProviderSetup)
        XCTAssertFalse(model.hasTranslationKey || model.hasProviderKey)
        XCTAssertTrue(model.deliveryDescription.contains("暂不可读"))
        XCTAssertEqual(model.errorMessage, hint)
        XCTAssertEqual(model.speechPhase, .idle)
        model.testConnection()
        XCTAssertEqual(model.connectionTest, .failed(hint))
        for draftKey in ["", "unsaved-fixture"] {
            model.fetchModels(baseURL: config.baseURL, draftKey: draftKey, confirmedURL: modelsURL)
            XCTAssertEqual(model.modelCatalog, .failed(hint))
        }
        XCTAssertThrowsError(try model.configureProvider(baseURL: config.baseURL, model: "other", key: nil))
        XCTAssertThrowsError(try model.saveTranslationKey("replacement-fixture"))
        XCTAssertThrowsError(try model.removeTranslationKey())
        model.refreshCredentialStatus()
        XCTAssertTrue(model.keychainUnavailable)
        XCTAssertEqual(model.configuration, config)
        XCTAssertEqual(model.store.configuration, config)
        XCTAssertEqual(TranslationKeychain.providerAccess(for: endpoint, service: service).key, "test-fixture")

        unreadable = false
        model.refreshCredentialStatus()
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(model.connectionTest, .idle)
        XCTAssertEqual(model.modelCatalog, .idle)
        XCTAssertTrue(model.hasProviderKey && !model.needsProviderSetup)
        XCTAssertEqual(model.sourceText, "Two tickets, please.")
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        XCTAssertFalse(model.isTranslating)
        XCTAssertTrue(capture.onDeviceOnlyRequests.isEmpty && api.catalogKeys.isEmpty && api.requestedTexts.isEmpty)
        XCTAssertTrue(model.turns.isEmpty && model.store.records.isEmpty)
        let sent = expectation(description: "User sends the preserved draft")
        api.onRequest = { sent.fulfill() }
        model.translateNow()
        await fulfillment(of: [sent], timeout: 2)
        XCTAssertEqual(api.apiKey, "test-fixture")
        XCTAssertEqual(api.requestedTexts, ["Two tickets, please."])
        let saved = expectation(description: "Only the explicit translation is saved")
        let observer = model.$turns.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        api.finish("请给我两张票。")
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(model.store.records.map(\.translatedText), ["请给我两张票。"])
        withExtendedLifetime(observer) {}
    }

    func testUnlockDuringPausedPreviewDoesNotSendFinalOrRestartPreviews() async throws {
        var unreadable = false
        let capture = ScriptedSpeechCapture()
        let api = SuspendedTranslationAPI { XCTFail("Unlocking must not send a preview or final") }
        let model = makeModel(api: api, recognizer: capture, previewInterval: .zero, credentialReader: { endpoint, service in
            unreadable ? (.unavailable, nil) : TranslationKeychain.providerAccess(for: endpoint, service: service)
        })
        await startSpeech(model, capture: capture, previewEndpoint: model.configuration.endpointURL)
        unreadable = true
        let paused = expectation(description: "The unreadable key stops previews")
        let observer = model.$previewInterruption.compactMap { $0 }.first().sink { _ in paused.fulfill() }
        capture.receive?(.partial("Two"))
        await fulfillment(of: [paused], timeout: 2)
        XCTAssertTrue(model.keychainUnavailable)
        unreadable = false
        model.refreshCredentialStatus()
        XCTAssertFalse(model.livePreviewsEnabled)
        XCTAssertEqual(model.speechPhase, .listening)
        capture.receive?(.partial("Two tickets"))
        model.toggleListening()
        capture.receive?(.final("Two tickets, please."))
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        XCTAssertEqual(model.sourceText, "Two tickets, please.")
        XCTAssertFalse(model.isTranslating)
        XCTAssertTrue(api.requestedTexts.isEmpty && model.store.records.isEmpty)
        withExtendedLifetime(observer) {}
    }

    func testForegroundRefreshRestoresDisplayButNeverResendsUnsentDraft() throws {
        let service = "com.mural.tests.\(UUID().uuidString)"
        let api = SuspendedTranslationAPI { XCTFail("No automatic request") }
        let model = makeModel(api: api, credentialService: service)
        let endpoint = try XCTUnwrap(model.configuration.endpointURL)
        model.sourceText = "Unsent draft"
        try TranslationKeychain.remove(service: service)
        XCTAssertFalse(model.needsProviderSetup)
        model.translateNow()
        XCTAssertTrue(model.needsProviderSetup)
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        model.updateScenePhase(.background)
        try TranslationKeychain.saveProviderKey("fixture", for: endpoint, service: service)
        model.updateScenePhase(.active)
        XCTAssertTrue(model.hasProviderKey)
        XCTAssertFalse(model.isTranslating)
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertEqual(model.sourceText, "Unsent draft")
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        XCTAssertTrue(api.requestedTexts.isEmpty)
        XCTAssertTrue(model.store.records.isEmpty)
    }

    func testMissingPreviewKeyKeepsRecordingAndAllowsExplicitFinalRetryAfterSetup() async throws {
        let service = "com.mural.tests.\(UUID().uuidString)"
        let capture = ScriptedSpeechCapture()
        let sent = expectation(description: "Explicit retry sent")
        let api = SuspendedTranslationAPI { sent.fulfill() }
        let model = makeModel(api: api, recognizer: capture, previewInterval: .zero, credentialService: service)
        await startSpeech(model, capture: capture, previewEndpoint: model.configuration.endpointURL)
        try TranslationKeychain.remove(service: service)
        let unavailable = expectation(description: "Preview stopped")
        let observer = model.$previewInterruption.compactMap { $0 }.first().sink { _ in unavailable.fulfill() }
        capture.receive?(.partial("Good"))
        await fulfillment(of: [unavailable], timeout: 2)
        XCTAssertFalse(model.livePreviewsEnabled)
        XCTAssertEqual(model.speechPhase, .listening)
        model.toggleListening()
        XCTAssertEqual(capture.endedInputs, 1)
        capture.receive?(.final("Good morning"))
        XCTAssertEqual(model.sourceText, "Good morning")
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        XCTAssertTrue(model.turns.isEmpty)
        try model.saveTranslationKey("replacement")
        XCTAssertFalse(model.isTranslating)
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        XCTAssertTrue(api.requestedTexts.isEmpty)
        model.translateNow()
        await fulfillment(of: [sent], timeout: 2)
        XCTAssertEqual(api.requestedTexts, ["Good morning"])
        XCTAssertEqual(api.apiKey, "replacement")
        api.finish("早上好")
        withExtendedLifetime(observer) {}
    }

    func testStaleTextControlsCannotResendOrCancelAnotherProviderRequest() async {
        let first = expectation(description: "Only the displayed draft is sent")
        let api = SuspendedTranslationAPI { first.fulfill() }
        let model = makeModel(api: api)
        model.sourceText = "Wrong platform"
        let oldDraft = model.textTurnControl
        model.sourceText = "Platform two"
        model.performTextTurnControl(oldDraft)
        XCTAssertFalse(model.isTranslating)
        let submit = model.textTurnControl
        model.performTextTurnControl(submit)
        model.performTextTurnControl(submit)
        await fulfillment(of: [first], timeout: 2)
        let cancel = model.textTurnControl
        api.partial?("临时字幕")
        model.performTextTurnControl(cancel)
        model.performTextTurnControl(cancel)
        model.performTextTurnControl(submit)
        XCTAssertFalse(model.isTranslating)
        XCTAssertEqual(model.sourceText, "Platform two")
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        XCTAssertTrue(model.translatedText.isEmpty)
        XCTAssertTrue(model.store.records.isEmpty)

        let retry = expectation(description: "Only a fresh retry starts the next request")
        api.onRequest = { retry.fulfill() }
        let retryControl = model.textTurnControl
        model.performTextTurnControl(retryControl)
        await fulfillment(of: [retry], timeout: 2)
        model.performTextTurnControl(cancel)
        XCTAssertTrue(model.isTranslating)
        let finalCancel = model.textTurnControl
        let saved = expectation(description: "Only the retry is saved")
        let history = model.store.$records.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        defer { history.cancel() }
        api.finish("迟到的旧译文")
        api.finish("二号站台")
        await fulfillment(of: [saved], timeout: 2)
        model.performTextTurnControl(finalCancel)
        model.performTextTurnControl(retryControl)
        XCTAssertFalse(model.isTranslating)
        XCTAssertEqual(api.requestedTexts, ["Platform two", "Platform two"])
        XCTAssertEqual(model.turns.map(\.translatedText), ["二号站台"])
        XCTAssertEqual(model.store.records.map(\.id), model.turns.map(\.id))
    }

    func testStaleDeviceCancellationLeavesTheNextLocalTranslationAlone() throws {
        guard #available(iOS 18, *) else { throw XCTSkip("System translation needs iOS 18") }
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No external request") })
        model.updateConfiguration { $0.service = .system }
        model.sourceText = "Platform two"
        model.performTextTurnControl(model.textTurnControl)
        let first = try XCTUnwrap(model.deviceRequest)
        let cancel = model.textTurnControl
        model.performTextTurnControl(cancel)
        model.performTextTurnControl(model.textTurnControl)
        let second = try XCTUnwrap(model.deviceRequest)
        model.performTextTurnControl(cancel)
        model.finishDeviceRequest(first, result: .success(.init("迟到的旧译文")))
        XCTAssertEqual(model.deviceRequest?.id, second.id)
        XCTAssertTrue(model.turns.isEmpty)
        let finalCancel = model.textTurnControl
        model.finishDeviceRequest(second, result: .success(.init("二号站台")))
        model.performTextTurnControl(finalCancel)
        XCTAssertNil(model.deviceRequest)
        XCTAssertEqual(model.store.records.map(\.translatedText), ["二号站台"])
    }

    func testChoosingLanguageAfterFailedDetectionKeepsDraftUntilManualTranslation() throws {
        guard #available(iOS 18, *) else { throw XCTSkip("System translation needs iOS 18") }
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("Must not fall back to an external service") })
        model.updateConfiguration { $0.service = .system }
        model.sourceText = "OK"
        model.translateNow()
        let failed = try XCTUnwrap(model.deviceRequest)
        XCTAssertNil(failed.pair.source)
        model.finishDeviceRequest(failed, result: .failure(TranslationError.unableToIdentifyLanguage))
        XCTAssertEqual(model.turnRecovery, .chooseSourceLanguage)
        model.suspend()
        model.updateConfiguration { $0.selectSourceLanguage("自动识别") }
        XCTAssertEqual(model.turnRecovery, .chooseSourceLanguage)
        model.updateConfiguration { $0.selectSourceLanguage("英语") }
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        XCTAssertEqual(model.sourceText, "OK")
        XCTAssertNil(model.deviceRequest)
        XCTAssertFalse(model.isTranslating)
        XCTAssertTrue(model.store.records.isEmpty)
        model.performTextTurnControl(model.textTurnControl)
        let corrected = try XCTUnwrap(model.deviceRequest)
        XCTAssertEqual(corrected.pair.source, Locale.Language(identifier: "en"))
        model.finishDeviceRequest(failed, result: .failure(TranslationError.unsupportedLanguagePairing))
        model.finishDeviceRequest(corrected, result: .success(.init("好")))
        XCTAssertNil(model.turnRecovery)
        XCTAssertEqual(model.store.records.map(\.translatedText), ["好"])
    }

    func testDeviceRequestCannotFallBackOrCommitAfterEdit() throws {
        guard #available(iOS 18, *) else { throw XCTSkip("System translation needs iOS 18") }
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("Unexpected external request") })
        model.updateConfiguration { $0.service = .system }
        model.sourceText = "Hello"
        model.translateNow()
        let first = try XCTUnwrap(model.deviceRequest)
        XCTAssertNil(first.pair.source)
        model.sourceText = "Good morning"
        model.translateNow()
        let second = try XCTUnwrap(model.deviceRequest)
        XCTAssertNotEqual(first.id, second.id)
        model.finishDeviceRequest(first, result: .success(.init("迟到", sourceLanguage: .init(identifier: "es-MX"))))
        XCTAssertTrue(model.store.records.isEmpty)
        XCTAssertTrue(model.isTranslating)
        model.finishDeviceRequest(second, result: .failure(CocoaError(.userCancelled)))
        XCTAssertFalse(model.isTranslating)
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        XCTAssertEqual(model.sourceText, "Good morning")
        XCTAssertNil(model.errorMessage)
        XCTAssertNotNil(model.noticeMessage)
        XCTAssertTrue(model.store.records.isEmpty)
        model.translateNow()
        let retried = try XCTUnwrap(model.deviceRequest)
        model.translateNow()
        XCTAssertEqual(model.deviceRequest?.id, retried.id)
        model.finishDeviceRequest(retried, result: .success(.init("早上好", sourceLanguage: .init(identifier: "en-GB"))))
        model.finishDeviceRequest(retried, result: .success(.init("重复", sourceLanguage: .init(identifier: "de-DE"))))
        XCTAssertEqual(model.store.records.map(\.translatedText), ["早上好"])
        XCTAssertEqual(model.turns.map(\.effectiveSourceLanguage), ["英语"])
        XCTAssertEqual(model.store.records.map(\.sourceLanguage), ["自动识别"])
        XCTAssertEqual(model.configuration.sourceLanguage, "自动识别")
        XCTAssertNil(model.turnRecovery)
    }

    @available(iOS 18, *)
    func testConversationLanesStartWithFirstKnownFinalAndResetWithoutUsingHistory() throws {
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No cloud language lookup") })
        model.updateConfiguration { $0.service = .system }
        func finish(_ source: String, result: TurnTranslation) throws {
            model.sourceText = source
            model.translateNow()
            let request = try XCTUnwrap(model.deviceRequest)
            model.finishDeviceRequest(request, result: .success(result))
        }
        try finish("Hello", result: .init("你好"))
        XCTAssertNil(model.firstTurnPair)
        try finish("Bonjour", result: .init("早上好", sourceLanguage: .init(identifier: "fr-FR")))
        let first = try XCTUnwrap(TurnLanguagePair(source: "法语", target: "中文"))
        XCTAssertEqual(model.firstTurnPair, first)
        model.updateConfiguration { $0.sourceLanguage = "中文"; $0.targetLanguage = "法语" }
        try finish("谢谢", result: .init("Merci"))
        XCTAssertEqual(model.firstTurnPair, first)
        model.clearConversation()
        XCTAssertNil(model.firstTurnPair)
        XCTAssertFalse(model.store.records.isEmpty)
        try finish("再见", result: .init("Au revoir"))
        XCTAssertEqual(model.firstTurnPair, TurnLanguagePair(source: "中文", target: "法语"))
    }

    @available(iOS 18, *)
    func testInvisibleDeviceResultKeepsSourceWithoutSavingOrSpeakingUntilManualRetry() throws {
        let output = RecordingSpeechOutput()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No external fallback") }, speechOutput: output)
        model.updateConfiguration { $0.service = .system }
        model.updateSpeechPreferences { $0.autoSpeak = true }
        model.sourceText = "Two tickets"
        model.translateNow()
        let request = try XCTUnwrap(model.deviceRequest)
        model.finishDeviceRequest(request, result: .success(.init("\u{2067}\u{200d}\u{2069}")))
        XCTAssertNil(model.deviceRequest)
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        XCTAssertEqual(model.sourceText, "Two tickets")
        XCTAssertTrue(model.translatedText.isEmpty && model.turns.isEmpty && model.store.records.isEmpty && output.spoken.isEmpty)
        model.translateNow()
        let retry = try XCTUnwrap(model.deviceRequest)
        XCTAssertNotEqual(retry.id, request.id)
        model.finishDeviceRequest(retry, result: .success(.init("两张票")))
        XCTAssertEqual(model.store.records.map(\.translatedText), ["两张票"])
    }

    @available(iOS 18, *)
    func testDeviceTranslationWaitsForForegroundThenSavesFirstResultOnceWithoutSpeaking() throws {
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("Unexpected external request") })
        model.updateConfiguration { $0.service = .system }
        model.updateSpeechPreferences { $0.autoSpeak = true }
        model.sourceText = "Two tickets"
        model.translateNow()
        let request = try XCTUnwrap(model.deviceRequest)

        model.updateScenePhase(.inactive)
        model.finishDeviceRequest(request, result: .success(.init("两张票", sourceLanguage: .init(identifier: "en-US"))))
        model.finishDeviceRequest(request, result: .success(.init("重复", sourceLanguage: .init(identifier: "ja-JP"))))
        XCTAssertEqual(model.deviceRequest?.id, request.id)
        XCTAssertTrue(model.isTranslating)
        XCTAssertTrue(model.turns.isEmpty)
        XCTAssertTrue(model.store.records.isEmpty)
        XCTAssertNil(model.speakingTurnID)

        model.updateScenePhase(.active)
        model.updateScenePhase(.active)
        model.finishDeviceRequest(request, result: .success(.init("迟到")))
        XCTAssertEqual(model.turns.map(\.translatedText), ["两张票"])
        XCTAssertEqual(model.store.records.map(\.effectiveSourceLanguage), ["英语"])
        XCTAssertEqual(model.store.records.map(\.id), model.turns.map(\.id))
        XCTAssertFalse(model.isTranslating)
        XCTAssertNil(model.speakingTurnID)
    }

    @available(iOS 18, *)
    func testBackgroundDropsDeferredDeviceResultAndRetryUsesANewRequest() throws {
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No cloud fallback") })
        model.updateConfiguration { $0.service = .system }
        model.sourceText = "Meet at five"
        model.translateNow()
        let old = try XCTUnwrap(model.deviceRequest)
        model.updateScenePhase(.inactive)
        model.finishDeviceRequest(old, result: .success(.init("旧结果")))
        model.updateScenePhase(.background)
        model.translateNow()
        XCTAssertNil(model.deviceRequest)
        model.updateScenePhase(.active)
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        XCTAssertNil(model.deviceRequest)
        XCTAssertEqual(model.sourceText, "Meet at five")
        XCTAssertTrue(model.store.records.isEmpty)

        model.translateNow()
        let retry = try XCTUnwrap(model.deviceRequest)
        XCTAssertNotEqual(retry.id, old.id)
        model.finishDeviceRequest(old, result: .success(.init("迟到")))
        XCTAssertTrue(model.turns.isEmpty)
        model.finishDeviceRequest(retry, result: .success(.init("五点见")))
        XCTAssertEqual(model.store.records.map(\.translatedText), ["五点见"])
    }

    @available(iOS 18, *)
    func testDismissedDevicePromptKeepsOriginalForRetryAndDoesNotSave() throws {
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No cloud fallback") })
        model.updateConfiguration { $0.service = .system }
        model.sourceText = "Good morning"
        model.translateNow()
        let request = try XCTUnwrap(model.deviceRequest)
        model.updateScenePhase(.inactive)
        model.finishDeviceRequest(request, result: .failure(CocoaError(.userCancelled)))
        model.updateScenePhase(.active)
        XCTAssertEqual(model.sourceText, "Good morning")
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        XCTAssertNil(model.errorMessage)
        XCTAssertNotNil(model.noticeMessage)
        XCTAssertTrue(model.store.records.isEmpty)
    }

    @available(iOS 18, *)
    func testSwitchingToSystemTranslationRevokesProviderConsent() throws {
        let api = SuspendedTranslationAPI { XCTFail("Provider consent must be renewed") }
        let model = makeModel(api: api)
        XCTAssertTrue(model.configuration.hasApprovedEndpoint)
        XCTAssertTrue(model.hasProviderKey)
        model.updateConfiguration { $0.targetLanguage = "英语" }
        XCTAssertTrue(model.configuration.hasApprovedEndpoint)

        model.updateConfiguration { $0.service = .system }

        XCTAssertFalse(model.configuration.hasApprovedEndpoint)
        XCTAssertFalse(model.needsProviderSetup)
        model.updateConfiguration { $0.service = .custom }
        XCTAssertTrue(model.needsProviderSetup)
        model.sourceText = "Private draft"
        model.translateNow()

        XCTAssertTrue(api.requestedTexts.isEmpty)
        XCTAssertEqual(model.errorMessage, "请先在设置中保存翻译接口并同意发送原文。")
        XCTAssertThrowsError(try model.configureProvider(
            baseURL: model.configuration.baseURL,
            model: model.configuration.model,
            key: nil
        ))
        XCTAssertTrue(api.requestedTexts.isEmpty)
    }

    @available(iOS 18, *)
    func testSavedProviderKeyCanBeDeletedWhileUsingSystemTranslation() throws {
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("Unexpected request") })
        model.updateConfiguration { $0.service = .system }
        XCTAssertTrue(model.hasTranslationKey)

        try model.removeTranslationKey()

        XCTAssertFalse(model.hasTranslationKey)
        XCTAssertTrue(model.usesSystemTranslation)
        XCTAssertFalse(model.needsProviderSetup)
    }

    func testCatalogConfirmationBindsAddressAndDoesNotAuthorizeTranslation() async throws {
        let api = SuspendedTranslationAPI { XCTFail("Catalog must not translate") }
        let model = makeModel(api: api)
        let previous = model.configuration
        let draft = TranslationConfiguration(baseURL: "https://other.invalid/v1")
        let url = try XCTUnwrap(draft.modelsURL)
        model.fetchModels(baseURL: draft.baseURL, draftKey: "fresh-fixture", confirmedURL: try XCTUnwrap(previous.modelsURL))
        XCTAssertEqual(model.modelCatalog, .idle)
        model.fetchModels(baseURL: draft.baseURL, draftKey: "", confirmedURL: url)
        XCTAssertEqual(model.modelCatalog, .failed("请为此接口输入 API Key。"))
        XCTAssertTrue(api.catalogKeys.isEmpty)

        let loaded = expectation(description: "Draft catalog loaded")
        let observer = model.$modelCatalog.first(where: { $0 == .loaded(["fixture"]) }).sink { _ in loaded.fulfill() }
        model.fetchModels(baseURL: draft.baseURL, draftKey: "fresh-fixture", confirmedURL: url)
        await fulfillment(of: [loaded], timeout: 2)
        XCTAssertEqual(api.catalogKeys, ["fresh-fixture"])
        XCTAssertEqual(model.configuration, previous)
        XCTAssertTrue(model.store.records.isEmpty)
        withExtendedLifetime(observer) {}
    }

    func testCatalogRefreshReusesKeyOnlyForCurrentApprovedEndpoint() async throws {
        let api = SuspendedTranslationAPI { XCTFail("Catalog must not translate") }
        let model = makeModel(api: api)
        let config = model.configuration
        let loaded = expectation(description: "Saved provider catalog loaded")
        let observer = model.$modelCatalog.first(where: { $0 == .loaded(["fixture"]) }).sink { _ in loaded.fulfill() }
        model.fetchModels(baseURL: config.baseURL, draftKey: "", confirmedURL: try XCTUnwrap(config.modelsURL))
        await fulfillment(of: [loaded], timeout: 2)
        XCTAssertEqual(api.catalogKeys, ["test-fixture"])
        model.suspend()
        XCTAssertEqual(model.modelCatalog, .idle)
        withExtendedLifetime(observer) {}
    }

    func testLateCatalogCannotRestoreModelsAfterAddressEdit() async throws {
        let api = SuspendedTranslationAPI { XCTFail("Unexpected translation") }
        let model = makeModel(api: api)
        let config = model.configuration
        let started = expectation(description: "Catalog started")
        var pending: CheckedContinuation<[String], Never>?
        api.catalogResponse = { await withCheckedContinuation { pending = $0; started.fulfill() } }
        model.fetchModels(baseURL: config.baseURL, draftKey: "", confirmedURL: try XCTUnwrap(config.modelsURL))
        await fulfillment(of: [started], timeout: 2)
        model.resetModelCatalog()
        let stale = expectation(description: "Old catalog must not be shown")
        stale.isInverted = true
        let observer = model.$modelCatalog.dropFirst().sink { _ in stale.fulfill() }
        pending?.resume(returning: ["old-model"])
        await fulfillment(of: [stale], timeout: 0.2)
        XCTAssertEqual(model.modelCatalog, .idle)
        withExtendedLifetime(observer) {}
    }

    func testSameEndpointReauthorizationRechecksKeyAndNeverSendsDraftUntilSubmit() async throws {
        let api = SuspendedTranslationAPI { XCTFail("No implicit requests") }
        let service = "com.mural.tests.\(UUID().uuidString)"
        let model = makeModel(api: api, credentialService: service)
        let original = model.configuration
        let endpoint = try XCTUnwrap(original.endpointURL)
        let other = endpoint.appendingPathComponent("other")
        model.sourceText = "Draft still on this phone"
        model.updateConfiguration { $0.service = .system }
        model.updateConfiguration { $0.service = .custom }
        XCTAssertTrue(model.needsProviderSetup)
        func authorize(_ confirmed: URL) throws {
            try model.configureProvider(baseURL: original.baseURL, model: original.model, key: nil, confirmedSavedEndpoint: confirmed)
        }
        XCTAssertThrowsError(try model.configureProvider(baseURL: original.baseURL, model: original.model, key: nil))
        XCTAssertThrowsError(try authorize(other))
        model.fetchModels(baseURL: original.baseURL, draftKey: "", confirmedURL: try XCTUnwrap(original.modelsURL))
        model.testConnection()
        XCTAssertNil(model.configuration.approvedEndpoint)
        XCTAssertTrue(model.hasProviderKey)
        try TranslationKeychain.saveProviderKey("different-fixture", for: other, service: service)
        XCTAssertThrowsError(try authorize(endpoint))
        XCTAssertNil(model.configuration.approvedEndpoint)
        try TranslationKeychain.saveProviderKey("replacement-fixture", for: endpoint, service: service)
        try authorize(endpoint)
        XCTAssertFalse(model.needsProviderSetup)
        XCTAssertNil(model.providerSpeechMode)
        XCTAssertEqual(model.sourceText, "Draft still on this phone")
        XCTAssertFalse(model.isTranslating)
        XCTAssertTrue(model.store.records.isEmpty && api.catalogKeys.isEmpty && api.requestedTexts.isEmpty)
        let sent = expectation(description: "Only explicit submit sends")
        api.onRequest = { sent.fulfill() }
        model.translateNow()
        await fulfillment(of: [sent], timeout: 2)
        XCTAssertEqual(api.requestedTexts, ["Draft still on this phone"])
        XCTAssertEqual(api.apiKey, "replacement-fixture")
        api.finish()
    }

    func testChangedProviderCannotUsePreviouslySavedKey() {
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("Unapproved destination") })
        model.updateConfiguration { $0.baseURL = "https://other.invalid/v1" }
        XCTAssertEqual(model.deliveryDescription, "尚未授权外部接口 · 输入内容不会发送")
        model.sourceText = "Hello"
        model.translateNow()
        XCTAssertTrue(model.needsProviderSetup)
        XCTAssertFalse(model.isTranslating)
        XCTAssertNil(model.deviceRequest)
        model.testConnection()
        XCTAssertEqual(model.connectionTest, .failed("请先确认接收原文的接口。"))
        XCTAssertNotNil(model.errorMessage)
    }

    func testDeliveryDescriptionNamesOnlyTheAuthorizedProvider() throws {
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("Unexpected request") })
        model.updateConfiguration { $0.baseURL = "https://new-provider.invalid/v1" }
        XCTAssertEqual(model.deliveryDescription, "尚未授权外部接口 · 输入内容不会发送")

        try model.configureProvider(baseURL: "https://new-provider.invalid/v1", model: "fixture", key: "new-key-fixture")

        XCTAssertEqual(model.deliveryDescription, "原文发送至 new-provider.invalid · 语音识别音频可能由 Apple 处理")
    }

    func testConnectionDiagnosticsCannotReplaceOrResendAFailedTurn() async throws {
        let started = expectation(description: "Original turn sent")
        let api = SuspendedTranslationAPI { started.fulfill() }
        let output = RecordingSpeechOutput()
        let model = makeModel(api: api, speechOutput: output)
        model.updateSpeechPreferences { $0.autoSpeak = true }
        let source = "Two return tickets, please."
        let certificateError = URLError(.serverCertificateUntrusted)
        let reason = TranslationAPIError.feedback(for: certificateError)
        model.sourceText = source
        model.translateNow()
        await fulfillment(of: [started], timeout: 2)
        let turnFailed = expectation(description: "Turn needs a provider check")
        var observers = Set<AnyCancellable>()
        model.$turnRecovery.first(where: { $0 == .checkProvider }).sink { _ in turnFailed.fulfill() }.store(in: &observers)
        api.fail(certificateError)
        await fulfillment(of: [turnFailed], timeout: 2)

        model.suspend()
        for succeeds in [false, true] {
            let probe = expectation(description: "Only the synthetic probe is sent")
            api.onRequest = { probe.fulfill() }
            model.testConnection()
            model.testConnection()
            await fulfillment(of: [probe], timeout: 2)
            let result = expectation(description: "Settings owns the diagnostic result")
            let target: ConnectionTestState = succeeds ? .succeeded : .failed(TranslationAPIError.feedback(for: URLError(.timedOut)))
            model.$connectionTest.first(where: { $0 == target }).sink { _ in result.fulfill() }.store(in: &observers)
            if succeeds { api.finish("OK") } else { api.fail(URLError(.timedOut)) }
            await fulfillment(of: [result], timeout: 2)
            XCTAssertEqual(model.errorMessage, reason)
            XCTAssertNil(model.noticeMessage)
            XCTAssertEqual(model.turnRecovery, .checkProvider)
        }
        model.suspend()
        XCTAssertEqual(model.connectionTest, .idle)
        XCTAssertEqual(model.sourceText, source)
        XCTAssertTrue(model.configuration.hasApprovedEndpoint)
        XCTAssertFalse(model.needsProviderSetup)
        XCTAssertEqual(api.requestedTexts, [source, "请仅回复 OK。", "请仅回复 OK。"])
        XCTAssertTrue(model.turns.isEmpty && model.store.records.isEmpty && output.spoken.isEmpty)
    }

    func testCancelledProbeCannotPublishOverNewProbeOrIntoConversation() async {
        let old = expectation(description: "Old probe started")
        let api = SuspendedTranslationAPI { old.fulfill() }
        let model = makeModel(api: api)
        model.sourceText = "Unsent draft"
        model.testConnection()
        await fulfillment(of: [old], timeout: 2)
        model.resetConnectionTest(userCancelled: true)
        XCTAssertEqual(model.connectionTest, .cancelled)
        let next = expectation(description: "Next probe started")
        api.onRequest = { next.fulfill() }
        model.testConnection()
        await fulfillment(of: [next], timeout: 2)
        let stale = expectation(description: "Cancelled probe must never publish success")
        stale.isInverted = true
        let success = model.$connectionTest.first(where: { $0 == .succeeded }).sink { _ in stale.fulfill() }
        let failed = expectation(description: "New diagnostic completes")
        let failure = model.$connectionTest.first(where: { if case .failed = $0 { return true }; return false }).sink { _ in failed.fulfill() }
        api.finish("stale")
        api.fail(URLError(.notConnectedToInternet))
        await fulfillment(of: [failed], timeout: 2)
        await fulfillment(of: [stale], timeout: 0.15)
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.noticeMessage)
        XCTAssertEqual(model.sourceText, "Unsent draft")
        XCTAssertEqual(api.requestedTexts, ["请仅回复 OK。", "请仅回复 OK。"])
        withExtendedLifetime((success, failure)) {}
    }

    func testStoppingTheCatalogLeavesAnIndependentProbeAndDraftUntouched() async throws {
        let probe = expectation(description: "Synthetic probe started")
        let catalog = expectation(description: "Catalog started")
        let api = SuspendedTranslationAPI { probe.fulfill() }
        var pending: CheckedContinuation<[String], Never>?
        api.catalogResponse = { await withCheckedContinuation { pending = $0; catalog.fulfill() } }
        let model = makeModel(api: api)
        let config = model.configuration
        model.sourceText = "Not sent to diagnostics"
        model.fetchModels(baseURL: config.baseURL, draftKey: "", confirmedURL: try XCTUnwrap(config.modelsURL))
        model.testConnection()
        await fulfillment(of: [catalog, probe], timeout: 2)
        model.resetModelCatalog(userCancelled: true)
        XCTAssertEqual(model.modelCatalog, .cancelled)
        XCTAssertEqual(model.connectionTest, .testing)
        let stale = expectation(description: "A stopped catalog must not publish its late response")
        stale.isInverted = true
        let result = expectation(description: "Probe still delivers its result")
        let models = model.$modelCatalog.dropFirst().sink { _ in stale.fulfill() }
        let connection = model.$connectionTest.first(where: { $0 == .succeeded }).sink { _ in result.fulfill() }
        defer { models.cancel(); connection.cancel() }
        pending?.resume(returning: ["late model"])
        api.finish("OK")
        await fulfillment(of: [result], timeout: 2)
        await fulfillment(of: [stale], timeout: 0.15)
        XCTAssertEqual(api.catalogKeys.count, 1)
        XCTAssertEqual(api.requestedTexts, ["请仅回复 OK。"])
        XCTAssertEqual(model.configuration, config)
        XCTAssertEqual(model.sourceText, "Not sent to diagnostics")
        XCTAssertTrue(model.turns.isEmpty && model.store.records.isEmpty)
    }

    func testModelCanChangeWithoutReenteringKeyForTheSameAuthorizedEndpoint() throws {
        let service = "com.mural.tests.\(UUID().uuidString)"
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("Unexpected request") }, credentialService: service)
        let endpoint = model.configuration.endpointURL
        let key = TranslationKeychain.providerAccess(for: endpoint, service: service).key

        try model.configureProvider(baseURL: model.configuration.baseURL, model: "updated-model", key: nil)

        XCTAssertEqual(model.configuration.model, "updated-model")
        XCTAssertEqual(model.configuration.endpointURL, endpoint)
        XCTAssertTrue(model.configuration.hasApprovedEndpoint)
        XCTAssertEqual(TranslationKeychain.providerAccess(for: endpoint, service: service).key, key)
    }

    func testModelDefaultTemperatureSavesWithoutReauthorizingAndOnlyAppliesToAManualRetry() async throws {
        let started = expectation(description: "First request sent")
        let service = "com.mural.tests.\(UUID().uuidString)"
        let api = SuspendedTranslationAPI { started.fulfill() }
        let model = makeModel(api: api, credentialService: service)
        let endpoint = model.configuration.endpointURL
        let key = TranslationKeychain.providerAccess(for: endpoint, service: service).key
        model.sourceText = "Two tickets, please."
        model.translateNow()
        await fulfillment(of: [started], timeout: 2)
        XCTAssertNotNil(api.configuration?.requestTemperature)
        let rejected = expectation(description: "Provider rejected the request")
        let observer = model.$turnRecovery.first(where: { $0 == .checkProvider }).sink { _ in rejected.fulfill() }
        api.onRequest = { XCTFail("Saving settings must not resend the draft") }
        api.fail(TranslationAPIError(message: "接口未接受这次请求（HTTP 400）", recovery: .checkProvider))
        await fulfillment(of: [rejected], timeout: 2)

        try model.configureProvider(baseURL: model.configuration.baseURL, model: model.configuration.model, key: nil, usesModelDefaultTemperature: true)

        XCTAssertEqual(model.configuration.usesModelDefaultTemperature, true)
        XCTAssertEqual(model.store.configuration, model.configuration)
        XCTAssertNil(model.configuration.requestTemperature)
        XCTAssertEqual(model.configuration.endpointURL, endpoint)
        XCTAssertTrue(model.configuration.hasApprovedEndpoint)
        XCTAssertEqual(TranslationKeychain.providerAccess(for: endpoint, service: service).key, key)
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        XCTAssertEqual(model.sourceText, "Two tickets, please.")
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(api.requestedTexts, ["Two tickets, please."])
        XCTAssertTrue(model.turns.isEmpty && model.store.records.isEmpty)

        try model.saveTranslationKey("replacement-fixture")
        XCTAssertEqual(model.configuration.usesModelDefaultTemperature, true)
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        XCTAssertEqual(api.requestedTexts, ["Two tickets, please."])

        let retried = expectation(description: "Manual retry sent")
        api.onRequest = { retried.fulfill() }
        model.translateNow()
        await fulfillment(of: [retried], timeout: 2)
        XCTAssertNil(api.configuration?.requestTemperature)
        XCTAssertEqual(api.requestedTexts, ["Two tickets, please.", "Two tickets, please."])
        let saved = expectation(description: "Only the manual retry is saved")
        let records = model.store.$records.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        api.finish("两张票，谢谢。")
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(model.store.records.map(\.translatedText), ["两张票，谢谢。"])

        try model.configureProvider(baseURL: model.configuration.baseURL, model: model.configuration.model, key: nil, usesModelDefaultTemperature: false)
        XCTAssertNil(model.configuration.usesModelDefaultTemperature)
        XCTAssertEqual(model.configuration.requestTemperature, 0.2)
        XCTAssertEqual(model.store.records.count, 1)
        withExtendedLifetime((observer, records)) {}
    }

    func testChangingEndpointWithoutKeyCannotReusePreviousAuthorization() {
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("Unexpected request") })
        let previous = model.configuration

        XCTAssertThrowsError(try model.configureProvider(baseURL: "https://different-provider.invalid/v1", model: "updated-model", key: nil))

        XCTAssertEqual(model.configuration, previous)
        XCTAssertTrue(model.configuration.hasApprovedEndpoint)
    }

    func testChangingProviderReplacesKeyAndNeverExposesItToPreviousEndpoint() throws {
        let service = "com.mural.tests.\(UUID().uuidString)"
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("Unexpected request") }, credentialService: service)
        let previousEndpoint = try XCTUnwrap(model.configuration.endpointURL)

        try model.configureProvider(baseURL: "https://new-provider.invalid/v1", model: "fixture", key: "new-key-fixture")

        let newEndpoint = try XCTUnwrap(model.configuration.endpointURL)
        XCTAssertNotEqual(previousEndpoint, newEndpoint)
        XCTAssertNil(TranslationKeychain.providerAccess(for: previousEndpoint, service: service).key)
        XCTAssertEqual(TranslationKeychain.providerAccess(for: newEndpoint, service: service).key, "new-key-fixture")
    }

    func testPaddedDraftSurvivesFailureAndOnlyExplicitRetrySendsItsContentAgain() async throws {
        let started = expectation(description: "Trimmed text submitted once")
        let api = SuspendedTranslationAPI { started.fulfill() }
        let model = makeModel(api: api)
        let padding = String(repeating: "\u{3000}", count: TranslationConfiguration.maximumInputCharacters)
        let content = "Gate B\nPlatform 2"
        let original = padding + content + padding
        model.sourceText = original
        XCTAssertTrue(model.input.canSubmit)
        XCTAssertEqual(model.input.characterCount, content.count)
        XCTAssertNil(model.suggestedSplitPoint)
        model.translateNow()
        await fulfillment(of: [started], timeout: 2)
        let failed = expectation(description: "Failed request offers manual retry")
        let failure = model.$turnRecovery.first(where: { $0 == .retryTranslation }).sink { _ in failed.fulfill() }
        api.fail(URLError(.networkConnectionLost))
        await fulfillment(of: [failed], timeout: 2)
        XCTAssertEqual(model.sourceText, original)
        XCTAssertTrue(model.store.records.isEmpty)
        XCTAssertFalse(model.splitCurrentDraft())
        XCTAssertEqual(api.requestedTexts, [content])

        let retried = expectation(description: "User requested another translation")
        api.onRequest = { retried.fulfill() }
        model.translateNow()
        model.translateNow()
        await fulfillment(of: [retried], timeout: 2)
        let saved = expectation(description: "Only the success becomes history")
        let history = model.store.$records.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        api.finish("B 门，2 号站台")
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(model.store.records.map(\.sourceText), [content])
        XCTAssertEqual(api.requestedTexts, [content, content])
        withExtendedLifetime((failure, history)) {}
    }

    func testOversizedInputIsPreservedAndNeverSentToProvider() throws {
        let api = SuspendedTranslationAPI { XCTFail("Oversized text must not be sent") }
        let model = makeModel(api: api)
        let oversized = String(repeating: "a", count: TranslationConfiguration.maximumInputCharacters + 1)
        model.sourceText = oversized

        model.translateNow()

        XCTAssertEqual(model.sourceText, oversized)
        XCTAssertEqual(model.turnRecovery, .shortenSource)
        XCTAssertEqual(model.errorMessage, "原文超过 5,000 字，请拆分后翻译。")
        XCTAssertFalse(model.isTranslating)
        XCTAssertTrue(model.splitCurrentDraft())
        let remainder = try XCTUnwrap(model.parkedDrafts.first)
        XCTAssertEqual(model.sourceText + remainder.text, oversized)
        XCTAssertLessThanOrEqual(model.sourceText.count, TranslationConfiguration.maximumInputCharacters)
        XCTAssertNil(model.turnRecovery)
        XCTAssertFalse(model.splitCurrentDraft())
        XCTAssertTrue(model.store.records.isEmpty)
        XCTAssertTrue(api.requestedTexts.isEmpty)
    }

    func testSplittingQuotedArabicReplyRetainsItsDirectionAndBothUnsentPieces() throws {
        let api = SuspendedTranslationAPI { XCTFail("Splitting a reply must not send text") }
        let model = makeModel(api: api)
        let original = TranslationRecord(sourceLanguage: "中文", targetLanguage: "阿拉伯语", sourceText: "在哪里？", translatedText: "أين؟")
        XCTAssertTrue(model.prepareTypedReply(try XCTUnwrap(ReplyDirection(to: original))))
        let first = "«" + String(repeating: "ا", count: 2_495) + "؟»"
        let second = " " + String(repeating: "ب", count: 2_600)
        model.sourceText = first + second
        XCTAssertTrue(model.input.exceedsLimit)
        XCTAssertTrue(model.splitCurrentDraft())
        XCTAssertEqual(model.sourceText, first)
        XCTAssertTrue(model.input.canSubmit)
        let remainder = try XCTUnwrap(model.parkedDrafts.first)
        XCTAssertEqual(remainder.text, second)
        XCTAssertTrue(model.restoreDraft(id: remainder.id))
        XCTAssertEqual(model.sourceText, second)
        XCTAssertTrue(model.input.canSubmit)
        XCTAssertEqual(model.typedReplyLanguage, .ar)
        XCTAssertEqual(model.configuration.targetLanguage, "中文")
        XCTAssertEqual(model.parkedDrafts.map(\.text), [first])
        XCTAssertTrue(api.requestedTexts.isEmpty && model.store.records.isEmpty)
    }

    func testSplittingAtTwiceTheLimitLeavesBothDraftsReadyWithoutSendingEither() throws {
        let api = SuspendedTranslationAPI { XCTFail("Splitting or restoring must not send") }
        let model = makeModel(api: api)
        let limit = TranslationConfiguration.maximumInputCharacters
        let source = String(repeating: "前", count: limit - 21) + "。" + String(repeating: "后", count: limit + 20)
        model.sourceText = source
        XCTAssertTrue(model.splitCurrentDraft())
        let front = model.sourceText
        let back = try XCTUnwrap(model.parkedDrafts.first)
        XCTAssertTrue(model.input.canSubmit)
        XCTAssertEqual(front + back.text, source)
        XCTAssertTrue(model.restoreDraft(id: back.id))
        XCTAssertEqual(model.sourceText, back.text)
        XCTAssertTrue(model.input.canSubmit)
        XCTAssertNil(model.suggestedSplitPoint)
        XCTAssertEqual(model.parkedDrafts.map(\.text), [front])
        XCTAssertTrue(api.requestedTexts.isEmpty)
        XCTAssertTrue(model.store.records.isEmpty)
    }

    func testLiveOutputLimitPreservesFinalSourceAndOnlyTranslatesEachPieceOnRequest() async throws {
        let first = expectation(description: "Original speech preview requested")
        let api = SuspendedTranslationAPI { first.fulfill() }
        let capture = ScriptedSpeechCapture()
        let output = RecordingSpeechOutput()
        let model = makeModel(api: api, recognizer: capture, previewInterval: .zero, speechOutput: output)
        model.sourceText = "Earlier draft"
        await startSpeech(model, capture: capture, previewEndpoint: model.configuration.endpointURL)
        capture.receive?(.partial("First sentence."))
        await fulfillment(of: [first], timeout: 2)
        api.partial?("半句")
        let paused = expectation(description: "Preview reached output limit")
        let issue = model.$previewInterruption.compactMap { $0 }.first().sink { _ in paused.fulfill() }
        defer { issue.cancel() }
        api.fail(TranslationAPIError(message: "译文达到输出上限", recovery: .shortenSource))
        await fulfillment(of: [paused], timeout: 2)
        XCTAssertFalse(model.splitCurrentDraft())
        let confirmed = "First sentence. Next sentence."
        capture.receive?(.final(confirmed))
        XCTAssertEqual(model.turnRecovery, .shortenSource)
        XCTAssertTrue(model.translatedText.isEmpty && model.turns.isEmpty && output.spoken.isEmpty)
        let originalDirection = model.configuration
        XCTAssertTrue(model.splitCurrentDraft())
        let remainder = try XCTUnwrap(model.parkedDrafts.last)
        XCTAssertEqual(model.parkedDrafts.map(\.text), ["Earlier draft", " Next sentence."])
        XCTAssertEqual(model.sourceText + remainder.text, confirmed)
        XCTAssertEqual(remainder.sourceLanguage, originalDirection.sourceLanguage)
        XCTAssertEqual(remainder.targetLanguage, originalDirection.targetLanguage)
        XCTAssertEqual(api.requestedTexts, ["First sentence."])
        for (index, result) in ["第一句。", "第二句。"].enumerated() {
            if index == 1 { XCTAssertTrue(model.restoreDraft(id: remainder.id)) }
            let requested = expectation(description: "User submitted piece \(index)")
            api.onRequest = { requested.fulfill() }
            let saved = expectation(description: "Piece \(index) saved")
            let record = model.store.$records.first(where: { $0.count == index + 1 }).sink { _ in saved.fulfill() }
            model.translateNow()
            await fulfillment(of: [requested], timeout: 2)
            api.finish(result)
            await fulfillment(of: [saved], timeout: 2)
            record.cancel()
        }
        XCTAssertEqual(api.requestedTexts, ["First sentence.", "First sentence.", "Next sentence."])
        XCTAssertEqual(model.turns.map(\.translatedText), ["第一句。", "第二句。"])
        XCTAssertEqual(model.parkedDrafts.map(\.text), ["Earlier draft"])
        XCTAssertTrue(output.spoken.isEmpty)
    }

    func testEditingSourceClearsStaleTranslationAndFeedback() {
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("Unexpected request") })
        model.sourceText = "Hello"
        model.translatedText = "你好"
        model.errorMessage = "旧错误"
        model.noticeMessage = "旧提示"

        model.sourceText = "Hello there"

        XCTAssertEqual(model.translatedText, "")
        XCTAssertNil(model.errorMessage)
        XCTAssertNil(model.noticeMessage)
    }

    func testChangingTranslationDirectionClearsStaleFeedback() {
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("Unexpected request") })
        model.noticeMessage = "已复制到剪贴板"

        model.updateConfiguration { $0.targetLanguage = "日语" }

        XCTAssertNil(model.noticeMessage)
    }

    func testStatusFeedbackReportsEachFailureCompletionAndNoticeOnceAndNeverForClearedMessages() async throws {
        let started = expectation(description: "Translation requested")
        let api = SuspendedTranslationAPI { started.fulfill() }
        let model = makeModel(api: api)
        var events: [ConversationStatusEvent] = []
        let feedback = model.statusEvents.sink { events.append($0) }
        model.sourceText = "Gate B"
        model.translateNow()
        await fulfillment(of: [started], timeout: 2)
        XCTAssertTrue(events.isEmpty)
        let failed = expectation(description: "Failure shown")
        let failure = model.$errorMessage.compactMap { $0 }.first().sink { _ in failed.fulfill() }
        api.fail(URLError(.networkConnectionLost))
        await fulfillment(of: [failed], timeout: 2)
        let message = try XCTUnwrap(model.errorMessage)
        XCTAssertEqual(events, [.failed(message)])
        XCTAssertEqual(events.last?.announcement, message)
        XCTAssertEqual(events.last?.haptic, .error)

        let retried = expectation(description: "Manual retry requested")
        api.onRequest = { retried.fulfill() }
        model.translateNow()
        await fulfillment(of: [retried], timeout: 2)
        XCTAssertNil(model.errorMessage)
        XCTAssertEqual(events, [.failed(message)])
        let completed = expectation(description: "Translation completed")
        let turn = model.$turns.first(where: { !$0.isEmpty }).sink { _ in completed.fulfill() }
        api.finish("B 门")
        await fulfillment(of: [completed], timeout: 2)
        XCTAssertEqual(events, [.failed(message), .completed(targetLanguage: "中文", readAloud: false)])
        XCTAssertEqual(events.last?.announcement, "已译成中文。")
        XCTAssertEqual(events.last?.haptic, .success)

        model.copy("B 门") { _, _ in }
        let notice = ConversationStatusEvent.notice("已复制到本机剪贴板，请在 10 分钟内粘贴。")
        XCTAssertEqual(events.last, notice)
        XCTAssertEqual(notice.announcement, "已复制到本机剪贴板，请在 10 分钟内粘贴。")
        XCTAssertNil(notice.haptic)
        model.sourceText = "Gate C"
        XCTAssertNil(model.noticeMessage)
        XCTAssertEqual(events.count, 3)
        XCTAssertEqual(api.requestedTexts, ["Gate B", "Gate B"])
        withExtendedLifetime((feedback, failure, turn)) {}
    }

    func testStatusFeedbackRaisedWhileListeningWaitsUntilTheMicrophoneCloses() async {
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("Feedback must not translate") }, recognizer: capture)
        var events: [ConversationStatusEvent] = []
        let feedback = model.statusEvents.sink { events.append($0) }
        await startSpeech(model, capture: capture)
        model.toggleSpeech(TranslationRecord(sourceLanguage: "英语", targetLanguage: "中文", sourceText: "Hello", translatedText: "你好"))
        XCTAssertEqual(model.noticeMessage, "请先停止聆听，再朗读译文。")
        XCTAssertTrue(events.isEmpty)

        model.toggleListening()
        XCTAssertEqual(model.speechPhase, .finishing)
        XCTAssertEqual(events, [.notice("请先停止聆听，再朗读译文。")])

        model.interruptAudio()
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(events.last, model.noticeMessage.map(ConversationStatusEvent.notice))
        XCTAssertTrue(model.store.records.isEmpty)
        withExtendedLifetime(feedback) {}
    }

    func testClearRejectsPartialAndFinalFromCancelledTranslation() async {
        let started = expectation(description: "Translation requested")
        let api = SuspendedTranslationAPI { started.fulfill() }
        var model: TranslationViewModel? = makeModel(api: api)
        model?.sourceText = "Hello"
        model?.translateNow()
        await fulfillment(of: [started], timeout: 2)

        model?.clear()
        api.partial?("late translation")
        XCTAssertEqual(model?.translatedText, "")
        XCTAssertEqual(model?.isTranslating, false)
        await assertCancelledRequestCannotPublishFinalResult(api: api, model: &model)
    }

    func testChangingLanguageRejectsOldDirectionPartialAndFinal() async {
        let started = expectation(description: "Translation requested")
        let api = SuspendedTranslationAPI { started.fulfill() }
        var model: TranslationViewModel? = makeModel(api: api)
        model?.sourceText = "Hello"
        model?.translateNow()
        await fulfillment(of: [started], timeout: 2)

        model?.updateConfiguration { $0.targetLanguage = "日语" }
        api.partial?("old direction")
        XCTAssertEqual(model?.translatedText, "")
        XCTAssertEqual(model?.isTranslating, false)
        XCTAssertEqual(api.configuration?.targetLanguage, "中文")
        await assertCancelledRequestCannotPublishFinalResult(api: api, model: &model)
    }

    private func startSpeech(_ model: TranslationViewModel, capture: ScriptedSpeechCapture, previewEndpoint: URL? = nil, reply: ReplyDirection? = nil) async {
        let started = expectation(description: "Audio input started")
        capture.onStart = { started.fulfill() }
        if let previewEndpoint { _ = model.selectProviderSpeechMode(.live, for: previewEndpoint) }
        model.toggleListening(reply: reply)
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(model.speechPhase, .listening)
    }

    private func startDevicePreview(_ text: String, model: TranslationViewModel, capture: ScriptedSpeechCapture) async throws -> DeviceTranslationRequest {
        let requested = expectation(description: "Device preview requested")
        let observer = model.$activeDeviceRequest.compactMap { $0 }.first(where: { $0.text == text && $0.requiresInstalledPack }).sink { _ in requested.fulfill() }
        defer { observer.cancel() }
        capture.receive?(.partial(text))
        await fulfillment(of: [requested], timeout: 2)
        return try XCTUnwrap(model.devicePreviewRequest)
    }

    @available(iOS 18, *)
    func testFirstLocalPreviewBypassesThrottleEachTurnButRevisionsDoNot() async throws {
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("Local previews must not use the provider") }, recognizer: capture, previewInterval: .seconds(60))
        model.updateConfiguration { $0.service = .system; $0.sourceLanguage = "英语" }
        await startSpeech(model, capture: capture)
        let first = try await startDevicePreview("Two tickets", model: model, capture: capture)
        model.finishDeviceRequest(first, result: .success(.init("两张票")))
        XCTAssertEqual(model.previewText, "两张票")
        XCTAssertTrue(model.store.records.isEmpty)

        let unexpected = expectation(description: "Revisions still share the local request interval")
        unexpected.isInverted = true
        let changes = model.$activeDeviceRequest.compactMap { $0 }.filter(\.requiresInstalledPack).sink { _ in unexpected.fulfill() }
        capture.receive?(.partial("Three tickets"))
        capture.receive?(.partial("Three tickets, please"))
        XCTAssertTrue(model.previewText.isEmpty)
        await fulfillment(of: [unexpected], timeout: 0.1)
        changes.cancel()
        capture.receive?(.final("Three tickets, please."))
        let final = try XCTUnwrap(model.deviceRequest)
        XCTAssertEqual(final.text, "Three tickets, please.")
        model.finishDeviceRequest(final, result: .success(.init("请给我三张票。")))

        await startSpeech(model, capture: capture)
        let next = try await startDevicePreview("Thank you", model: model, capture: capture)
        model.finishDeviceRequest(next, result: .success(.init("谢谢")))
        capture.receive?(.final("Thank you"))
        XCTAssertEqual(model.turns.map(\.translatedText), ["请给我三张票。", "谢谢"])
        XCTAssertEqual(model.store.records.map(\.id), model.turns.reversed().map(\.id))
    }

    func testShortProviderTurnSendsOnlyFinalIfPreviewIntervalHasNotElapsed() async {
        let capture = ScriptedSpeechCapture()
        let unexpected = expectation(description: "A first partial must not bypass the provider interval")
        unexpected.isInverted = true
        let api = SuspendedTranslationAPI { unexpected.fulfill() }
        let model = makeModel(api: api, recognizer: capture, previewInterval: .seconds(60))
        await startSpeech(model, capture: capture, previewEndpoint: model.configuration.endpointURL)
        XCTAssertTrue(model.livePreviewsEnabled)
        capture.receive?(.partial("Two"))
        capture.receive?(.partial("Two tickets"))
        await fulfillment(of: [unexpected], timeout: 0.1)
        let sent = expectation(description: "Final text sent without waiting for preview")
        api.onRequest = { sent.fulfill() }
        capture.receive?(.final("Two tickets, please."))
        await fulfillment(of: [sent], timeout: 2)
        XCTAssertEqual(api.requestedTexts, ["Two tickets, please."])
        let saved = expectation(description: "Final turn committed")
        let observation = model.$turns.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        api.finish("请给我两张票。")
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(model.store.records.map(\.translatedText), ["请给我两张票。"])
        observation.cancel()
    }

    func testLivePreviewCoalescesAndOnlyCommitsConfirmedTurn() async {
        let requested = expectation(description: "Newest partial requested")
        let api = SuspendedTranslationAPI { requested.fulfill() }
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: api, recognizer: capture, previewInterval: .zero)
        await startSpeech(model, capture: capture, previewEndpoint: model.configuration.endpointURL)
        capture.receive?(.partial("Good"))
        capture.receive?(.partial("Good morning"))
        await fulfillment(of: [requested], timeout: 2)
        XCTAssertEqual(api.requestedTexts, ["Good morning"])
        api.partial?("早")
        XCTAssertEqual(model.previewText, "早")
        let preview = expectation(description: "Preview visible before stop")
        let observer = model.$previewText.first(where: { $0 == "早上好" }).sink { _ in preview.fulfill() }
        api.finish("早上好")
        await fulfillment(of: [preview], timeout: 2)
        XCTAssertTrue(model.turns.isEmpty)
        XCTAssertTrue(model.store.records.isEmpty)
        XCTAssertNil(model.speakingTurnID)
        capture.receive?(.final("Good morning"))
        capture.receive?(.final("Good morning"))
        XCTAssertEqual(api.requestedTexts, ["Good morning"])
        XCTAssertEqual(model.turns.map(\.translatedText), ["早上好"])
        XCTAssertEqual(model.turns.first?.effectiveSourceLanguage, "自动识别")
        XCTAssertEqual(model.store.records, model.turns)
        model.clearConversation()
        XCTAssertTrue(model.turns.isEmpty)
        XCTAssertEqual(model.store.records.count, 1)
        withExtendedLifetime(observer) {}
    }

    func testConfirmedSourceKeepsStreamingOnTheOriginalRequestAndCommitsOnce() async {
        let started = expectation(description: "External preview started")
        let capture = ScriptedSpeechCapture()
        let api = SuspendedTranslationAPI { started.fulfill() }
        let output = RecordingSpeechOutput()
        let model = makeModel(api: api, recognizer: capture, previewInterval: .zero, speechOutput: output)
        model.updateSpeechPreferences { $0.autoSpeak = true }
        await startSpeech(model, capture: capture, previewEndpoint: model.configuration.endpointURL)
        capture.receive?(.partial("  Two tickets\n"))
        await fulfillment(of: [started], timeout: 2)
        let stream = api.partial
        api.onRequest = { XCTFail("An exact in-flight request must not be sent twice") }
        stream?("两")
        model.toggleListening()
        stream?("两张")
        XCTAssertEqual(model.previewText, "两张")
        XCTAssertEqual(capture.endedInputs, 1)
        XCTAssertTrue(model.turns.isEmpty)

        capture.receive?(.final("Two tickets"))
        capture.receive?(.final("Duplicate callback"))
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertTrue(model.isTranslating)
        XCTAssertEqual(model.translatedText, "两张")
        model.interruptAudio()
        stream?("两张票")
        XCTAssertEqual(model.translatedText, "两张票")
        XCTAssertTrue(model.store.records.isEmpty)
        XCTAssertNil(model.speakingTurnID)
        let saved = expectation(description: "Completed provider response saved")
        let observer = model.store.$records.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        api.finish("两张票。")
        await fulfillment(of: [saved], timeout: 2)
        stream?("迟到的字幕")
        XCTAssertEqual(api.requestedTexts, ["Two tickets"])
        XCTAssertEqual(model.turns.map(\.sourceText), ["Two tickets"])
        XCTAssertEqual(model.turns.map(\.translatedText), ["两张票。"])
        XCTAssertEqual(model.store.records, model.turns)
        XCTAssertEqual(model.translatedText, "两张票。")
        XCTAssertTrue(output.spoken.isEmpty)
        XCTAssertTrue(model.speechPreferences.autoSpeak)
        withExtendedLifetime(observer) {}
    }

    func testExtendedStreamDoesNotEraseReadableWordsAndStillAcceptsAShorterCompletion() async {
        let started = expectation(description: "Short source sent")
        let api = SuspendedTranslationAPI { started.fulfill() }
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: api, recognizer: capture, previewInterval: .zero)
        await startSpeech(model, capture: capture, previewEndpoint: model.configuration.endpointURL)
        capture.receive?(.partial("Two tickets"))
        await fulfillment(of: [started], timeout: 2)
        let visible = expectation(description: "Short subtitle displayed")
        let preview = model.$previewText.first(where: { $0 == "两张票" }).sink { _ in visible.fulfill() }
        defer { preview.cancel() }
        api.finish("两张票")
        await fulfillment(of: [visible], timeout: 2)

        let extended = expectation(description: "Longer source sent")
        api.onRequest = { extended.fulfill() }
        capture.receive?(.partial("Two tickets please"))
        await fulfillment(of: [extended], timeout: 2)
        for chunk in ["两", "两张"] {
            api.partial?(chunk)
            XCTAssertEqual(model.previewText, "两张票")
            XCTAssertEqual(model.pendingCaptionExcerpt, "please")
        }
        capture.receive?(.final("Two tickets please"))
        api.partial?("两张")
        XCTAssertEqual(model.translatedText, "两张票")
        XCTAssertEqual(model.pendingCaptionExcerpt, "please")
        XCTAssertTrue(model.store.records.isEmpty)
        XCTAssertNil(model.speakingTurnID)

        let saved = expectation(description: "Authoritative shorter translation committed")
        let records = model.store.$records.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        defer { records.cancel() }
        api.finish("两张")
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(api.requestedTexts, ["Two tickets", "Two tickets please"])
        XCTAssertEqual(model.turns.map(\.translatedText), ["两张"])
        XCTAssertEqual(model.store.records, model.turns)
        XCTAssertNil(model.pendingCaptionExcerpt)
    }

    func testExtendedFinalIdentifiesOldSubtitleUntilFirstChangedFullSourceChunk() async {
        await checkExtendedFinal(replayed: [" \n", " \n两", " \n两张", " \n两张票"], firstChange: " \n两张票，", completed: " \n两张票，明天的")
        await checkExtendedFinal(replayed: [" \n"], firstChange: " \n明", completed: " \n明天的两张票")
    }

    private func checkExtendedFinal(replayed: [String], firstChange: String, completed: String) async {
        let started = expectation(description: "Short preview requested")
        let api = SuspendedTranslationAPI { started.fulfill() }
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: api, recognizer: capture, previewInterval: .zero)
        await startSpeech(model, capture: capture, previewEndpoint: model.configuration.endpointURL)
        capture.receive?(.partial("Two tickets"))
        await fulfillment(of: [started], timeout: 2)
        let staleStream = api.partial
        staleStream?("两张票")
        XCTAssertNil(model.pendingCaptionExcerpt)

        let fullSource = "Two tickets for tomorrow"
        let requested = expectation(description: "Extended final requested")
        api.onRequest = { requested.fulfill() }
        capture.receive?(.final(fullSource))
        XCTAssertEqual(model.translatedText, "两张票")
        XCTAssertEqual(model.pendingCaptionExcerpt, "for tomorrow")
        await fulfillment(of: [requested], timeout: 2)
        api.finish("短句的迟到结果")
        staleStream?("旧请求的字幕")
        for chunk in replayed {
            api.partial?(chunk)
            XCTAssertEqual(model.translatedText, "两张票")
            XCTAssertEqual(model.pendingCaptionExcerpt, "for tomorrow")
        }

        api.partial?(firstChange)
        XCTAssertEqual(model.translatedText, firstChange)
        XCTAssertNil(model.pendingCaptionExcerpt)
        XCTAssertTrue(model.isTranslating)
        XCTAssertTrue(model.turns.isEmpty)
        XCTAssertTrue(model.store.records.isEmpty)
        let saved = expectation(description: "Only full translation saved")
        let observer = model.store.$records.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        defer { observer.cancel() }
        api.finish(completed)
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(api.requestedTexts, ["Two tickets", fullSource])
        XCTAssertEqual(model.store.records.map(\.translatedText), [completed])
        XCTAssertNil(model.pendingCaptionExcerpt)
    }

    func testCorrectionStartsNewRequestAndDiscardsLatePreviewChunksAndResult() async {
        let started = expectation(description: "Unconfirmed preview sent")
        let capture = ScriptedSpeechCapture()
        let api = SuspendedTranslationAPI { started.fulfill() }
        let model = makeModel(api: api, recognizer: capture, previewInterval: .zero)
        await startSpeech(model, capture: capture, previewEndpoint: model.configuration.endpointURL)
        capture.receive?(.partial("Meet at five"))
        await fulfillment(of: [started], timeout: 2)
        let staleStream = api.partial
        staleStream?("五点")
        let corrected = expectation(description: "Corrected final source sent")
        api.onRequest = { corrected.fulfill() }
        capture.receive?(.final("Meet at nine"))
        api.finish("五点见")
        await fulfillment(of: [corrected], timeout: 2)
        staleStream?("五点见")
        XCTAssertEqual(model.translatedText, "")
        XCTAssertTrue(model.turns.isEmpty)
        let saved = expectation(description: "Only the corrected turn saved")
        let observer = model.store.$records.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        api.finish("九点见")
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(api.requestedTexts, ["Meet at five", "Meet at nine"])
        XCTAssertEqual(model.store.records.map(\.sourceText), ["Meet at nine"])
        XCTAssertEqual(model.turns.map(\.translatedText), ["九点见"])
        withExtendedLifetime(observer) {}
    }

    func testOfflinePreviewKeepsRecognizingButOnlyManualRetrySendsTheConfirmedSource() async {
        let first = expectation(description: "Live preview sent")
        let api = SuspendedTranslationAPI { first.fulfill() }
        let capture = ScriptedSpeechCapture()
        let output = RecordingSpeechOutput()
        let model = makeModel(api: api, recognizer: capture, previewInterval: .zero, speechOutput: output)
        await startSpeech(model, capture: capture, previewEndpoint: model.configuration.endpointURL)
        capture.receive?(.partial("Two tickets"))
        await fulfillment(of: [first], timeout: 2)
        let staleStream = api.partial
        staleStream?("两张")
        let paused = expectation(description: "Further provider delivery paused for this turn")
        let issue = model.$previewInterruption.compactMap { $0 }.first().sink { _ in paused.fulfill() }
        defer { issue.cancel() }
        api.fail(URLError(.notConnectedToInternet))
        await fulfillment(of: [paused], timeout: 2)
        XCTAssertTrue(model.previewInterruption?.message.contains("没有网络连接") == true)
        XCTAssertFalse(model.livePreviewsEnabled)
        XCTAssertTrue(model.previewText.isEmpty)
        XCTAssertEqual(model.speechPhase, .listening)

        capture.receive?(.partial("Two tickets for tomorrow"))
        model.toggleListening()
        let confirmed = "Two tickets for tomorrow, please."
        capture.receive?(.final(confirmed))
        capture.receive?(.final(confirmed))
        staleStream?("迟到的字幕")
        XCTAssertFalse(model.isTranslating)
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertEqual(model.sourceText, confirmed)
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        XCTAssertTrue(model.errorMessage?.contains("没有网络连接") == true)
        XCTAssertTrue(model.translatedText.isEmpty)
        XCTAssertTrue(model.store.records.isEmpty)
        XCTAssertTrue(model.turns.isEmpty)
        XCTAssertTrue(output.spoken.isEmpty)
        XCTAssertEqual(api.requestedTexts, ["Two tickets"])

        let retry = expectation(description: "Explicit retry sends the final source once")
        api.onRequest = { retry.fulfill() }
        model.translateNow()
        model.translateNow()
        await fulfillment(of: [retry], timeout: 2)
        let saved = expectation(description: "Only completed retry saved")
        let records = model.store.$records.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        defer { records.cancel() }
        api.finish("请给我两张明天的票。")
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(api.requestedTexts, ["Two tickets", confirmed])
        XCTAssertEqual(model.store.records.map(\.sourceText), [confirmed])
        XCTAssertEqual(model.turns.map(\.translatedText), ["请给我两张明天的票。"])
    }

    func testPausedStreamKeepsOnlyCompletedMatchingPrefixWithoutResendingOrSpeaking() async {
        let first = expectation(description: "Short phrase sent")
        let longer = expectation(description: "Extended phrase sent")
        let capture = ScriptedSpeechCapture()
        let api = SuspendedTranslationAPI { first.fulfill() }
        let output = RecordingSpeechOutput()
        let model = makeModel(api: api, recognizer: capture, previewInterval: .zero, speechOutput: output)
        model.updateSpeechPreferences { $0.autoSpeak = true }
        await startSpeech(model, capture: capture, previewEndpoint: model.configuration.endpointURL)
        capture.receive?(.partial("Two tickets"))
        await fulfillment(of: [first], timeout: 2)
        api.onRequest = { longer.fulfill() }
        capture.receive?(.partial("Two tickets for tomorrow"))
        api.finish("两张票")
        await fulfillment(of: [longer], timeout: 2)
        let stream = api.partial
        stream?("明天的")
        XCTAssertEqual(model.previewText, "明天的")
        let paused = expectation(description: "Provider delivery paused")
        let observer = model.$previewInterruption.compactMap { $0 }.first().sink { _ in paused.fulfill() }
        defer { observer.cancel() }
        api.onRequest = { XCTFail("Do not send again after a failed preview") }
        api.fail(URLError(.notConnectedToInternet))
        await fulfillment(of: [paused], timeout: 2)
        stream?("迟到的片段")
        XCTAssertFalse(model.livePreviewsEnabled)
        XCTAssertEqual(model.previewText, "两张票")
        XCTAssertEqual(model.pendingCaptionExcerpt, "for tomorrow")
        capture.receive?(.partial("Three tickets for tomorrow"))
        XCTAssertTrue(model.previewText.isEmpty)
        XCTAssertNil(model.pendingCaptionExcerpt)
        capture.receive?(.partial("Two tickets for tonight"))
        XCTAssertEqual(model.previewText, "两张票")
        XCTAssertEqual(model.pendingCaptionExcerpt, "for tonight")
        capture.receive?(.final("Two tickets for tonight"))
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        XCTAssertEqual(model.sourceText, "Two tickets for tonight")
        XCTAssertTrue(model.translatedText.isEmpty)
        XCTAssertTrue(model.turns.isEmpty && model.store.records.isEmpty && output.spoken.isEmpty)
        XCTAssertEqual(api.requestedTexts, ["Two tickets", "Two tickets for tomorrow"])
    }

    func testTransientPreviewHiccupPausesCaptionsButStillTranslatesConfirmedFinalTurn() async {
        let first = expectation(description: "First preview sent")
        let longer = expectation(description: "Longer preview sent")
        let finalRequest = expectation(description: "Confirmed final turn sent after transient preview drop")
        let api = SuspendedTranslationAPI { first.fulfill() }
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: api, recognizer: capture, previewInterval: .zero)
        await startSpeech(model, capture: capture, previewEndpoint: model.configuration.endpointURL)
        capture.receive?(.partial("Two tickets"))
        await fulfillment(of: [first], timeout: 2)
        api.onRequest = { longer.fulfill() }
        capture.receive?(.partial("Two tickets for tomorrow"))
        api.finish("两张票")
        await fulfillment(of: [longer], timeout: 2)
        let paused = expectation(description: "Transient preview failure paused live captions")
        let observer = model.$previewInterruption.compactMap { $0 }.first().sink { _ in paused.fulfill() }
        defer { observer.cancel() }
        api.fail(URLError(.networkConnectionLost))
        await fulfillment(of: [paused], timeout: 2)
        XCTAssertFalse(model.livePreviewsEnabled)
        XCTAssertNil(model.previewInterruption?.providerFailure)
        XCTAssertEqual(model.previewText, "两张票")

        api.onRequest = { finalRequest.fulfill() }
        capture.receive?(.final("Two tickets for tonight"))
        await fulfillment(of: [finalRequest], timeout: 2)
        let saved = expectation(description: "Confirmed turn completes and saves")
        let turnObserver = model.$turns.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        defer { turnObserver.cancel() }
        api.finish("今晚的两张票")
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(model.turns.map(\.translatedText), ["今晚的两张票"])
        XCTAssertEqual(api.requestedTexts, ["Two tickets", "Two tickets for tomorrow", "Two tickets for tonight"])
    }

    func testPausedProviderDoesNotTurnUnconfirmedWordsIntoARetryOrDisableTheNextTurn() async {
        let first = expectation(description: "First preview sent")
        let api = SuspendedTranslationAPI { first.fulfill() }
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: api, recognizer: capture, previewInterval: .zero)
        await startSpeech(model, capture: capture, previewEndpoint: model.configuration.endpointURL)
        capture.receive?(.partial("Meet at"))
        await fulfillment(of: [first], timeout: 2)
        let paused = expectation(description: "Provider rejection shown while listening")
        let issue = model.$previewInterruption.compactMap { $0 }.first().sink { _ in paused.fulfill() }
        defer { issue.cancel() }
        api.fail(TranslationAPIError(message: "接口拒绝了请求。"))
        await fulfillment(of: [paused], timeout: 2)
        capture.receive?(.interrupted(lastTranscript: "Meet at nine"))
        XCTAssertEqual(model.turnRecovery, .reviewSource)
        XCTAssertEqual(model.sourceText, "Meet at nine")
        XCTAssertTrue(model.store.records.isEmpty)

        let next = expectation(description: "Next independent turn can use authorized live previews")
        api.onRequest = { next.fulfill() }
        await startSpeech(model, capture: capture)
        XCTAssertNil(model.previewInterruption)
        XCTAssertTrue(model.livePreviewsEnabled)
        capture.receive?(.partial("Thanks"))
        await fulfillment(of: [next], timeout: 2)
        XCTAssertEqual(api.requestedTexts, ["Meet at", "Thanks"])
        model.suspend()
        api.finish()
    }

    func testFailedPromotedRequestKeepsManualRetryAfterFixingKeyForSameEndpoint() async throws {
        let started = expectation(description: "External preview started")
        let capture = ScriptedSpeechCapture()
        let api = SuspendedTranslationAPI { started.fulfill() }
        let output = RecordingSpeechOutput()
        let model = makeModel(api: api, recognizer: capture, previewInterval: .zero, speechOutput: output)
        model.updateSpeechPreferences { $0.autoSpeak = true }
        await startSpeech(model, capture: capture, previewEndpoint: model.configuration.endpointURL)
        capture.receive?(.partial("Tomorrow"))
        await fulfillment(of: [started], timeout: 2)
        api.onRequest = { XCTFail("Do not replay the failed request automatically") }
        api.partial?("明")
        capture.receive?(.final("Tomorrow"))
        let failed = expectation(description: "User can retry the confirmed source")
        let observer = model.$errorMessage.compactMap { $0 }.first().sink { _ in failed.fulfill() }
        api.fail(TranslationAPIError(message: "API Key 无效，请在设置中检查。", recovery: .checkProvider))
        await fulfillment(of: [failed], timeout: 2)
        XCTAssertTrue(model.errorMessage?.contains("API Key") == true)
        XCTAssertEqual(model.turnRecovery, .checkProvider)
        try model.saveTranslationKey("replacement-fixture")
        XCTAssertFalse(model.isTranslating)
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        XCTAssertEqual(model.translatedText, "")
        XCTAssertEqual(model.sourceText, "Tomorrow")
        XCTAssertTrue(model.turns.isEmpty)
        XCTAssertTrue(model.store.records.isEmpty)
        XCTAssertEqual(api.requestedTexts, ["Tomorrow"])
        XCTAssertTrue(output.spoken.isEmpty)
        let retried = expectation(description: "Manual retry sent")
        api.onRequest = { retried.fulfill() }
        model.translateNow()
        await fulfillment(of: [retried], timeout: 2)
        XCTAssertEqual(api.apiKey, "replacement-fixture")
        let saved = expectation(description: "Only successful retry saved")
        let records = model.store.$records.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        api.finish("明天")
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(output.spoken.map(\.speechString), ["明天"])
        model.stopSpeaking()
        XCTAssertEqual(model.store.records.map(\.translatedText), ["明天"])
        XCTAssertEqual(api.requestedTexts, ["Tomorrow", "Tomorrow"])
        withExtendedLifetime((observer, records)) {}
    }

    func testCancellationAfterPromotionRejectsLatePartialAndFinal() async throws {
        let started = expectation(description: "External preview started")
        let capture = ScriptedSpeechCapture()
        let api = SuspendedTranslationAPI { started.fulfill() }
        var model: TranslationViewModel? = makeModel(api: api, recognizer: capture, previewInterval: .zero)
        await startSpeech(try XCTUnwrap(model), capture: capture, previewEndpoint: model?.configuration.endpointURL)
        capture.receive?(.partial("Tomorrow"))
        await fulfillment(of: [started], timeout: 2)
        capture.receive?(.final("Tomorrow"))
        model?.suspend()
        api.partial?("明")
        XCTAssertFalse(try XCTUnwrap(model).isTranslating)
        XCTAssertEqual(model?.translatedText, "")
        XCTAssertEqual(model?.turnRecovery, .retryTranslation)
        await assertCancelledRequestCannotPublishFinalResult(api: api, model: &model)
        XCTAssertEqual(api.requestedTexts, ["Tomorrow"])
    }

    func testOtherEndpointConsentDoesNotSendDrafts() async {
        let unexpected = expectation(description: "No draft delivery")
        unexpected.isInverted = true
        let api = SuspendedTranslationAPI { unexpected.fulfill() }
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: api, recognizer: capture, previewInterval: .zero)
        await startSpeech(model, capture: capture, previewEndpoint: URL(string: "https://other.invalid/v1"))
        capture.receive?(.partial("Private draft"))
        await fulfillment(of: [unexpected], timeout: 0.1)
        XCTAssertFalse(model.livePreviewsEnabled)
        XCTAssertTrue(api.requestedTexts.isEmpty)
        model.suspend()
    }

    func testModeChoiceOnlyAffectsFutureRecordingAndNeverCarriesOverToAnotherEndpoint() async throws {
        let capture = ScriptedSpeechCapture()
        let api = SuspendedTranslationAPI { XCTFail("Changing mode must not send text") }
        let model = makeModel(api: api, recognizer: capture)
        let endpoint = try XCTUnwrap(model.configuration.endpointURL)
        model.sourceText = "Unsent draft"
        XCTAssertTrue(model.selectProviderSpeechMode(.live, for: endpoint))
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertTrue(capture.onDeviceOnlyRequests.isEmpty)
        XCTAssertEqual(model.sourceText, "Unsent draft")
        await startSpeech(model, capture: capture)
        XCTAssertTrue(model.livePreviewsEnabled)
        XCTAssertFalse(model.selectProviderSpeechMode(.finalOnly, for: endpoint))
        model.suspend()
        XCTAssertTrue(model.selectProviderSpeechMode(.finalOnly, for: endpoint))
        await startSpeech(model, capture: capture)
        XCTAssertFalse(model.livePreviewsEnabled)
        model.suspend()
        try model.configureProvider(baseURL: "https://next.invalid/v1", model: "fixture", key: "fixture")
        XCTAssertNil(model.providerSpeechMode)
        XCTAssertFalse(model.selectProviderSpeechMode(.live, for: endpoint))
        XCTAssertTrue(model.selectProviderSpeechMode(.live, for: try XCTUnwrap(model.configuration.endpointURL)))
        model.clearConversation()
        XCTAssertEqual(model.providerSpeechMode, .live)
        XCTAssertEqual(model.configuration.providerSpeechMode, .live)
        XCTAssertTrue(api.requestedTexts.isEmpty)
    }

    func testProviderSpeechModePersistsAcrossRelaunchForSameEndpointAndResetsWhenKeyRemoved() throws {
        let name = "MuralTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        let history = makeHistoryDirectory()
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        addTeardownBlock { try TranslationKeychain.remove(service: name) }
        let store = TranslationStore(defaults: defaults, historyDirectory: history)
        let model = TranslationViewModel(store: store, api: SuspendedTranslationAPI { XCTFail("No request") }, credentialService: name)
        model.updateScenePhase(.active)
        try model.configureProvider(baseURL: "https://persisted.invalid/v1", model: "fixture", key: "fixture")
        let endpoint = try XCTUnwrap(model.configuration.endpointURL)
        XCTAssertTrue(model.selectProviderSpeechMode(.finalOnly, for: endpoint))

        let reopenedStore = TranslationStore(defaults: defaults, historyDirectory: history)
        let reopened = TranslationViewModel(store: reopenedStore, api: SuspendedTranslationAPI { XCTFail("No request") }, credentialService: name)
        reopened.updateScenePhase(.active)
        XCTAssertEqual(reopened.providerSpeechMode, .finalOnly)

        try reopened.removeTranslationKey()
        XCTAssertNil(reopened.providerSpeechMode)
        XCTAssertNil(reopened.configuration.providerSpeechMode)
    }

    @available(iOS 18, *)
    func testObsoleteMicrophoneControlsCannotCancelTheTailOrActOnAnotherRecording() async throws {
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No external translation") }, recognizer: capture)
        model.updateConfiguration { $0.service = .system }
        let turn = TranslationRecord(sourceLanguage: "中文", targetLanguage: "英语", sourceText: "好", translatedText: "OK")
        let reply = try XCTUnwrap(ReplyDirection(to: turn))
        let firstStart = model.recordingControl
        await startSpeech(model, capture: capture, reply: reply)
        let firstFinish = model.recordingControl
        capture.receive?(.partial("Two"))
        XCTAssertEqual(model.captureReply, reply)
        model.performRecordingControl(firstFinish)
        let firstCancelWait = model.recordingControl
        model.performRecordingControl(firstFinish)
        XCTAssertEqual(model.speechPhase, .finishing)
        XCTAssertEqual(capture.endedInputs, 1)
        XCTAssertEqual(model.captureReply, reply)
        capture.receive?(.final("Two tickets"))
        let request = try XCTUnwrap(model.deviceRequest)
        model.finishDeviceRequest(request, result: .success(.init("两张票")))
        for stale in [firstStart, firstFinish, firstCancelWait] { model.performRecordingControl(stale) }
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertNil(model.captureReply)
        XCTAssertEqual(model.turns.map(\.sourceText), ["Two tickets"])

        await startSpeech(model, capture: capture)
        model.performRecordingControl(firstFinish)
        XCTAssertEqual(model.speechPhase, .listening)
        capture.receive?(.partial("Tomorrow"))
        model.performRecordingControl(model.recordingControl)
        model.performRecordingControl(firstCancelWait)
        XCTAssertEqual(model.speechPhase, .finishing)
        model.performRecordingControl(model.recordingControl)
        capture.receive?(.final("Late"))
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertEqual(model.turnRecovery, .reviewSource)
        XCTAssertEqual(model.sourceText, "Tomorrow")
        XCTAssertEqual(model.turns.count, 1)
        XCTAssertEqual(capture.onDeviceOnlyRequests.count, 2)
    }

    func testReplyUsesCardsLanguagesAndSilentReplyPreservesOriginalDraft() async throws {
        let requested = expectation(description: "Confirmed reply sent")
        let capture = ScriptedSpeechCapture()
        let api = SuspendedTranslationAPI { requested.fulfill() }
        let model = makeModel(api: api, recognizer: capture)
        let originalConfiguration = model.configuration
        model.sourceText = "未发送的草稿"
        let turn = TranslationRecord(sourceLanguage: "日语", targetLanguage: "英语", sourceText: "はい", translatedText: "Yes")
        let reply = try XCTUnwrap(ReplyDirection(to: turn))
        await startSpeech(model, capture: capture, reply: reply)
        XCTAssertEqual(capture.lastLocale, Locale(identifier: "en-US"))
        XCTAssertEqual(model.captureReply, reply)
        capture.receive?(.final(" "))
        XCTAssertEqual(model.configuration, originalConfiguration)
        XCTAssertEqual(model.sourceText, "未发送的草稿")
        XCTAssertNil(model.captureReply)
        XCTAssertEqual(model.speechInputFallback?.reply, reply)
        XCTAssertTrue(model.parkedDrafts.isEmpty)

        await startSpeech(model, capture: capture, reply: reply)
        XCTAssertNil(model.speechInputFallback)
        capture.receive?(.partial("Thank"))
        capture.receive?(.partial("Thank you"))
        capture.receive?(.final("Thank you"))
        await fulfillment(of: [requested], timeout: 2)
        XCTAssertEqual(api.configuration?.sourceLanguage, "英语")
        XCTAssertEqual(api.configuration?.targetLanguage, "日语")
        XCTAssertEqual(api.configuration?.approvedEndpoint, originalConfiguration.approvedEndpoint)
        let saved = expectation(description: "Reply saved")
        let observer = model.store.$records.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        api.finish("ありがとう")
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(model.turns.first?.targetLanguage, "日语")
        let draft = try XCTUnwrap(model.parkedDrafts.first)
        XCTAssertEqual(model.parkedDrafts.map(\.text), ["未发送的草稿"])
        XCTAssertEqual(draft.sourceLanguage, originalConfiguration.sourceLanguage)
        XCTAssertEqual(draft.targetLanguage, originalConfiguration.targetLanguage)
        XCTAssertFalse(model.hasUnfinishedSource)
        XCTAssertTrue(model.restoreDraft(id: draft.id))
        XCTAssertFalse(model.restoreDraft(id: draft.id))
        XCTAssertTrue(model.parkedDrafts.isEmpty)
        XCTAssertEqual(model.configuration, originalConfiguration)
        XCTAssertEqual(model.sourceText, "未发送的草稿")
        XCTAssertTrue(model.hasUnfinishedSource)
        XCTAssertEqual(api.requestedTexts, ["Thank you"])
        XCTAssertEqual(model.store.records.map(\.sourceText), ["Thank you"])
        withExtendedLifetime(observer) {}
    }

    func testRestoringUnconfirmedSpeechSwapsCurrentDraftAndNeverTranslates() async throws {
        let api = SuspendedTranslationAPI { XCTFail("Restoring a draft must not send it") }
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: api, recognizer: capture)
        model.sourceText = "First typed draft"
        await startSpeech(model, capture: capture)
        capture.receive?(.interrupted(lastTranscript: "Check this sentence"))
        let typed = try XCTUnwrap(model.parkedDrafts.first)
        XCTAssertEqual(model.turnRecovery, .reviewSource)
        XCTAssertTrue(model.restoreDraft(id: typed.id))
        XCTAssertEqual(model.sourceText, "First typed draft")
        XCTAssertNil(model.turnRecovery)
        XCTAssertEqual(model.parkedDrafts.map(\.text), ["Check this sentence"])
        let unconfirmed = try XCTUnwrap(model.parkedDrafts.first)
        model.sourceText = "Revised typed draft"
        XCTAssertTrue(model.restoreDraft(id: unconfirmed.id))
        XCTAssertEqual(model.sourceText, "Check this sentence")
        XCTAssertEqual(model.turnRecovery, .reviewSource)
        XCTAssertEqual(model.parkedDrafts.map(\.text), ["Revised typed draft"])
        model.clearConversation()
        XCTAssertTrue(model.parkedDrafts.isEmpty)
        XCTAssertFalse(model.hasUnfinishedSource)
        XCTAssertTrue(model.sourceText.isEmpty)
        XCTAssertTrue(api.requestedTexts.isEmpty)
        XCTAssertTrue(model.store.records.isEmpty)
    }

    func testReusingIdenticalHistoryPreservesReaderDraftAndDiscardTargetsOnlyTheParkedID() throws {
        let api = SuspendedTranslationAPI { XCTFail("Managing drafts must not translate") }
        let model = makeModel(api: api)
        let original = TranslationRecord(sourceLanguage: "英语", targetLanguage: "中文", sourceText: "Two tickets", translatedText: "两张票", isFavorite: true)
        XCTAssertTrue(model.store.save(original))
        model.sourceText = "Separate draft"
        let turn = TranslationRecord(sourceLanguage: "中文", targetLanguage: "英语", sourceText: "几张？", translatedText: "How many?")
        XCTAssertTrue(model.prepareTypedReply(try XCTUnwrap(ReplyDirection(to: turn))))
        let separate = try XCTUnwrap(model.parkedDrafts.first)
        model.sourceText = original.sourceText
        XCTAssertTrue(model.useOriginal(from: original))
        XCTAssertTrue(model.useOriginal(from: original))
        XCTAssertNil(model.typedReplyLanguage)
        XCTAssertEqual(model.parkedDrafts.map(\.text), [separate.text, original.sourceText])
        let reader = try XCTUnwrap(model.parkedDrafts.last)
        XCTAssertEqual(reader.typedReplyLanguage, .en)
        XCTAssertTrue(model.restoreDraft(id: reader.id))
        let historyCopy = try XCTUnwrap(model.parkedDrafts.last)
        XCTAssertNil(historyCopy.typedReplyLanguage)
        model.discardParkedDraft(id: reader.id)
        XCTAssertEqual(model.parkedDrafts.map(\.id), [separate.id, historyCopy.id])
        model.discardParkedDraft(id: historyCopy.id)
        XCTAssertEqual(model.parkedDrafts.map(\.id), [separate.id])
        XCTAssertEqual(model.sourceText, original.sourceText)
        XCTAssertEqual(model.typedReplyLanguage, .en)
        XCTAssertEqual(model.configuration.sourceLanguage, "英语")
        XCTAssertEqual(model.configuration.targetLanguage, "中文")
        XCTAssertEqual(model.store.records, [original])
        XCTAssertTrue(model.turns.isEmpty && api.requestedTexts.isEmpty)
    }

    func testEditingOldOriginalPreservesAnotherDraftWithoutCopyingProviderSettings() throws {
        let api = SuspendedTranslationAPI { XCTFail("Opening an old original must not send it") }
        let model = makeModel(api: api)
        model.sourceText = "Unsent"
        let record = TranslationRecord(sourceLanguage: "日语", targetLanguage: "英语", sourceText: "はい", translatedText: "Yes")
        XCTAssertTrue(model.useOriginal(from: record))
        XCTAssertTrue(model.useOriginal(from: record))
        XCTAssertEqual(model.parkedDrafts.map(\.text), ["Unsent"])
        let pending = try XCTUnwrap(model.parkedDrafts.first)
        try model.configureProvider(baseURL: "https://next.invalid/v1", model: "new-model", key: "fixture")
        let receivingEndpoint = model.configuration.approvedEndpoint
        XCTAssertTrue(model.restoreDraft(id: pending.id))
        XCTAssertEqual(model.configuration.approvedEndpoint, receivingEndpoint)
        XCTAssertEqual(model.configuration.model, "new-model")
        XCTAssertEqual(model.sourceText, "Unsent")
        XCTAssertEqual(model.parkedDrafts.map(\.text), ["はい"])
        model.clear()
        XCTAssertTrue(model.sourceText.isEmpty)
        XCTAssertEqual(model.parkedDrafts.map(\.text), ["はい"])
        XCTAssertTrue(model.store.records.isEmpty)
        XCTAssertTrue(api.requestedTexts.isEmpty)
    }

    func testRevisedRecognitionReplacesSlowPreviewBeforeItReturnsAndOnlyCommitsCorrection() async {
        let first = expectation(description: "First draft requested")
        let second = expectation(description: "Corrected draft requested")
        let capture = ScriptedSpeechCapture()
        let api = SuspendedTranslationAPI { first.fulfill() }
        let model = makeModel(api: api, recognizer: capture, previewInterval: .zero)
        await startSpeech(model, capture: capture, previewEndpoint: model.configuration.endpointURL)
        capture.receive?(.partial("I can"))
        await fulfillment(of: [first], timeout: 2)
        let staleStream = api.partial
        staleStream?("我可以")
        XCTAssertNil(model.pendingCaptionExcerpt)
        capture.receive?(.partial("I can help"))
        XCTAssertEqual(model.previewText, "我可以")
        XCTAssertEqual(model.pendingCaptionExcerpt, "help")
        api.onRequest = { second.fulfill() }
        capture.receive?(.partial("I cannot"))
        capture.receive?(.partial("I can’t"))
        XCTAssertEqual(model.previewText, "")
        XCTAssertEqual(model.caption.repeated, "I can")
        staleStream?("迟到的肯定句字幕")
        XCTAssertEqual(model.previewText, "")
        XCTAssertNil(model.pendingCaptionExcerpt)
        await fulfillment(of: [second], timeout: 2)
        XCTAssertEqual(api.requestedTexts, ["I can", "I can’t"])
        XCTAssertEqual(model.previewText, "")
        api.partial?("我不能")
        staleStream?("旧字幕")
        XCTAssertEqual(model.previewText, "我不能")
        XCTAssertNil(model.pendingCaptionExcerpt)
        XCTAssertEqual(model.speechPhase, .listening)
        XCTAssertEqual(capture.cancelledCaptures, 0)
        capture.receive?(.final("I can’t"))
        api.fail(URLError(.cancelled))
        staleStream?("不能作为定稿")
        XCTAssertEqual(model.translatedText, "我不能")
        XCTAssertTrue(model.turns.isEmpty)
        XCTAssertTrue(model.store.records.isEmpty)
        let saved = expectation(description: "Only the replacement request commits")
        let observer = model.store.$records.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        defer { observer.cancel() }
        api.finish("我不能。")
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(api.requestedTexts, ["I can", "I can’t"])
        XCTAssertNil(model.turnRecovery)
        XCTAssertEqual(model.turns.map(\.translatedText), ["我不能。"])
        XCTAssertEqual(model.store.records, model.turns)
    }

    func testGroupedAmountRetractsStreamingPriceAndOnlyTheFinalPriceCanBePlayed() async throws {
        try await checkStreamingNumberCorrection(original: "Payer 5", revised: "Payer 5\u{202F}000 euros", oldCaption: "支付五元", oldFinal: "支付五欧元", newCaption: "支付五千", newFinal: "支付五千欧元")
    }

    func testPercentageRetractsStreamingNumberBeforeOldRequestCanPublishAgain() async throws {
        try await checkStreamingNumberCorrection(original: "Remise de 15", revised: "Remise de 15\u{202F}%", oldCaption: "减十五", oldFinal: "减十五元", newCaption: "折扣百分之", newFinal: "折扣百分之十五")
    }

    private func checkStreamingNumberCorrection(original: String, revised: String, oldCaption: String, oldFinal: String, newCaption: String, newFinal: String) async throws {
        let first = expectation(description: "Request initial number")
        let replacement = expectation(description: "Request revised number without waiting for old stream")
        let api = SuspendedTranslationAPI { first.fulfill() }
        let capture = ScriptedSpeechCapture()
        let output = RecordingSpeechOutput()
        let model = makeModel(api: api, recognizer: capture, previewInterval: .zero, speechOutput: output)
        model.updateConfiguration { $0.sourceLanguage = "法语" }
        await startSpeech(model, capture: capture, previewEndpoint: model.configuration.endpointURL)
        capture.receive?(.partial(original))
        await fulfillment(of: [first], timeout: 2)
        let staleStream = api.partial
        staleStream?(oldCaption)
        XCTAssertEqual(model.previewText, oldCaption)

        api.onRequest = { replacement.fulfill() }
        capture.receive?(.partial(revised))
        XCTAssertTrue(model.previewText.isEmpty)
        XCTAssertNil(model.pendingCaptionExcerpt)
        staleStream?(oldFinal)
        XCTAssertTrue(model.previewText.isEmpty)
        await fulfillment(of: [replacement], timeout: 2)
        api.partial?(newCaption)
        model.toggleListening()
        capture.receive?(.final(revised))
        XCTAssertEqual(model.translatedText, newCaption)
        XCTAssertTrue(model.turns.isEmpty && model.store.records.isEmpty && output.spoken.isEmpty)

        let saved = expectation(description: "Save only the revised translation")
        let observer = model.store.$records.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        defer { observer.cancel() }
        api.finish(oldFinal)
        api.finish(newFinal)
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(api.requestedTexts, [original, revised])
        XCTAssertEqual(model.turns.map(\.sourceText), [revised])
        XCTAssertEqual(model.turns.map(\.translatedText), [newFinal])
        XCTAssertEqual(model.store.records, model.turns)
        XCTAssertTrue(output.spoken.isEmpty)
        model.toggleSpeech(try XCTUnwrap(model.turns.first))
        XCTAssertEqual(output.spoken.map(\.speechString), [newFinal])
    }

    @available(iOS 18, *)
    func testLocalPreviewFailureKeepsMatchingPrefixUntilEntireFinalIsTranslated() async throws {
        let capture = ScriptedSpeechCapture()
        let api = SuspendedTranslationAPI { XCTFail("Local subtitle failure must not contact a provider") }
        let model = makeModel(api: api, recognizer: capture, previewInterval: .zero)
        model.updateConfiguration { $0.service = .system; $0.sourceLanguage = "英语" }
        await startSpeech(model, capture: capture)
        let short = try await startDevicePreview("At six", model: model, capture: capture)
        model.finishDeviceRequest(short, result: .success(.init("六点")))
        let extended = try await startDevicePreview("At six tonight", model: model, capture: capture)
        model.finishDeviceRequest(extended, result: .failure(DevicePreviewUnavailable.unknown))
        XCTAssertFalse(model.livePreviewsEnabled)
        XCTAssertEqual(model.previewText, "六点")
        XCTAssertEqual(model.pendingCaptionExcerpt, "tonight")
        model.toggleListening()
        capture.receive?(.final(extended.text))
        let final = try XCTUnwrap(model.deviceRequest)
        XCTAssertFalse(final.requiresInstalledPack)
        XCTAssertEqual(final.text, extended.text)
        XCTAssertEqual(model.translatedText, "六点")
        XCTAssertEqual(model.pendingCaptionExcerpt, "tonight")
        XCTAssertTrue(model.turns.isEmpty && model.store.records.isEmpty)
        model.finishDeviceRequest(final, result: .success(.init("今晚六点")))
        XCTAssertEqual(model.store.records.map(\.translatedText), ["今晚六点"])
        XCTAssertNil(model.pendingCaptionExcerpt)
        XCTAssertTrue(api.requestedTexts.isEmpty)
    }

    @available(iOS 18, *)
    func testNumberRevisionDropsCachedAmountEvenWhenFirstSeenInFinal() async throws {
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No cloud fallback") }, recognizer: capture, previewInterval: .seconds(60))
        model.updateConfiguration { $0.service = .system; $0.sourceLanguage = "英语" }
        await startSpeech(model, capture: capture)
        let first = try await startDevicePreview("Pay 5", model: model, capture: capture)
        model.finishDeviceRequest(first, result: .success(.init("付五元")))
        capture.receive?(.partial("Pay 50"))
        XCTAssertTrue(model.previewText.isEmpty)
        capture.receive?(.partial("Pay 5"))
        XCTAssertEqual(model.previewText, "付五元")
        capture.receive?(.final("Pay 5.50?"))
        let final = try XCTUnwrap(model.deviceRequest)
        XCTAssertEqual(final.text, "Pay 5.50?")
        XCTAssertTrue(model.translatedText.isEmpty)
        XCTAssertTrue(model.turns.isEmpty)
        model.finishDeviceRequest(final, result: .success(.init("付五元五角吗？")))
        XCTAssertEqual(model.store.records.map(\.translatedText), ["付五元五角吗？"])
    }

    @available(iOS 18, *)
    func testFinalMinutesRetractCachedDepartureTimeBeforeStartingFullLocalTranslation() async throws {
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No cloud fallback") }, recognizer: capture, previewInterval: .zero)
        model.updateConfiguration { $0.service = .system; $0.sourceLanguage = "法语" }
        await startSpeech(model, capture: capture)
        let first = try await startDevicePreview("Départ à 17 :", model: model, capture: capture)
        model.finishDeviceRequest(first, result: .success(.init("十七点出发")))
        XCTAssertEqual(model.previewText, "十七点出发")
        model.toggleListening()
        capture.receive?(.final("Départ à 17 : 30"))
        let final = try XCTUnwrap(model.deviceRequest)
        XCTAssertEqual(final.text, "Départ à 17 : 30")
        XCTAssertTrue(model.translatedText.isEmpty && model.turns.isEmpty && model.store.records.isEmpty)
        XCTAssertNil(model.pendingCaptionExcerpt)
        model.finishDeviceRequest(final, result: .success(.init("十七点半出发")))
        XCTAssertEqual(model.store.records.map(\.translatedText), ["十七点半出发"])
    }

    @available(iOS 18, *)
    func testCorrectedDevicePreviewReplacesPendingJobAndIgnoresObsoletePackFailure() async throws {
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No cloud fallback") }, recognizer: capture, previewInterval: .zero)
        model.updateConfiguration { $0.service = .system; $0.sourceLanguage = "英语" }
        await startSpeech(model, capture: capture)
        let first = try await startDevicePreview("At five", model: model, capture: capture)
        let second = try await startDevicePreview("At six", model: model, capture: capture)
        XCTAssertNotEqual(second.id, first.id)
        model.finishDeviceRequest(first, result: .success(.init("五点")))
        XCTAssertTrue(model.previewText.isEmpty)
        XCTAssertEqual(model.devicePreviewRequest?.id, second.id)
        capture.receive?(.partial("At seven"))
        model.finishDeviceRequest(second, result: .failure(DevicePreviewUnavailable.needsLanguagePack))
        XCTAssertNil(model.previewInterruption)
        XCTAssertTrue(model.livePreviewsEnabled)
        let latest = try await startDevicePreview("At seven", model: model, capture: capture)
        capture.receive?(.final(latest.text))
        model.finishDeviceRequest(second, result: .success(.init("六点")))
        XCTAssertEqual(model.deviceRequest?.id, latest.id)
        XCTAssertTrue(model.turns.isEmpty)
        model.finishDeviceRequest(latest, result: .success(.init("七点")))
        XCTAssertEqual(model.store.records.map(\.translatedText), ["七点"])
    }

    @available(iOS 18, *)
    func testReturningToCompatibleSourceKeepsRunningJobAndReusesCompletedPreview() async throws {
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No cloud request") }, recognizer: capture, previewInterval: .zero)
        model.updateConfiguration { $0.service = .system; $0.sourceLanguage = "英语" }
        await startSpeech(model, capture: capture)
        let first = try await startDevicePreview("Take the train", model: model, capture: capture)
        let unexpected = expectation(description: "Transient correction must not replace a compatible job")
        unexpected.isInverted = true
        let changes = model.$activeDeviceRequest.dropFirst().compactMap { $0 }.sink { _ in unexpected.fulfill() }
        capture.receive?(.partial("Take the bus"))
        capture.receive?(.partial("Take the train home"))
        await fulfillment(of: [unexpected], timeout: 0.1)
        changes.cancel()
        XCTAssertEqual(model.devicePreviewRequest?.id, first.id)

        model.finishDeviceRequest(first, result: .success(.init("坐火车")))
        XCTAssertEqual(model.previewText, "坐火车")
        XCTAssertEqual(model.pendingCaptionExcerpt, "home")
        let longer = try await startDevicePreview("Take the train home", model: model, capture: capture)
        capture.receive?(.partial("Walk"))
        XCTAssertTrue(model.previewText.isEmpty)
        XCTAssertNil(model.pendingCaptionExcerpt)
        capture.receive?(.partial(first.text))
        XCTAssertEqual(model.previewText, "坐火车")
        XCTAssertNil(model.pendingCaptionExcerpt)
        XCTAssertNil(model.activeDeviceRequest)
        capture.receive?(.final(first.text))
        model.finishDeviceRequest(longer, result: .success(.init("坐火车回家")))
        XCTAssertNil(model.activeDeviceRequest)
        XCTAssertEqual(model.store.records.map(\.translatedText), ["坐火车"])
    }

    func testEndingInputDoesNotDispatchQueuedCorrectionUntilConfirmed() async {
        let first = expectation(description: "Preview sent")
        let api = SuspendedTranslationAPI { first.fulfill() }
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: api, recognizer: capture, previewInterval: .zero)
        await startSpeech(model, capture: capture, previewEndpoint: model.configuration.endpointURL)
        capture.receive?(.partial("At two"))
        await fulfillment(of: [first], timeout: 2)
        let unwanted = expectation(description: "No new previews after microphone closes")
        unwanted.isInverted = true
        api.onRequest = { unwanted.fulfill() }
        capture.receive?(.partial("At ten"))
        model.toggleListening()
        capture.receive?(.partial("At ten thirty"))
        api.finish("两点")
        await fulfillment(of: [unwanted], timeout: 0.1)
        XCTAssertEqual(model.speechPhase, .finishing)
        XCTAssertTrue(model.previewText.isEmpty)
        XCTAssertTrue(model.store.records.isEmpty)
        let confirmed = expectation(description: "Corrected final sent")
        api.onRequest = { confirmed.fulfill() }
        capture.receive?(.final("At ten thirty."))
        await fulfillment(of: [confirmed], timeout: 2)
        XCTAssertEqual(api.requestedTexts, ["At two", "At ten thirty."])
        let saved = expectation(description: "Corrected time committed")
        let observer = model.store.$records.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        defer { observer.cancel() }
        api.finish("十点半。")
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(model.turns.map(\.translatedText), ["十点半。"])
    }

    @available(iOS 18, *)
    func testMissingOfflinePackKeepsCapturingAndSendsOnlyFinalTextToDevice() async throws {
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No cloud fallback") }, recognizer: capture, previewInterval: .zero)
        model.updateConfiguration { $0.service = .system; $0.sourceLanguage = "英语" }
        await startSpeech(model, capture: capture)
        let preview = try await startDevicePreview("At five", model: model, capture: capture)
        capture.receive?(.partial("At five tonight"))
        let missingPack: Error
        #if compiler(>=6.2)
        if #available(iOS 26, *) { missingPack = TranslationError.notInstalled } else { missingPack = DevicePreviewUnavailable.needsLanguagePack }
        #else
        missingPack = DevicePreviewUnavailable.needsLanguagePack
        #endif
        model.finishDeviceRequest(preview, result: .failure(missingPack))
        XCTAssertEqual(model.previewInterruption, .finishLocally(DevicePreviewUnavailable.needsLanguagePack.message))
        XCTAssertFalse(model.livePreviewsEnabled)
        XCTAssertEqual(model.speechPhase, .listening)
        capture.receive?(.partial("At six tonight"))
        XCTAssertEqual(model.sourceText, "At six tonight")
        XCTAssertTrue(model.previewText.isEmpty)
        XCTAssertNil(model.deviceRequest)
        XCTAssertTrue(model.store.records.isEmpty)

        capture.receive?(.final("At six tonight."))
        XCTAssertNil(model.previewInterruption)
        XCTAssertNil(model.devicePreviewRequest)
        let final = try XCTUnwrap(model.deviceRequest)
        XCTAssertEqual(final.text, "At six tonight.")
        model.finishDeviceRequest(final, result: .success(.init("今晚六点。")))
        XCTAssertEqual(model.store.records.map(\.sourceText), ["At six tonight."])
    }

    @available(iOS 18, *)
    func testAutomaticSpeechPinsPreviewLocaleButNotFinalTranslationSource() async throws {
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No cloud request") }, recognizer: capture, previewInterval: .zero)
        model.updateConfiguration { $0.service = .system }
        model.updateSpeechPreferences { $0.automaticMicrophoneLanguage = .ja }
        let japanese = Locale(identifier: "ja-JP")
        XCTAssertEqual(model.microphoneLocale, japanese)
        capture.permissionStep = .askRecognition
        let started = expectation(description: "Permission granted for Japanese")
        capture.onStart = { started.fulfill() }
        model.toggleListening()
        XCTAssertEqual(model.speechPhase, .requestingPermission)
        model.updateSpeechPreferences { $0.automaticMicrophoneLanguage = .pt }
        XCTAssertEqual(model.microphoneLocale, japanese)
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(capture.lastLocale, japanese)
        let preview = try await startDevicePreview("こんにちは", model: model, capture: capture)
        XCTAssertEqual(preview.pair.source, capture.lastLocale?.language)
        model.finishDeviceRequest(preview, result: .success(.init("你好")))
        capture.receive?(.final("こんにちは、田中さん"))
        let final = try XCTUnwrap(model.deviceRequest)
        XCTAssertNil(final.pair.source)
        XCTAssertNil(model.captureLocale)
        model.finishDeviceRequest(final, result: .success(.init("你好，田中先生")))
        XCTAssertEqual(try XCTUnwrap(model.turns.first).effectiveSourceLanguage, "自动识别")
        XCTAssertEqual(model.configuration.sourceLanguage, "自动识别")
        await startSpeech(model, capture: capture)
        XCTAssertEqual(capture.lastLocale, Locale(identifier: "pt-BR"))
        XCTAssertEqual(capture.onDeviceOnlyRequests, [true, true])
        model.suspend()
    }

    func testUnknownSavedSourceDoesNotStartSpeechOrReplaceDraft() {
        let capture = ScriptedSpeechCapture()
        capture.authorize = { XCTFail("Unknown source must not request microphone access"); return false }
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No external request") }, recognizer: capture)
        model.updateConfiguration { $0.sourceLanguage = "旧语言" }
        model.sourceText = "没有写完"
        XCTAssertNil(model.microphoneLocale)
        model.toggleListening()
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertNil(model.captureLocale)
        XCTAssertTrue(capture.onDeviceOnlyRequests.isEmpty)
        XCTAssertEqual(model.configuration.sourceLanguage, "旧语言")
        XCTAssertEqual(model.sourceText, "没有写完")
        XCTAssertTrue(model.parkedDrafts.isEmpty)
        XCTAssertTrue(model.errorMessage?.contains("原文语言") == true)
    }

    func testMatchingMicrophoneDoesNotStartCaptureSendDraftOrStopPlaybackButAllowsValidReply() async throws {
        let capture = ScriptedSpeechCapture()
        capture.authorize = { XCTFail("Direction must be checked before permissions"); return false }
        let output = RecordingSpeechOutput()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No external request") }, recognizer: capture, speechOutput: output)
        model.updateSpeechPreferences { $0.automaticMicrophoneLanguage = .zh }
        let turn = TranslationRecord(sourceLanguage: "日语", targetLanguage: "英语", sourceText: "はい", translatedText: "Yes")
        model.toggleSpeech(turn)
        model.sourceText = "未发送的草稿"
        XCTAssertTrue(model.microphoneMatchesTarget)
        model.toggleListening()
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertNil(model.captureLocale)
        XCTAssertTrue(capture.onDeviceOnlyRequests.isEmpty)
        XCTAssertEqual(model.speakingTurnID, turn.id)
        XCTAssertTrue(model.errorMessage?.contains("目标语言都是中文") == true)
        XCTAssertEqual(model.sourceText, "未发送的草稿")
        XCTAssertTrue(model.parkedDrafts.isEmpty)
        XCTAssertTrue(model.store.records.isEmpty)
        capture.authorize = { true }
        await startSpeech(model, capture: capture, reply: try XCTUnwrap(ReplyDirection(to: turn)))
        XCTAssertEqual(capture.lastLocale, Locale(identifier: "en-US"))
        capture.receive?(.final(" "))
        XCTAssertEqual(model.sourceText, "未发送的草稿")
        XCTAssertTrue(model.microphoneMatchesTarget)
        XCTAssertTrue(model.store.records.isEmpty)
    }

    @available(iOS 18, *)
    func testMatchingMicrophoneDoesNotChangeTypedAutomaticTranslation() throws {
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No cloud fallback") })
        model.updateConfiguration { $0.service = .system }
        model.updateSpeechPreferences { $0.automaticMicrophoneLanguage = .zh }
        model.sourceText = "Bonjour"
        XCTAssertTrue(model.microphoneMatchesTarget)
        model.translateNow()
        let request = try XCTUnwrap(model.deviceRequest)
        XCTAssertNil(request.pair.source)
        model.finishDeviceRequest(request, result: .success(.init("你好", sourceLanguage: .init(identifier: "fr"))))
        XCTAssertEqual(model.store.records.map(\.effectiveSourceLanguage), ["法语"])
        XCTAssertEqual(model.configuration.sourceLanguage, "自动识别")
    }

    @available(iOS 18, *)
    func testConfirmedDevicePreviewUsesItsLanguageForReplyButNeverChangesTheSavedInputMode() async throws {
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No cloud language lookup") }, recognizer: capture, previewInterval: .zero)
        model.updateConfiguration { $0.service = .system }
        model.updateSpeechPreferences { $0.automaticMicrophoneLanguage = .pt }
        await startSpeech(model, capture: capture)
        let preview = try await startDevicePreview("Bom dia", model: model, capture: capture)
        model.finishDeviceRequest(preview, result: .success(.init("早上好", sourceLanguage: .init(identifier: "pt-BR"))))
        XCTAssertTrue(model.turns.isEmpty)
        capture.receive?(.final("Bom dia"))
        XCTAssertNil(model.deviceRequest)
        let turn = try XCTUnwrap(model.turns.first)
        XCTAssertEqual(turn.effectiveSourceLanguage, "葡萄牙语")
        XCTAssertEqual(model.configuration.sourceLanguage, "自动识别")
        XCTAssertEqual(model.store.records, [turn])

        let reply = try XCTUnwrap(ReplyDirection(to: turn))
        await startSpeech(model, capture: capture, reply: reply)
        XCTAssertEqual(capture.lastLocale, Locale(identifier: "zh-CN"))
        capture.receive?(.final("早上好"))
        let request = try XCTUnwrap(model.deviceRequest)
        XCTAssertEqual(request.pair.target, Locale.Language(identifier: "pt"))
        model.finishDeviceRequest(request, result: .success(.init("Bom dia", sourceLanguage: .init(identifier: "zh-Hans"))))
        XCTAssertEqual(model.turns.map(\.targetLanguage), ["中文", "葡萄牙语"])
        XCTAssertEqual(model.turns.first?.sourceLanguage, "自动识别")
    }

    @available(iOS 18, *)
    func testDeviceReplyPreviewsInReverseWithoutUsingCloudOrSavingAGuess() async throws {
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("Unexpected cloud request") }, recognizer: capture, previewInterval: .zero)
        model.updateConfiguration { $0.service = .system }
        let turn = TranslationRecord(sourceLanguage: "中文", targetLanguage: "日语", sourceText: "早", translatedText: "おはよう")
        let reply = try XCTUnwrap(ReplyDirection(to: turn))
        await startSpeech(model, capture: capture, reply: reply)
        let preview = try await startDevicePreview("こんにちは", model: model, capture: capture)
        XCTAssertEqual(preview.pair.source, Locale.Language(identifier: "ja"))
        XCTAssertEqual(preview.pair.target, Locale.Language(identifier: "zh-Hans"))
        model.finishDeviceRequest(preview, result: .success(.init("你好")))
        XCTAssertEqual(model.previewText, "你好")
        capture.receive?(.final("ありがとう"))
        XCTAssertEqual(model.translatedText, "")
        XCTAssertTrue(model.turns.isEmpty)
        let final = try XCTUnwrap(model.deviceRequest)
        XCTAssertEqual(final.text, "ありがとう")
        model.finishDeviceRequest(final, result: .success(.init("谢谢")))
        XCTAssertEqual(model.turns.map(\.translatedText), ["谢谢"])
    }

    @available(iOS 18, *)
    func testLateDevicePreviewCannotReplaceFinalOrEarlierTurns() async throws {
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No cloud fallback") }, recognizer: capture, previewInterval: .zero)
        model.updateConfiguration { $0.service = .system; $0.sourceLanguage = "英语" }
        model.store.keepsHistory = false
        await startSpeech(model, capture: capture)
        let prefix = try await startDevicePreview("First", model: model, capture: capture)
        model.finishDeviceRequest(prefix, result: .success(.init("第一")))
        let preview = try await startDevicePreview("First sentence", model: model, capture: capture)
        capture.receive?(.final("First sentence today"))
        let final = try XCTUnwrap(model.deviceRequest)
        XCTAssertNotEqual(final.id, preview.id)
        model.finishDeviceRequest(preview, result: .success(.init("过期字幕")))
        XCTAssertTrue(model.previewText.isEmpty)
        XCTAssertEqual(model.translatedText, "第一")
        XCTAssertEqual(model.pendingCaptionExcerpt, "sentence today")
        XCTAssertTrue(model.turns.isEmpty)
        model.finishDeviceRequest(final, result: .success(.init("今天的第一句")))
        XCTAssertNil(model.pendingCaptionExcerpt)
        model.updateConfiguration { $0.targetLanguage = "日语" }
        model.sourceText = "Second sentence"
        model.translateNow()
        model.finishDeviceRequest(try XCTUnwrap(model.deviceRequest), result: .success(.init("二番目")))
        XCTAssertEqual(model.turns.map(\.translatedText), ["今天的第一句", "二番目"])
        XCTAssertEqual(model.turns.map(\.targetLanguage), ["中文", "日语"])
        XCTAssertTrue(model.store.records.isEmpty)
    }

    @available(iOS 18, *)
    func testExactFinalKeepsDeviceJobAndVisibleSubtitleUntilConfirmedResult() async throws {
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No cloud request") }, recognizer: capture, previewInterval: .zero)
        model.updateConfiguration { $0.service = .system }
        model.updateSpeechPreferences { $0.automaticMicrophoneLanguage = .en; $0.autoSpeak = true }
        await startSpeech(model, capture: capture)
        let prefix = try await startDevicePreview("Two", model: model, capture: capture)
        model.finishDeviceRequest(prefix, result: .success(.init("两")))
        let pending = try await startDevicePreview("Two tickets", model: model, capture: capture)
        var jobChanges: [UUID?] = []
        let observer = model.$activeDeviceRequest.dropFirst().sink { jobChanges.append($0?.id) }
        defer { observer.cancel() }
        model.toggleListening()
        XCTAssertEqual(capture.endedInputs, 1)
        XCTAssertEqual(model.pendingCaptionExcerpt, "tickets")
        capture.receive?(.final(pending.text))
        capture.receive?(.final(pending.text))
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertTrue(model.isTranslating)
        XCTAssertEqual(model.deviceRequest?.id, pending.id)
        XCTAssertNil(model.devicePreviewRequest)
        XCTAssertTrue(jobChanges.isEmpty)
        XCTAssertEqual(model.translatedText, "两")
        XCTAssertEqual(model.pendingCaptionExcerpt, "tickets")
        XCTAssertTrue(model.store.records.isEmpty)
        XCTAssertNil(model.speakingTurnID)

        model.updateScenePhase(.inactive)
        model.finishDeviceRequest(pending, result: .success(.init("两张票", sourceLanguage: .init(identifier: "en-US"))))
        model.finishDeviceRequest(pending, result: .success(.init("重复")))
        XCTAssertTrue(model.turns.isEmpty)
        model.updateScenePhase(.active)
        model.finishDeviceRequest(pending, result: .success(.init("迟到")))
        XCTAssertEqual(jobChanges, [nil])
        XCTAssertEqual(model.turns.map(\.translatedText), ["两张票"])
        XCTAssertNil(model.pendingCaptionExcerpt)
        XCTAssertEqual(model.turns.map(\.effectiveSourceLanguage), ["英语"])
        XCTAssertEqual(model.store.records, model.turns)
        XCTAssertNil(model.speakingTurnID)
        XCTAssertNil(model.playbackIssue)
    }

    @available(iOS 18, *)
    func testConfirmedPreviewMissingPackStartsOneDownloadEligibleLocalJobWhenActive() async throws {
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No cloud fallback") }, recognizer: capture, previewInterval: .zero)
        model.updateConfiguration { $0.service = .system }
        model.updateSpeechPreferences { $0.automaticMicrophoneLanguage = .en }
        await startSpeech(model, capture: capture)
        let pending = try await startDevicePreview("Two tickets", model: model, capture: capture)
        capture.receive?(.final(pending.text))
        model.updateScenePhase(.inactive)
        let missingPack: Error
        #if compiler(>=6.2)
        if #available(iOS 26, *) { missingPack = TranslationError.notInstalled } else { missingPack = DevicePreviewUnavailable.needsLanguagePack }
        #else
        missingPack = DevicePreviewUnavailable.needsLanguagePack
        #endif
        model.finishDeviceRequest(pending, result: .failure(missingPack))
        XCTAssertEqual(model.deviceRequest?.id, pending.id)
        model.updateScenePhase(.active)
        let final = try XCTUnwrap(model.deviceRequest)
        XCTAssertNotEqual(final.id, pending.id)
        XCTAssertFalse(final.requiresInstalledPack)
        XCTAssertNil(final.pair.source)
        XCTAssertEqual(final.text, pending.text)
        model.finishDeviceRequest(pending, result: .failure(DevicePreviewUnavailable.needsLanguagePack))
        XCTAssertEqual(model.deviceRequest?.id, final.id)
        XCTAssertTrue(model.store.records.isEmpty)
        model.finishDeviceRequest(final, result: .success(.init("两张票")))
        XCTAssertEqual(model.store.records.map(\.sourceText), [pending.text])
    }

    @available(iOS 18, *)
    func testCancelledConfirmedDeviceJobDoesNotStartAnotherTranslation() async throws {
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No cloud fallback") }, recognizer: capture, previewInterval: .zero)
        model.updateConfiguration { $0.service = .system; $0.sourceLanguage = "英语" }
        await startSpeech(model, capture: capture)
        let pending = try await startDevicePreview("Tomorrow", model: model, capture: capture)
        capture.receive?(.final(pending.text))
        model.finishDeviceRequest(pending, result: .failure(CocoaError(.userCancelled)))
        model.finishDeviceRequest(pending, result: .success(.init("迟到")))
        XCTAssertNil(model.activeDeviceRequest)
        XCTAssertFalse(model.isTranslating)
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        XCTAssertEqual(model.sourceText, pending.text)
        XCTAssertTrue(model.turns.isEmpty)
        XCTAssertTrue(model.store.records.isEmpty)
    }

    @available(iOS 18, *)
    func testBackgroundDuringConfirmedDevicePreviewDiscardsLateSuccessAndPackPrompt() async throws {
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No cloud fallback") }, recognizer: capture, previewInterval: .zero)
        model.updateConfiguration { $0.service = .system; $0.sourceLanguage = "英语" }
        await startSpeech(model, capture: capture)
        let pending = try await startDevicePreview("Two tickets", model: model, capture: capture)
        capture.receive?(.final(pending.text))
        model.updateScenePhase(.inactive)
        model.finishDeviceRequest(pending, result: .failure(DevicePreviewUnavailable.needsLanguagePack))
        model.updateScenePhase(.background)
        model.updateScenePhase(.active)
        XCTAssertNil(model.activeDeviceRequest)
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        XCTAssertEqual(model.sourceText, pending.text)
        model.translateNow()
        let retry = try XCTUnwrap(model.deviceRequest)
        model.finishDeviceRequest(pending, result: .success(.init("旧译文")))
        model.finishDeviceRequest(pending, result: .failure(DevicePreviewUnavailable.needsLanguagePack))
        XCTAssertEqual(model.deviceRequest?.id, retry.id)
        XCTAssertTrue(model.store.records.isEmpty)
        model.finishDeviceRequest(retry, result: .success(.init("两张票")))
        XCTAssertEqual(model.turns.map(\.translatedText), ["两张票"])
    }

    func testUnpluggingAfterStopStillWaitsForFinalWordsAndSavesOnceWithoutSpeaking() async {
        let started = expectation(description: "Final translation requested")
        started.assertForOverFulfill = true
        let saved = expectation(description: "Final translation saved")
        let api = SuspendedTranslationAPI { started.fulfill() }
        let capture = ScriptedSpeechCapture()
        let output = RecordingSpeechOutput()
        let model = makeModel(api: api, recognizer: capture, speechOutput: output)
        model.updateSpeechPreferences { $0.autoSpeak = true }
        let observation = model.store.$records.dropFirst()
            .first(where: { !$0.isEmpty })
            .sink { _ in saved.fulfill() }
        await startSpeech(model, capture: capture)
        capture.receive?(.partial("Hello"))
        XCTAssertEqual(model.sourceText, "Hello")
        model.toggleListening()
        XCTAssertEqual(capture.endedInputs, 1)
        capture.inputPortIDs = []
        model.audioRouteChanged(.oldDeviceUnavailable)
        XCTAssertEqual(model.speechPhase, .finishing)
        XCTAssertEqual(capture.cancelledCaptures, 0)
        capture.receive?(.partial("Hello wor"))
        XCTAssertEqual(model.sourceText, "Hello wor")
        XCTAssertTrue(api.requestedTexts.isEmpty)
        model.translateNow()
        XCTAssertFalse(model.isTranslating)
        capture.receive?(.final("Hello world"))
        capture.receive?(.final("Duplicate"))
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(api.requestedTexts, ["Hello world"])
        XCTAssertEqual(model.sourceText, "Hello world")
        XCTAssertEqual(model.store.records.count, 0)

        api.finish()
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(model.translatedText, "late translation")
        XCTAssertEqual(model.store.records.count, 1)
        XCTAssertEqual(model.store.records.first?.sourceText, "Hello world")
        XCTAssertTrue(output.spoken.isEmpty)
        XCTAssertEqual(capture.endedInputs, 1)
        withExtendedLifetime(observation) {}
    }

    func testConfirmedUtteranceRequestsTranslationOfFinalText() async {
        let started = expectation(description: "Confirmed utterance translation requested")
        let api = SuspendedTranslationAPI { started.fulfill() }
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: api, recognizer: capture)
        await startSpeech(model, capture: capture)
        capture.receive?(.final("Hello"))
        await fulfillment(of: [started], timeout: 2)

        XCTAssertEqual(model.sourceText, "Hello")
        XCTAssertTrue(model.isTranslating)
        api.finish()
    }

    func testBackgroundRejectsLatePartialAndFinalWithoutSaving() async {
        let started = expectation(description: "Translation requested")
        let api = SuspendedTranslationAPI { started.fulfill() }
        var model: TranslationViewModel? = makeModel(api: api)
        model?.sourceText = "Hello"
        model?.translateNow()
        await fulfillment(of: [started], timeout: 2)

        model?.suspend()
        api.partial?("late translation")
        XCTAssertEqual(model?.translatedText, "")
        XCTAssertEqual(model?.isTranslating, false)
        XCTAssertEqual(model?.speechPhase, .idle)
        await assertCancelledRequestCannotPublishFinalResult(api: api, model: &model)
    }

    func testMediaResetKeepsRecognizedDraftAndOldCallbacksCannotEnterNextRecording() async {
        let preview = expectation(description: "Started first caption")
        let capture = ScriptedSpeechCapture()
        let api = SuspendedTranslationAPI { preview.fulfill() }
        let output = RecordingSpeechOutput()
        let model = makeModel(api: api, recognizer: capture, previewInterval: .zero, speechOutput: output)
        model.sourceText = "Typed before recording"
        await startSpeech(model, capture: capture, previewEndpoint: model.configuration.endpointURL)
        let oldRecognition = capture.receive
        oldRecognition?(.partial("Two tickets"))
        await fulfillment(of: [preview], timeout: 2)
        let oldCaption = api.partial
        oldCaption?("两张票")
        XCTAssertEqual(model.previewText, "两张票")

        model.mediaServicesWereReset()
        XCTAssertEqual(capture.discardedInputs, 1)
        XCTAssertEqual(output.discardedPlayers, 1)
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertEqual(model.turnRecovery, .reviewSource)
        XCTAssertEqual(model.sourceText, "Two tickets")
        XCTAssertEqual(model.parkedDrafts.map(\.text), ["Typed before recording"])
        XCTAssertTrue(model.previewText.isEmpty && model.turns.isEmpty && output.spoken.isEmpty)
        XCTAssertEqual(capture.onDeviceOnlyRequests.count, 1)

        await startSpeech(model, capture: capture)
        oldRecognition?(.final("Two tickets for yesterday"))
        oldCaption?("迟到的字幕")
        api.finish("旧译文")
        XCTAssertEqual(model.speechPhase, .listening)
        XCTAssertEqual(model.sourceText, "Two tickets")
        XCTAssertTrue(model.previewText.isEmpty)
        let next = expectation(description: "New microphone produced its own confirmed text")
        api.onRequest = { next.fulfill() }
        capture.receive?(.final("Thank you"))
        await fulfillment(of: [next], timeout: 2)
        let saved = expectation(description: "Only the new recording saved")
        let record = model.store.$records.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        defer { record.cancel() }
        api.finish("谢谢")
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(model.turns.map(\.sourceText), ["Thank you"])
        XCTAssertEqual(model.parkedDrafts.map(\.text), ["Typed before recording", "Two tickets"])
        XCTAssertEqual(api.requestedTexts, ["Two tickets", "Thank you"])
        XCTAssertTrue(output.spoken.isEmpty)
    }

    func testMediaResetDoesNotCancelTextTranslationOrAutomaticallySpeakItsResult() async throws {
        let requested = expectation(description: "Text request before audio reset")
        let api = SuspendedTranslationAPI { requested.fulfill() }
        let capture = ScriptedSpeechCapture()
        let output = RecordingSpeechOutput()
        let model = makeModel(api: api, recognizer: capture, speechOutput: output)
        model.updateSpeechPreferences { $0.autoSpeak = true }
        model.sourceText = "Next train"
        model.translateNow()
        await fulfillment(of: [requested], timeout: 2)
        model.mediaServicesWereReset()
        XCTAssertTrue(model.isTranslating)
        XCTAssertNil(model.playbackIssue)
        let saved = expectation(description: "Accepted text result without restarting audio")
        let record = model.store.$records.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        defer { record.cancel() }
        api.finish("下一班车")
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(api.requestedTexts, ["Next train"])
        XCTAssertTrue(capture.onDeviceOnlyRequests.isEmpty && output.spoken.isEmpty)
        model.toggleSpeech(try XCTUnwrap(model.turns.first))
        XCTAssertEqual(output.spoken.map(\.speechString), ["下一班车"])
    }

    func testSuspendingWhileListeningStopsCaptureAndRejectsLateFinal() async {
        let capture = ScriptedSpeechCapture()
        let api = SuspendedTranslationAPI { XCTFail("Inactive capture must not translate") }
        let model = makeModel(api: api, recognizer: capture)
        await startSpeech(model, capture: capture)
        capture.receive?(.partial("Hello"))
        let lateCallback = capture.receive

        model.suspend()
        lateCallback?(.final("Hello world"))

        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertEqual(model.sourceText, "Hello")
        XCTAssertFalse(model.isTranslating)
        XCTAssertEqual(capture.cancelledCaptures, 1)
        XCTAssertTrue(model.store.records.isEmpty)
        XCTAssertTrue(api.requestedTexts.isEmpty)
    }

    func testFinalizationWindowExtendsOnlyForChangedTextAndNeverBeyondSixSeconds() {
        let start = ContinuousClock().now
        var window = SpeechFinalizationWindow(start: start, quietPeriod: .seconds(2), lastTranscript: "Meet at four")
        XCTAssertFalse(window.notePartial(" Meet at four\n", at: start.advanced(by: .seconds(1))))
        XCTAssertFalse(window.notePartial("  ", at: start.advanced(by: .seconds(1))))
        XCTAssertEqual(window.deadline, start.advanced(by: .seconds(2)))
        for (offset, revision) in ["Meet at five", "Meet at five by", "Meet at five by the", "Meet at five by the gate"].enumerated() {
            let time = start.advanced(by: .seconds(offset + 1))
            XCTAssertTrue(window.notePartial(revision, at: time))
            XCTAssertEqual(window.deadline, time.advanced(by: .seconds(2)))
        }
        XCTAssertFalse(window.notePartial("Meet at five by the east gate", at: start.advanced(by: .seconds(5))))
        XCTAssertEqual(window.deadline, start.advanced(by: .seconds(6)))
        var expired = SpeechFinalizationWindow(start: start, quietPeriod: .seconds(2), lastTranscript: nil)
        XCTAssertFalse(expired.notePartial("Too late", at: start.advanced(by: .seconds(2))))
        XCTAssertEqual(expired.deadline, start.advanced(by: .seconds(2)))
    }

    func testFinalizationTimeoutTranslatesLastVisiblePartialWithNotice() async {
        let capture = ScriptedSpeechCapture()
        let requested = expectation(description: "Unconfirmed last partial sent after finalization timeout")
        let api = SuspendedTranslationAPI { requested.fulfill() }
        let model = makeModel(api: api, recognizer: capture, finalResultTimeout: .zero)
        await startSpeech(model, capture: capture)
        capture.receive?(.partial("Hello"))
        let timedOut = expectation(description: "Timeout notice shown while translating unconfirmed partial")
        let observer = model.$noticeMessage.compactMap { $0 }.first().sink { _ in timedOut.fulfill() }
        model.toggleListening()
        model.audioRouteChanged(.oldDeviceUnavailable)
        XCTAssertEqual(model.speechPhase, .finishing)
        await fulfillment(of: [requested, timedOut], timeout: 2)
        capture.receive?(.final("Too late"))
        XCTAssertNil(model.turnRecovery)
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertEqual(model.sourceText, "Hello")
        XCTAssertEqual(model.noticeMessage, TranslationViewModel.unconfirmedTranscriptNotice)
        XCTAssertTrue(model.isTranslating)
        let saved = expectation(description: "Fallback translation completes")
        let savedObserver = model.$turns.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        api.finish("你好")
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(model.turns.map(\.sourceText), ["Hello"])
        XCTAssertEqual(model.turns.map(\.translatedText), ["你好"])
        XCTAssertEqual(model.noticeMessage, TranslationViewModel.unconfirmedTranscriptNotice)
        XCTAssertEqual(api.requestedTexts, ["Hello"])
        withExtendedLifetime((observer, savedObserver)) {}
    }

    func testLateFinalStillTranslatesConfirmedTranscriptInsteadOfPartial() async {
        let capture = ScriptedSpeechCapture()
        let requested = expectation(description: "Late final transcript translated")
        let api = SuspendedTranslationAPI { requested.fulfill() }
        let model = makeModel(api: api, recognizer: capture, finalResultTimeout: .zero)
        await startSpeech(model, capture: capture)
        capture.receive?(.partial("Keep this draft"))
        model.toggleListening()
        capture.receive?(.final("Arrived after deadline"))
        await fulfillment(of: [requested], timeout: 2)
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertEqual(model.sourceText, "Arrived after deadline")
        XCTAssertNil(model.turnRecovery)
        XCTAssertNil(model.noticeMessage)
        XCTAssertTrue(model.isTranslating)
        XCTAssertEqual(api.requestedTexts, ["Arrived after deadline"])
        let saved = expectation(description: "Late final turn completes")
        let savedObserver = model.$turns.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        api.finish("稍晚到达")
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(model.turns.map(\.sourceText), ["Arrived after deadline"])
        XCTAssertEqual(model.store.records.map(\.translatedText), ["稍晚到达"])
        withExtendedLifetime(savedObserver) {}
    }

    func testSilenceDoesNotTranslateOrEraseExistingTypedDraft() async {
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("Unexpected request") }, recognizer: capture)
        model.sourceText = "Typed draft"
        await startSpeech(model, capture: capture)
        model.toggleListening()
        capture.receive?(.partial(" "))
        capture.receive?(.final(""))
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertEqual(model.sourceText, "Typed draft")
        XCTAssertNotNil(model.speechInputFallback)
        XCTAssertFalse(model.isTranslating)
    }

    func testInvisibleSpeechEventsPreserveTheDraftAndLastReadableTranscript() async {
        let capture = ScriptedSpeechCapture()
        let api = SuspendedTranslationAPI { XCTFail("Empty speech must not trigger a request") }
        let model = makeModel(api: api, recognizer: capture)
        let formatting = "\u{2067}\u{200d}\u{2069}"
        model.sourceText = "Typed draft"
        await startSpeech(model, capture: capture)
        capture.receive?(.partial(formatting))
        capture.receive?(.final(formatting))
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertEqual(model.sourceText, "Typed draft")
        XCTAssertTrue(model.parkedDrafts.isEmpty)
        XCTAssertNotNil(model.speechInputFallback)

        await startSpeech(model, capture: capture)
        capture.receive?(.partial("Two tickets"))
        capture.receive?(.interrupted(lastTranscript: formatting))
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertEqual(model.sourceText, "Two tickets")
        XCTAssertEqual(model.turnRecovery, .reviewSource)
        XCTAssertEqual(model.parkedDrafts.map(\.text), ["Typed draft"])
        XCTAssertTrue(model.store.records.isEmpty && model.turns.isEmpty && api.requestedTexts.isEmpty)
    }

    func testMicrophoneTapSignalsReadyOnceForRealFramesEvenIfSilent() async throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 128))
        let time = AVAudioTime(sampleTime: 0, atRate: 16_000)
        let request = SFSpeechAudioBufferRecognitionRequest()
        defer { request.endAudio() }
        var events: [SpeechCaptureEvent] = []
        let tap = SpeechRecognizer.audioTap(for: request) { events.append($0) }
        buffer.frameLength = 0
        tap(buffer, time)
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        XCTAssertTrue(events.isEmpty)
        buffer.frameLength = 128
        let samples = try XCTUnwrap(buffer.floatChannelData?[0])
        samples.update(repeating: 0, count: Int(buffer.frameLength))
        tap(buffer, time)
        tap(buffer, AVAudioTime(sampleTime: 128, atRate: 16_000))
        await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
        XCTAssertEqual(events, [.audioReady])
    }

    func testMissingAudioNeverSignalsReadyOrConsumesTheReplyDraft() async throws {
        let capture = ScriptedSpeechCapture()
        capture.sendsAudioReady = false
        let api = SuspendedTranslationAPI { XCTFail("No audio must not send text") }
        let model = makeModel(api: api, recognizer: capture, audioReadyTimeout: .zero)
        model.sourceText = "Unsent draft"
        let original = model.configuration
        let reply = try XCTUnwrap(ReplyDirection(to: TranslationRecord(sourceLanguage: "英语", targetLanguage: "日语", sourceText: "Yes", translatedText: "はい")))
        var phases: [SpeechInputPhase] = []
        let states = model.$speechPhase.sink { phases.append($0) }
        let closed = expectation(description: "Input never delivered a buffer")
        let fallback = model.$speechInputFallback.compactMap { $0 }.first().sink { _ in closed.fulfill() }
        defer { states.cancel(); fallback.cancel() }
        model.toggleListening(reply: reply)
        await fulfillment(of: [closed], timeout: 2)
        capture.receive?(.audioReady)
        capture.receive?(.final("Too late"))
        XCTAssertTrue(phases.contains(.awaitingAudio))
        XCTAssertFalse(phases.contains(.listening))
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertEqual(capture.cancelledCaptures, 1)
        XCTAssertEqual(capture.endedInputs, 0)
        XCTAssertEqual(model.speechInputFallback?.reply, reply)
        XCTAssertTrue(model.speechInputFallback?.message.contains("没有传入音频") == true)
        XCTAssertEqual(model.configuration, original)
        XCTAssertEqual(model.sourceText, "Unsent draft")
        XCTAssertTrue(model.parkedDrafts.isEmpty && model.turns.isEmpty && api.requestedTexts.isEmpty)
    }

    func testOldInputCannotSignalReadyForNewCaptureAndEarlyWordIsRetained() async throws {
        let capture = ScriptedSpeechCapture()
        capture.sendsAudioReady = false
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No translation before submit") }, recognizer: capture)
        let first = expectation(description: "First engine started")
        capture.onStart = { first.fulfill() }
        model.toggleListening()
        await fulfillment(of: [first], timeout: 2)
        let retired = try XCTUnwrap(capture.receive)
        XCTAssertEqual(model.speechPhase, .awaitingAudio)
        model.toggleListening()
        XCTAssertEqual(capture.cancelledCaptures, 1)

        let second = expectation(description: "Next engine started")
        capture.onStart = { second.fulfill() }
        model.toggleListening()
        await fulfillment(of: [second], timeout: 2)
        retired(.audioReady)
        retired(.partial("Wrong session"))
        capture.receive?(.partial(" "))
        XCTAssertEqual(model.speechPhase, .awaitingAudio)
        XCTAssertTrue(model.sourceText.isEmpty)
        capture.receive?(.partial("Two"))
        capture.receive?(.audioReady)
        XCTAssertEqual(model.speechPhase, .listening)
        XCTAssertEqual(model.sourceText, "Two")
        XCTAssertTrue(model.receivedPartial)
        model.suspend()
    }

    func testEventsArrivingWhileCaptureStartsAreHeldInOrderThenPassThrough() {
        let startup = SpeechStartupBuffer()
        XCTAssertTrue(startup.hold(.audioReady))
        XCTAssertTrue(startup.hold(.partial("One")))
        XCTAssertEqual(startup.release(), [.audioReady, .partial("One")])
        XCTAssertFalse(startup.hold(.final("One")))
        XCTAssertTrue(startup.release().isEmpty)
    }

    func testSilentReplyTimesOutWithoutSendingDraftOrChangingItsDirection() async throws {
        let capture = ScriptedSpeechCapture()
        let api = SuspendedTranslationAPI { XCTFail("Silence must not send the existing draft") }
        let output = RecordingSpeechOutput()
        let model = makeModel(api: api, recognizer: capture, firstTextTimeout: .zero, finalResultTimeout: .zero, speechOutput: output)
        model.sourceText = "Unsent draft"
        let original = model.configuration
        let reply = try XCTUnwrap(ReplyDirection(to: TranslationRecord(sourceLanguage: "英语", targetLanguage: "日语", sourceText: "Yes", translatedText: "はい")))
        let closed = expectation(description: "Silent microphone released and reply choices shown")
        let observer = model.$speechInputFallback.compactMap { $0 }.first().sink { _ in closed.fulfill() }
        defer { observer.cancel() }
        capture.onStart = { [weak capture] in capture?.receive?(.partial(" \n")) }
        _ = model.selectProviderSpeechMode(.live, for: try XCTUnwrap(model.configuration.endpointURL))
        model.toggleListening(reply: reply)
        await fulfillment(of: [closed], timeout: 2)
        capture.receive?(.final("Late result"))
        XCTAssertEqual(capture.endedInputs, 1)
        XCTAssertEqual(capture.cancelledCaptures, 1)
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertEqual(model.speechInputFallback?.reply, reply)
        XCTAssertEqual(model.configuration, original)
        XCTAssertEqual(model.sourceText, "Unsent draft")
        XCTAssertTrue(model.parkedDrafts.isEmpty && model.turns.isEmpty && model.store.records.isEmpty)
        XCTAssertTrue(api.requestedTexts.isEmpty && output.spoken.isEmpty)
    }

    func testFirstTextTimeoutStillAcceptsConfirmedWordsAfterClosingMicrophone() async {
        let capture = ScriptedSpeechCapture()
        let requested = expectation(description: "Translate the final words from the recognizer")
        let api = SuspendedTranslationAPI { requested.fulfill() }
        let model = makeModel(api: api, recognizer: capture, firstTextTimeout: .zero)
        let stopped = expectation(description: "Microphone closed before confirming final words")
        let observer = model.$speechPhase.first(where: { $0 == .finishing }).sink { _ in stopped.fulfill() }
        defer { observer.cancel() }
        model.toggleListening()
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertEqual(capture.endedInputs, 1)
        capture.receive?(.final("Two tickets"))
        await fulfillment(of: [requested], timeout: 2)
        XCTAssertEqual(api.requestedTexts, ["Two tickets"])
        XCTAssertNil(model.speechInputFallback)
        api.finish("两张票")
    }

    func testFirstNonemptyPartialDisarmsSilenceTimeoutForRestOfTurn() async {
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("Final-only mode must not send a pause") }, recognizer: capture, firstTextTimeout: .milliseconds(300))
        let stopped = expectation(description: "An active sentence is not limited by the first-word timer")
        stopped.isInverted = true
        let observer = model.$speechPhase.first(where: { $0 == .finishing }).sink { _ in stopped.fulfill() }
        defer { observer.cancel() }
        await startSpeech(model, capture: capture)
        capture.receive?(.partial("Two tickets"))
        await fulfillment(of: [stopped], timeout: 0.6)
        XCTAssertEqual(model.speechPhase, .listening)
        XCTAssertEqual(capture.endedInputs, 0)
        capture.receive?(.partial("Two tickets for tomorrow"))
        XCTAssertEqual(model.sourceText, "Two tickets for tomorrow")
        model.suspend()
    }

    func testCancellingAndSuspendingDuringFinalizationRejectsStaleCallbacks() async {
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("Unexpected request") }, recognizer: capture)
        await startSpeech(model, capture: capture)
        capture.receive?(.partial("First"))
        model.toggleListening()
        let cancelled = capture.receive
        model.toggleListening()
        XCTAssertEqual(model.speechPhase, .idle)
        await startSpeech(model, capture: capture)
        cancelled?(.final("Stale first final"))
        XCTAssertEqual(model.speechPhase, .listening)
        capture.receive?(.partial("Second"))
        model.toggleListening()
        model.suspend()
        capture.receive?(.partial("Late partial"))
        capture.receive?(.final("Late final"))
        XCTAssertEqual(model.sourceText, "Second")
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertFalse(model.isTranslating)
        XCTAssertTrue(model.store.records.isEmpty)
    }

    func testRecognitionInterruptionKeepsPartialForManualTranslation() async {
        let capture = ScriptedSpeechCapture()
        let started = expectation(description: "Manual translation requested")
        let api = SuspendedTranslationAPI { started.fulfill() }
        let model = makeModel(api: api, recognizer: capture)
        await startSpeech(model, capture: capture)
        capture.receive?(.partial("Original"))
        capture.receive?(.interrupted(lastTranscript: nil))
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertEqual(model.turnRecovery, .reviewSource)
        XCTAssertEqual(model.sourceText, "Original")
        XCTAssertNotNil(model.noticeMessage)
        XCTAssertFalse(model.isTranslating)
        model.sourceText = "Corrected"
        XCTAssertNil(model.turnRecovery)
        model.translateNow()
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(api.requestedTexts, ["Corrected"])
        api.finish()
    }

    func testCaptureSourceLabelRequiresOneIdentifiableInput() {
        for (port, expected): (AVAudioSession.Port, String) in [(.builtInMic, "iPhone 麦克风"), (.bluetoothHFP, "蓝牙麦克风"), (.headsetMic, "有线耳机麦克风"), (.usbAudio, "USB 音频输入")] {
            XCTAssertEqual(CaptureInputRoute([("private-id", port)]).sourceLabel, expected)
        }
        XCTAssertNil(CaptureInputRoute([]).sourceLabel)
        XCTAssertNil(CaptureInputRoute([("", .builtInMic)]).sourceLabel)
        XCTAssertNil(CaptureInputRoute([("output", .bluetoothA2DP)]).sourceLabel)
        let mixed = CaptureInputRoute([("one", .builtInMic), ("two", .usbAudio)])
        XCTAssertEqual(mixed.portIDs, ["one", "two"])
        XCTAssertNil(mixed.sourceLabel)
    }

    func testRecordingIgnoresOutputOnlyChangesButStopsWhenInputIsReplaced() async {
        let capture = ScriptedSpeechCapture()
        capture.inputType = .bluetoothHFP
        let api = SuspendedTranslationAPI { XCTFail("An interrupted draft must not be sent") }
        let model = makeModel(api: api, recognizer: capture)
        await startSpeech(model, capture: capture)
        capture.receive?(.partial("Two tickets"))
        model.audioRouteChanged(.categoryChange)
        model.audioRouteChanged(.newDeviceAvailable)
        model.audioRouteChanged(.oldDeviceUnavailable)
        XCTAssertEqual(model.speechPhase, .listening)
        XCTAssertEqual(model.captureSourceLabel, "蓝牙麦克风")
        XCTAssertEqual(capture.cancelledCaptures, 0)
        capture.inputPortIDs = ["replacement-mic"]
        model.audioRouteChanged(.routeConfigurationChange)
        capture.receive?(.final("A stale final"))
        XCTAssertEqual(capture.cancelledCaptures, 1)
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertNil(model.captureSourceLabel)
        XCTAssertEqual(model.turnRecovery, .reviewSource)
        XCTAssertEqual(model.sourceText, "Two tickets")
        XCTAssertTrue(model.noticeMessage?.contains("收音设备") == true)
        XCTAssertTrue(model.store.records.isEmpty)
        XCTAssertTrue(api.requestedTexts.isEmpty)

        capture.inputType = .builtInMic
        await startSpeech(model, capture: capture)
        model.audioRouteChanged(.newDeviceAvailable)
        XCTAssertEqual(model.captureSourceLabel, "iPhone 麦克风")
        model.toggleListening()
        XCTAssertEqual(model.speechPhase, .finishing)
        XCTAssertNil(model.captureSourceLabel)
        model.suspend()
    }

    func testInputChangeBeforeRouteNotificationCannotCommitOrFinishOnAnotherMicrophone() async {
        let capture = ScriptedSpeechCapture()
        let api = SuspendedTranslationAPI { XCTFail("Do not send words from the replacement input") }
        let model = makeModel(api: api, recognizer: capture)
        await startSpeech(model, capture: capture)
        capture.receive?(.partial("First draft"))
        let oldCallbacks = capture.receive
        capture.inputPortIDs = ["replacement-mic"]
        oldCallbacks?(.final("Wrong microphone"))
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertEqual(model.sourceText, "First draft")
        XCTAssertEqual(model.turnRecovery, .reviewSource)

        await startSpeech(model, capture: capture)
        capture.receive?(.partial("New draft"))
        oldCallbacks?(.partial("Late words"))
        XCTAssertEqual(model.sourceText, "New draft")
        capture.inputPortIDs = []
        model.toggleListening()
        capture.receive?(.final("Mixed sources"))
        XCTAssertEqual(capture.endedInputs, 0)
        XCTAssertEqual(capture.cancelledCaptures, 2)
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertEqual(model.sourceText, "New draft")
        XCTAssertEqual(model.turnRecovery, .reviewSource)
        XCTAssertTrue(model.store.records.isEmpty)
        XCTAssertTrue(api.requestedTexts.isEmpty)
    }

    func testMicrophoneReplacedDuringStartupStopsBeforeFirstWord() async {
        let capture = ScriptedSpeechCapture()
        capture.onStart = {
            capture.inputPortIDs = ["other-mic"]
            capture.receive?(.partial("Not from the selected microphone"))
        }
        defer { capture.onStart = nil }
        let api = SuspendedTranslationAPI { XCTFail("Do not send from another microphone") }
        let model = makeModel(api: api, recognizer: capture)
        let stopped = expectation(description: "Startup input no longer available")
        let observer = model.$noticeMessage.compactMap { $0 }.first().sink { _ in stopped.fulfill() }
        defer { observer.cancel() }
        model.toggleListening()
        await fulfillment(of: [stopped], timeout: 2)
        capture.receive?(.final("Unexpected words"))
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertEqual(capture.cancelledCaptures, 1)
        XCTAssertTrue(model.sourceText.isEmpty)
        XCTAssertTrue(model.store.records.isEmpty)
        XCTAssertTrue(api.requestedTexts.isEmpty)
    }

    func testUnverifiableDisconnectBeforeFirstWordLeavesTypedDraftAlone() async {
        let capture = ScriptedSpeechCapture()
        capture.inputPortIDs = []
        let api = SuspendedTranslationAPI { XCTFail("An empty recording must not send a typed draft") }
        let model = makeModel(api: api, recognizer: capture)
        model.sourceText = "Unsent text"
        await startSpeech(model, capture: capture)
        model.audioRouteChanged(.oldDeviceUnavailable)
        capture.receive?(.final("Late words"))
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertEqual(model.sourceText, "Unsent text")
        XCTAssertNil(model.turnRecovery)
        XCTAssertTrue(model.parkedDrafts.isEmpty)
        XCTAssertTrue(model.store.records.isEmpty)
        XCTAssertTrue(api.requestedTexts.isEmpty)
    }

    func testSpeechCallbackOnlyTreatsSuccessfulFinalAsConfirmed() {
        XCTAssertNil(SpeechCaptureEvent(transcript: nil, isFinal: false, failed: false))
        XCTAssertEqual(SpeechCaptureEvent(transcript: nil, isFinal: false, failed: true), .interrupted(lastTranscript: nil))
        XCTAssertEqual(SpeechCaptureEvent(transcript: "word", isFinal: false, failed: false), .partial("word"))
        XCTAssertEqual(SpeechCaptureEvent(transcript: "word", isFinal: true, failed: false), .final("word"))
        for isFinal in [false, true] {
            XCTAssertEqual(SpeechCaptureEvent(transcript: "word", isFinal: isFinal, failed: true), .interrupted(lastTranscript: "word"))
        }
    }

    func testErrorWithLastWordsKeepsFullDraftAndRejectsLatePreviewAndFinal() async throws {
        let capture = ScriptedSpeechCapture()
        let preview = expectation(description: "First partial requested")
        let api = SuspendedTranslationAPI { preview.fulfill() }
        var model: TranslationViewModel? = makeModel(api: api, recognizer: capture, previewInterval: .zero)
        await startSpeech(try XCTUnwrap(model), capture: capture, previewEndpoint: model?.configuration.endpointURL)
        capture.receive?(.partial("Meet at four"))
        await fulfillment(of: [preview], timeout: 2)
        model?.toggleListening()
        capture.receive?(.interrupted(lastTranscript: "Meet at five by the east gate"))
        api.partial?("stale preview")
        capture.receive?(.final("stale final"))
        XCTAssertEqual(model?.speechPhase, .idle)
        XCTAssertEqual(model?.sourceText, "Meet at five by the east gate")
        XCTAssertEqual(model?.turnRecovery, .reviewSource)
        XCTAssertEqual(model?.previewText, "")
        XCTAssertTrue(model?.turns.isEmpty == true)
        XCTAssertEqual(api.requestedTexts, ["Meet at four"])
        await assertCancelledRequestCannotPublishFinalResult(api: api, model: &model)
    }

    func testOnlyTranscriptArrivingWithErrorKeepsReplyDirectionButNeverSends() async throws {
        let capture = ScriptedSpeechCapture()
        let api = SuspendedTranslationAPI { XCTFail("Unconfirmed words must not be sent") }
        let model = makeModel(api: api, recognizer: capture, previewInterval: .zero)
        let previous = TranslationRecord(sourceLanguage: "日语", targetLanguage: "英语", sourceText: "はい", translatedText: "Yes")
        await startSpeech(model, capture: capture, previewEndpoint: model.configuration.endpointURL, reply: try XCTUnwrap(ReplyDirection(to: previous)))
        capture.receive?(.interrupted(lastTranscript: "Wait a moment"))
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertEqual(model.configuration.sourceLanguage, "英语")
        XCTAssertEqual(model.configuration.targetLanguage, "日语")
        XCTAssertEqual(model.sourceText, "Wait a moment")
        XCTAssertEqual(model.turnRecovery, .reviewSource)
        XCTAssertNil(model.speechInputFallback)
        XCTAssertTrue(api.requestedTexts.isEmpty)
        XCTAssertTrue(model.store.records.isEmpty)
    }

    func testSavingKeyRejectsOldCredentialResults() async throws {
        let started = expectation(description: "Translation requested")
        let api = SuspendedTranslationAPI { started.fulfill() }
        let service = "com.mural.tests.\(UUID().uuidString)"
        var model: TranslationViewModel? = makeModel(api: api, credentialService: service)
        try model?.saveTranslationKey("old-key-fixture")
        model?.sourceText = "Hello"
        model?.translateNow()
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(api.apiKey, "old-key-fixture")
        api.partial?("old partial")

        try model?.saveTranslationKey("new-key-fixture")
        api.partial?("late translation")
        XCTAssertEqual(TranslationKeychain.providerAccess(for: model?.configuration.endpointURL, service: service).key, "new-key-fixture")
        XCTAssertEqual(model?.translatedText, "")
        XCTAssertEqual(model?.sourceText, "Hello")
        XCTAssertEqual(model?.isTranslating, false)
        await assertCancelledRequestCannotPublishFinalResult(api: api, model: &model)
    }

    func testDeletingKeyRejectsOldCredentialResults() async throws {
        let started = expectation(description: "Translation requested")
        let api = SuspendedTranslationAPI { started.fulfill() }
        let service = "com.mural.tests.\(UUID().uuidString)"
        var model: TranslationViewModel? = makeModel(api: api, credentialService: service)
        try model?.saveTranslationKey("old-key-fixture")
        model?.sourceText = "Hello"
        model?.translateNow()
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(api.apiKey, "old-key-fixture")
        api.partial?("old partial")

        try model?.removeTranslationKey()
        api.partial?("late translation")
        XCTAssertNil(TranslationKeychain.read(service: service))
        XCTAssertEqual(model?.translatedText, "")
        XCTAssertEqual(model?.sourceText, "Hello")
        XCTAssertEqual(model?.isTranslating, false)
        await assertCancelledRequestCannotPublishFinalResult(api: api, model: &model)
    }

    func testUncancelledFinalResultIsDisplayedAndSaved() async throws {
        let started = expectation(description: "Translation requested")
        let saved = expectation(description: "Completed translation saved")
        let api = SuspendedTranslationAPI { started.fulfill() }
        let model = makeModel(api: api)
        let observation = model.store.$records.dropFirst()
            .first(where: { !$0.isEmpty })
            .sink { _ in saved.fulfill() }
        try model.saveTranslationKey("current-key-fixture")
        model.sourceText = "Hello"
        model.translateNow()
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(api.apiKey, "current-key-fixture")

        api.finish()
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(model.translatedText, "late translation")
        XCTAssertFalse(model.isTranslating)
        XCTAssertEqual(model.store.records.count, 1)
        XCTAssertEqual(model.store.records.first?.sourceText, "Hello")
        XCTAssertEqual(model.store.records.first?.translatedText, "late translation")
        withExtendedLifetime(observation) {}
    }

    func testRepeatedSuccessfulTranslationsAreSavedAsSeparateHistoryRecords() async throws {
        let firstRequest = expectation(description: "First translation requested")
        let api = SuspendedTranslationAPI { firstRequest.fulfill() }
        let model = makeModel(api: api)
        let firstSave = expectation(description: "First completion saved")
        let firstObservation = model.store.$records.first(where: { $0.count == 1 }).sink { _ in firstSave.fulfill() }
        try model.saveTranslationKey("current-key-fixture")
        model.sourceText = "Good morning"
        model.translateNow()
        await fulfillment(of: [firstRequest], timeout: 2)
        api.finish("早上好")
        await fulfillment(of: [firstSave], timeout: 2)

        let secondRequest = expectation(description: "Repeated translation requested")
        let secondSave = expectation(description: "Repeated completion saved")
        let secondObservation = model.store.$records.first(where: { $0.count == 2 }).sink { _ in secondSave.fulfill() }
        api.onRequest = { secondRequest.fulfill() }
        model.translateNow()
        await fulfillment(of: [secondRequest], timeout: 2)
        api.finish("早安")
        await fulfillment(of: [secondSave], timeout: 2)

        XCTAssertEqual(model.store.records.map(\.sourceText), ["Good morning", "Good morning"])
        XCTAssertEqual(model.store.records.map(\.translatedText), ["早安", "早上好"])
        XCTAssertNotEqual(model.store.records[0].id, model.store.records[1].id)
        withExtendedLifetime((firstObservation, secondObservation)) {}
    }

    func testPermissionDialogWaitsForActiveSceneAndStartsCaptureOnce() async {
        let capture = ScriptedSpeechCapture()
        capture.permissionStep = .askRecognition
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No translation expected") }, recognizer: capture)
        let prompt = expectation(description: "System prompt is covering the app")
        capture.authorize = { [weak model] in
            model?.updateScenePhase(.inactive)
            prompt.fulfill()
            return true
        }
        let prematureStart = expectation(description: "No capture beneath the system prompt")
        prematureStart.isInverted = true
        capture.onStart = { prematureStart.fulfill() }
        model.toggleListening()
        await fulfillment(of: [prompt, prematureStart], timeout: 0.2)
        XCTAssertEqual(model.speechPhase, .requestingPermission)

        let ready = expectation(description: "Foreground capture started")
        capture.onStart = { ready.fulfill() }
        model.updateScenePhase(.active)
        await fulfillment(of: [ready], timeout: 2)
        model.updateScenePhase(.active)
        XCTAssertEqual(capture.onDeviceOnlyRequests.count, 1)
        XCTAssertEqual(model.speechPhase, .listening)
        model.updateScenePhase(.inactive)
        model.updateScenePhase(.active)
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertEqual(capture.cancelledCaptures, 1)
        XCTAssertEqual(capture.onDeviceOnlyRequests.count, 1)
    }

    func testFailedSpokenTranslationRetainsFinalSourceAndRetriesOnlyOnTap() async {
        let capture = ScriptedSpeechCapture()
        let first = expectation(description: "First final translation sent")
        let api = SuspendedTranslationAPI { first.fulfill() }
        let model = makeModel(api: api, recognizer: capture)
        await startSpeech(model, capture: capture)
        capture.receive?(.final("Meet at eight"))
        await fulfillment(of: [first], timeout: 2)
        api.partial?("在八")
        let failure = expectation(description: "Failed turn is recoverable")
        let failed = model.$errorMessage.compactMap { $0 }.first().sink { _ in failure.fulfill() }
        api.fail(URLError(.networkConnectionLost))
        await fulfillment(of: [failure], timeout: 2)
        XCTAssertTrue(model.errorMessage?.contains("连接已中断") == true)
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        XCTAssertEqual(model.sourceText, "Meet at eight")
        XCTAssertEqual(model.translatedText, "")
        XCTAssertTrue(model.turns.isEmpty)
        XCTAssertTrue(model.store.records.isEmpty)
        XCTAssertEqual(api.requestedTexts, ["Meet at eight"])

        let retry = expectation(description: "One manual retry sent")
        api.onRequest = { retry.fulfill() }
        model.translateNow()
        model.translateNow()
        await fulfillment(of: [retry], timeout: 2)
        let saved = expectation(description: "Only the completed retry saved")
        let records = model.store.$records.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        api.finish("八点见")
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(api.requestedTexts, ["Meet at eight", "Meet at eight"])
        XCTAssertEqual(model.turns.map(\.translatedText), ["八点见"])
        XCTAssertEqual(model.store.records.map(\.id), model.turns.map(\.id))
        XCTAssertNil(model.turnRecovery)
        withExtendedLifetime((failed, records)) {}
    }

    func testBackgroundDuringPermissionPromptDiscardsEvenALaterGrant() async {
        let capture = ScriptedSpeechCapture()
        capture.permissionStep = .askRecognition
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No translation expected") }, recognizer: capture)
        model.sourceText = "Unsent draft"
        let prompt = expectation(description: "Waiting for system decision")
        var decision: CheckedContinuation<Bool, Never>?
        capture.authorize = { await withCheckedContinuation { decision = $0; prompt.fulfill() } }
        model.toggleListening()
        await fulfillment(of: [prompt], timeout: 2)
        model.updateScenePhase(.inactive)
        model.updateScenePhase(.background)
        model.updateScenePhase(.active)
        let staleStart = expectation(description: "Returning and granting cannot start a cancelled session")
        staleStart.isInverted = true
        capture.onStart = { staleStart.fulfill() }
        decision?.resume(returning: true)
        await fulfillment(of: [staleStart], timeout: 0.2)
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertEqual(model.sourceText, "Unsent draft")
        XCTAssertNil(model.speechInputFallback)
        XCTAssertTrue(model.turns.isEmpty)
    }

    @available(iOS 18, *)
    func testAudioRouteInterruptionDoesNotCancelUnrelatedTextTranslation() throws {
        let output = RecordingSpeechOutput()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No cloud fallback") }, speechOutput: output)
        model.updateConfiguration { $0.service = .system }
        model.updateSpeechPreferences { $0.autoSpeak = true }
        model.sourceText = "Keep translating"
        model.translateNow()
        let request = try XCTUnwrap(model.deviceRequest)
        model.audioRouteChanged(.oldDeviceUnavailable)
        XCTAssertTrue(model.isTranslating)
        model.finishDeviceRequest(request, result: .success(.init("继续翻译")))
        XCTAssertEqual(model.turns.map(\.translatedText), ["继续翻译"])
        XCTAssertTrue(output.spoken.isEmpty)
    }

    func testStopWhileWaitingForPermissionsCannotStartMicrophoneLater() async {
        let waiting = expectation(description: "Permission requested")
        var authorization: CheckedContinuation<Bool, Never>?
        let capture = ScriptedSpeechCapture()
        capture.authorize = {
            await withCheckedContinuation { continuation in
                authorization = continuation
                waiting.fulfill()
            }
        }
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("Unexpected request") }, recognizer: capture)
        let unexpectedStart = expectation(description: "Cancelled permission request cannot start input")
        unexpectedStart.isInverted = true
        capture.onStart = { unexpectedStart.fulfill() }
        model.toggleListening()
        await fulfillment(of: [waiting], timeout: 2)
        XCTAssertEqual(model.speechPhase, .starting)
        model.toggleListening()
        authorization?.resume(returning: true)
        await fulfillment(of: [unexpectedStart], timeout: 0.2)
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertNil(model.speechInputFallback)
    }

    func testSpeechStartupFailureCleansCaptureAndPreservesTypedDraft() async throws {
        let capture = ScriptedSpeechCapture()
        capture.startFails = true
        let api = SuspendedTranslationAPI { XCTFail("Failed speech startup must not translate") }
        let model = makeModel(api: api, recognizer: capture)
        model.sourceText = "Typed draft"
        let failed = expectation(description: "Speech startup failure reported")
        let observation = model.$speechInputFallback.compactMap { $0 }.first().sink { _ in failed.fulfill() }

        model.toggleListening()
        await fulfillment(of: [failed], timeout: 2)

        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertEqual(model.sourceText, "Typed draft")
        XCTAssertFalse(model.isTranslating)
        XCTAssertEqual(capture.cancelledCaptures, 1)
        let fallback = try XCTUnwrap(model.speechInputFallback)
        XCTAssertNil(fallback.reply)
        guard case .unavailable = fallback.reason else { return XCTFail("Startup failure is not a permission issue") }
        XCTAssertTrue(fallback.message.contains("无法开始录音"))
        model.prepareKeyboardInput()
        XCTAssertNil(model.speechInputFallback)
        XCTAssertEqual(model.sourceText, "Typed draft")
        XCTAssertTrue(api.requestedTexts.isEmpty)
        withExtendedLifetime(observation) {}
    }

    func testDelayedPasteCannotReplaceAnEditOrEnterAReopenedOrDifferentEmptyDraft() throws {
        let api = SuspendedTranslationAPI { XCTFail("Pasting must not translate") }
        let model = makeModel(api: api)
        model.prepareKeyboardInput()
        let opened = model.textTurnControl
        model.prepareKeyboardInput()
        model.pasteIntoEmptyDraft("old clipboard", for: opened)
        XCTAssertTrue(model.sourceText.isEmpty)
        let owner = model.textTurnControl
        let turn = TranslationRecord(sourceLanguage: "中文", targetLanguage: "英语", sourceText: "好", translatedText: "OK")
        XCTAssertTrue(model.prepareTypedReply(try XCTUnwrap(ReplyDirection(to: turn))))
        model.pasteIntoEmptyDraft("owner clipboard", for: owner)
        XCTAssertTrue(model.sourceText.isEmpty)
        let reply = model.textTurnControl
        model.sourceText = "Started typing"
        model.pasteIntoEmptyDraft("old reply", for: reply)
        XCTAssertEqual(model.sourceText, "Started typing")
        model.sourceText = ""
        model.pasteIntoEmptyDraft("old reply", for: reply)
        XCTAssertTrue(model.sourceText.isEmpty)
        let beforeLock = model.textTurnControl
        model.updateScenePhase(.background)
        model.updateScenePhase(.active)
        model.pasteIntoEmptyDraft("before lock", for: beforeLock)
        XCTAssertTrue(model.sourceText.isEmpty)
        let current = model.textTurnControl
        model.pasteIntoEmptyDraft("  A new reply\n", for: current)
        model.pasteIntoEmptyDraft("late duplicate", for: current)
        XCTAssertEqual(model.sourceText, "  A new reply\n")
        XCTAssertEqual(model.typedReplyLanguage, .en)
        XCTAssertTrue(model.turns.isEmpty && model.store.records.isEmpty && api.requestedTexts.isEmpty)
    }

    func testClearingKeyboardReplyOnlyRemovesTheConfirmedDraftAndLeavesPlaybackAlone() throws {
        let api = SuspendedTranslationAPI { XCTFail("Clearing text must not translate") }
        let output = RecordingSpeechOutput()
        let model = makeModel(api: api, speechOutput: output)
        let turn = TranslationRecord(sourceLanguage: "中文", targetLanguage: "英语", sourceText: "好", translatedText: "OK")
        XCTAssertTrue(model.store.save(turn))
        model.sourceText = "Owner's note"
        XCTAssertTrue(model.prepareTypedReply(try XCTUnwrap(ReplyDirection(to: turn))))
        model.toggleSpeech(turn)
        XCTAssertEqual(model.speakingTurnID, turn.id)
        model.sourceText = "same text"
        let stale = model.textTurnControl
        model.sourceText = "different text"
        model.sourceText = "same text"
        model.clearKeyboardDraft(stale)
        XCTAssertEqual(model.sourceText, "same text")
        model.clearKeyboardDraft(model.textTurnControl)
        XCTAssertTrue(model.sourceText.isEmpty)
        XCTAssertEqual(model.typedReplyLanguage, .en)
        XCTAssertEqual(model.parkedDrafts.map(\.text), ["Owner's note"])
        XCTAssertEqual(model.store.records.map(\.id), [turn.id])
        XCTAssertEqual(model.speakingTurnID, turn.id)
        XCTAssertTrue(api.requestedTexts.isEmpty)
    }

    func testTypedReplyLanguageBelongsToItsDraftAndSurvivesParkingAndSplitting() throws {
        let capture = ScriptedSpeechCapture()
        capture.authorize = { XCTFail("Keyboard handoff must not request microphone access"); return false }
        let api = SuspendedTranslationAPI { XCTFail("Editing or restoring must not send text") }
        let model = makeModel(api: api, recognizer: capture)
        model.sourceText = "Owner's draft"
        let turn = TranslationRecord(sourceLanguage: "中文", targetLanguage: "英语", sourceText: "好", translatedText: "OK")
        let reply = try XCTUnwrap(ReplyDirection(to: turn))
        XCTAssertTrue(model.prepareTypedReply(reply))
        XCTAssertEqual(model.typedReplyLanguage, .en)
        XCTAssertTrue(model.sourceText.isEmpty)
        let owner = try XCTUnwrap(model.parkedDrafts.first)
        XCTAssertNil(owner.typedReplyLanguage)
        model.sourceText = String(repeating: "word ", count: 1100)
        XCTAssertTrue(model.splitCurrentDraft())
        let tail = try XCTUnwrap(model.parkedDrafts.last)
        XCTAssertEqual(tail.typedReplyLanguage, .en)
        XCTAssertEqual(model.typedReplyLanguage, .en)
        XCTAssertTrue(model.restoreDraft(id: owner.id))
        XCTAssertEqual(model.sourceText, "Owner's draft")
        XCTAssertNil(model.typedReplyLanguage)
        XCTAssertTrue(model.restoreDraft(id: tail.id))
        XCTAssertEqual(model.sourceText, tail.text)
        XCTAssertEqual(model.typedReplyLanguage, .en)
        model.swapLanguages()
        XCTAssertNil(model.typedReplyLanguage)
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertTrue(api.requestedTexts.isEmpty && model.store.records.isEmpty)
    }

    func testReplyInterruptedBeforeFirstWordCanSwitchToTypingButNeverSilentlyChangesDirection() async throws {
        let capture = ScriptedSpeechCapture()
        let api = SuspendedTranslationAPI { XCTFail("Choosing keyboard fallback must not translate") }
        let model = makeModel(api: api, recognizer: capture)
        let previous = model.configuration
        model.sourceText = "Unsent draft"
        let turn = TranslationRecord(sourceLanguage: "日语", targetLanguage: "英语", sourceText: "はい", translatedText: "Yes")
        let reply = try XCTUnwrap(ReplyDirection(to: turn))
        await startSpeech(model, capture: capture, reply: reply)
        capture.receive?(.interrupted(lastTranscript: nil))
        let fallback = try XCTUnwrap(model.speechInputFallback)
        guard case .unavailable = fallback.reason else { return XCTFail("Interrupted input is not a permission issue") }
        XCTAssertEqual(fallback.reply, reply)
        capture.receive?(.final("Late words"))
        XCTAssertEqual(model.configuration, previous)
        XCTAssertEqual(model.sourceText, "Unsent draft")
        XCTAssertTrue(model.parkedDrafts.isEmpty)

        XCTAssertTrue(model.prepareTypedReply(try XCTUnwrap(fallback.reply)))
        XCTAssertNil(model.speechInputFallback)
        XCTAssertEqual(model.configuration.sourceLanguage, "英语")
        XCTAssertEqual(model.configuration.targetLanguage, "日语")
        XCTAssertTrue(model.sourceText.isEmpty)
        let draft = try XCTUnwrap(model.parkedDrafts.first)
        XCTAssertTrue(model.restoreDraft(id: draft.id))
        XCTAssertEqual(model.sourceText, "Unsent draft")
        XCTAssertEqual(model.configuration, previous)
        XCTAssertTrue(api.requestedTexts.isEmpty && model.turns.isEmpty && model.store.records.isEmpty)
    }

    func testPermissionDeniedStillAllowsTextTranslation() async {
        let capture = ScriptedSpeechCapture()
        capture.authorize = { false }
        capture.onStart = { XCTFail("No microphone access") }
        let started = expectation(description: "Typed request sent")
        let api = SuspendedTranslationAPI { started.fulfill() }
        let model = makeModel(api: api, recognizer: capture)
        model.sourceText = "Typed draft"
        let denied = expectation(description: "Permission recovery shown")
        let observer = model.$speechInputFallback.first(where: { $0 == SpeechInputFallback(reason: .permission(.blocked(.microphoneDenied)), reply: nil) }).sink { _ in denied.fulfill() }
        model.toggleListening()
        await fulfillment(of: [denied], timeout: 2)
        XCTAssertEqual(model.speechPhase, .idle)
        XCTAssertFalse(model.isTranslating)
        model.translateNow()
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(api.requestedTexts, ["Typed draft"])
        api.finish()
        withExtendedLifetime(observer) {}
    }

    func testReturningFromSystemSettingsRechecksReplyPermissionsWithoutRequestingOrStartingCapture() async throws {
        let capture = ScriptedSpeechCapture()
        capture.permissionStep = .blocked(.bothDenied)
        capture.permissionIssue = .bothDenied
        var requests = 0
        capture.authorize = { [weak capture] in requests += 1; return capture?.permissionStep == .granted }
        let api = SuspendedTranslationAPI { XCTFail("Returning from Settings must not send a draft") }
        let model = makeModel(api: api, recognizer: capture)
        let previous = model.configuration
        model.sourceText = "Unsent draft"
        let direction = try XCTUnwrap(ReplyDirection(to: TranslationRecord(sourceLanguage: "英语", targetLanguage: "日语", sourceText: "Yes", translatedText: "はい")))
        let denied = expectation(description: "Both permissions denied")
        let observer = model.$speechInputFallback.compactMap { $0 }.first().sink { _ in denied.fulfill() }
        defer { observer.cancel() }
        model.toggleListening(reply: direction)
        await fulfillment(of: [denied], timeout: 2)

        for step in [SpeechPermissionStep.blocked(.microphoneDenied), .askMicrophone, .granted] {
            model.updateScenePhase(.inactive)
            model.updateScenePhase(.background)
            capture.permissionStep = step
            model.updateScenePhase(.active)
            let fallback = try XCTUnwrap(model.speechInputFallback)
            XCTAssertEqual(fallback, SpeechInputFallback(reason: .permission(step), reply: direction))
            XCTAssertEqual(fallback.canRetryVoice, step == .askMicrophone || step == .granted)
            XCTAssertEqual(requests, 1)
            XCTAssertEqual(model.speechPhase, .idle)
            XCTAssertEqual(model.configuration, previous)
            XCTAssertEqual(model.sourceText, "Unsent draft")
            XCTAssertTrue(capture.onDeviceOnlyRequests.isEmpty && api.requestedTexts.isEmpty && model.store.records.isEmpty)
        }
        let started = expectation(description: "Explicit retry uses Japanese rather than the default English microphone")
        capture.onStart = { started.fulfill() }
        model.toggleListening(reply: try XCTUnwrap(model.speechInputFallback?.reply))
        await fulfillment(of: [started], timeout: 2)
        XCTAssertEqual(capture.lastLocale?.language.languageCode?.identifier, "ja")
        XCTAssertEqual(model.captureReply, direction)
        XCTAssertEqual(requests, 2)
        XCTAssertNil(model.speechInputFallback)
        model.suspend()
    }

    func testRestrictedReplyCanSwitchToTypingWithoutLosingDraftOrSendingUntilSubmitted() async throws {
        let capture = ScriptedSpeechCapture()
        var permissionRequests = 0
        capture.authorize = { permissionRequests += 1; return false }
        capture.permissionIssue = .restricted
        let requested = expectation(description: "Only the submitted typed reply reaches the provider")
        let api = SuspendedTranslationAPI { requested.fulfill() }
        let model = makeModel(api: api, recognizer: capture)
        let previous = model.configuration
        model.sourceText = "Unsent draft"
        let turn = TranslationRecord(sourceLanguage: "日语", targetLanguage: "英语", sourceText: "はい", translatedText: "Yes")
        let direction = try XCTUnwrap(ReplyDirection(to: turn))
        let denied = expectation(description: "Offer typing in the denied reply direction")
        let observer = model.$speechInputFallback.first(where: { $0 == SpeechInputFallback(reason: .permission(.blocked(.restricted)), reply: direction) }).sink { _ in denied.fulfill() }
        model.toggleListening(reply: direction)
        await fulfillment(of: [denied], timeout: 2)
        XCTAssertEqual(model.configuration, previous)
        XCTAssertEqual(model.sourceText, "Unsent draft")
        XCTAssertTrue(model.parkedDrafts.isEmpty)
        XCTAssertTrue(model.prepareTypedReply(direction))
        XCTAssertNil(model.speechInputFallback)
        XCTAssertTrue(model.sourceText.isEmpty)
        XCTAssertEqual(model.parkedDrafts.map(\.text), ["Unsent draft"])
        XCTAssertTrue(api.requestedTexts.isEmpty && model.store.records.isEmpty)
        model.sourceText = "See you"
        model.translateNow()
        XCTAssertFalse(model.prepareTypedReply(direction))
        await fulfillment(of: [requested], timeout: 2)
        XCTAssertEqual(api.requestedTexts, ["See you"])
        XCTAssertEqual(api.configuration?.sourceLanguage, "英语")
        XCTAssertEqual(api.configuration?.targetLanguage, "日语")
        XCTAssertEqual(api.configuration?.approvedEndpoint, previous.approvedEndpoint)
        XCTAssertEqual(permissionRequests, 1)
        XCTAssertTrue(capture.onDeviceOnlyRequests.isEmpty)
        let saved = expectation(description: "One completed reply")
        let history = model.store.$records.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        api.finish("またね")
        await fulfillment(of: [saved], timeout: 2)
        XCTAssertEqual(model.turns.map(\.translatedText), ["またね"])
        let draft = try XCTUnwrap(model.parkedDrafts.first)
        XCTAssertTrue(model.restoreDraft(id: draft.id))
        XCTAssertEqual(model.sourceText, "Unsent draft")
        XCTAssertEqual(model.configuration, previous)
        withExtendedLifetime((observer, history)) {}
    }

    @available(iOS 18, *)
    func testSystemTranslationRequiresOnDeviceSpeechRecognition() async throws {
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("Unexpected request") }, recognizer: capture)
        model.updateConfiguration { $0.service = .system }

        model.toggleListening()
        await waitForSpeechStart(capture)

        XCTAssertEqual(capture.onDeviceOnlyRequests, [true])
        model.suspend()
    }

    @available(iOS 18, *)
    func testCustomTranslationCanUseSystemSpeechRecognition() async throws {
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("Unexpected request") }, recognizer: capture)
        try model.configureProvider(baseURL: "https://api.openai.com/v1", model: "fixture", key: "fixture-key")

        model.toggleListening()
        await waitForSpeechStart(capture)

        XCTAssertEqual(capture.onDeviceOnlyRequests, [false])
        model.suspend()
    }

    private func waitForSpeechStart(_ capture: ScriptedSpeechCapture) async {
        let started = expectation(description: "Speech input started")
        capture.onStart = { started.fulfill() }
        await fulfillment(of: [started], timeout: 2)
    }

    private func assertCancelledRequestCannotPublishFinalResult(
        api: SuspendedTranslationAPI,
        model: inout TranslationViewModel?,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        guard let store = model?.store else {
            XCTFail("Missing view model", file: file, line: line)
            api.finish()
            return
        }
        var lateResults: [String] = []
        let observation = model?.$translatedText.dropFirst().sink { lateResults.append($0) }
        weak var executingModel = model
        model = nil
        api.finish()

        // The cancelled task retains its model across the API await. Release is
        // the completion barrier, not an arbitrary delay after resuming the API.
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while executingModel != nil && clock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNil(executingModel, "Cancelled translation did not finish", file: file, line: line)
        XCTAssertTrue(lateResults.isEmpty, "Cancelled result was published", file: file, line: line)
        XCTAssertTrue(store.records.isEmpty, "Cancelled result was saved", file: file, line: line)
        withExtendedLifetime(observation) {}
    }

    @available(iOS 18, *)
    func testFreshInstallNilServiceKeepsRetryRecoveryAfterAdjustingDeviceLanguage() throws {
        let name = "MuralTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        let store = TranslationStore(defaults: defaults, historyDirectory: makeHistoryDirectory())
        let model = TranslationViewModel(store: store, api: SuspendedTranslationAPI { XCTFail("No external call") }, credentialService: name)
        model.updateScenePhase(.active)
        XCTAssertNil(model.configuration.service)
        XCTAssertTrue(model.usesSystemTranslation)
        model.updateConfiguration { $0.sourceLanguage = "自动识别"; $0.targetLanguage = "中文" }
        model.sourceText = "OK"
        model.translateNow()
        let request = try XCTUnwrap(model.deviceRequest)
        model.finishDeviceRequest(request, result: .failure(TranslationError.unableToIdentifyLanguage))
        XCTAssertEqual(model.turnRecovery, .chooseSourceLanguage)
        model.updateConfiguration { $0.selectSourceLanguage("英语") }
        XCTAssertNil(model.configuration.service)
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        XCTAssertEqual(model.sourceText, "OK")
    }

    @available(iOS 18, *)
    func testPreservedDirectionReverseTurnKeepsMainLanguagePairOnSuccessAndAlignsOnFailure() async throws {
        let capture = ScriptedSpeechCapture()
        let model = makeModel(api: SuspendedTranslationAPI { XCTFail("No external call") }, recognizer: capture)
        model.updateConfiguration {
            $0.service = .system
            $0.sourceLanguage = "中文"
            $0.targetLanguage = "英语"
        }
        let reverse = try XCTUnwrap(ReplyDirection(sourceTitle: "英语", targetTitle: "中文"))

        let firstStarted = expectation(description: "First preserved reverse capture started")
        capture.onStart = { firstStarted.fulfill() }
        model.performRecordingControl(model.recordingControl, reply: reverse, preservesDirection: true)
        await fulfillment(of: [firstStarted], timeout: 2)
        capture.receive?(.partial("Two tickets"))
        XCTAssertEqual(model.configuration.sourceLanguage, "中文")
        XCTAssertEqual(model.configuration.targetLanguage, "英语")
        XCTAssertEqual(model.activeDraftLanguages.source, "英语")
        XCTAssertEqual(model.activeDraftLanguages.target, "中文")

        capture.receive?(.final("Two tickets, please."))
        let request = try XCTUnwrap(model.deviceRequest)
        XCTAssertEqual(request.pair.source?.languageCode?.identifier, "en")
        XCTAssertEqual(request.pair.target.languageCode?.identifier, "zh")
        XCTAssertEqual(model.activeDraftLanguages.source, "英语")
        XCTAssertEqual(model.activeDraftLanguages.target, "中文")
        model.finishDeviceRequest(request, result: .success(.init("请给我两张票。")))

        let turn = try XCTUnwrap(model.turns.last)
        XCTAssertEqual(turn.sourceLanguage, "英语")
        XCTAssertEqual(turn.targetLanguage, "中文")
        XCTAssertEqual(model.configuration.sourceLanguage, "中文")
        XCTAssertEqual(model.configuration.targetLanguage, "英语")

        let secondStarted = expectation(description: "Second preserved reverse capture started")
        capture.onStart = { secondStarted.fulfill() }
        model.performRecordingControl(model.recordingControl, reply: reverse, preservesDirection: true)
        await fulfillment(of: [secondStarted], timeout: 2)
        capture.receive?(.final("One more"))
        let failed = try XCTUnwrap(model.deviceRequest)
        model.finishDeviceRequest(failed, result: .failure(CocoaError(.userCancelled)))
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        XCTAssertEqual(model.configuration.sourceLanguage, "英语")
        XCTAssertEqual(model.configuration.targetLanguage, "中文")
    }

    @available(iOS 18, *)
    func testAutoFinishOnPauseEndsInputAfterQuietIntervalWhenEnabled() async throws {
        let name = "MuralTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        let capture = ScriptedSpeechCapture()
        let store = TranslationStore(defaults: defaults, historyDirectory: makeHistoryDirectory())
        let model = TranslationViewModel(store: store, api: SuspendedTranslationAPI { XCTFail("No external call") }, recognizer: capture, credentialService: name, pauseEndTimeout: .milliseconds(40))
        defer { model.suspend() }
        model.updateScenePhase(.active)
        model.updateConfiguration { $0.service = .system; $0.sourceLanguage = "英语"; $0.targetLanguage = "中文" }
        model.updateSpeechPreferences { $0.autoFinishOnPause = true }

        let started = expectation(description: "Capture started for auto-pause test")
        capture.onStart = { started.fulfill() }
        model.toggleListening()
        await fulfillment(of: [started], timeout: 2)

        let finishing = expectation(description: "Pause timer automatically ends input")
        let observer = model.$speechPhase.dropFirst().first(where: { $0 == .finishing }).sink { _ in finishing.fulfill() }
        capture.receive?(.partial("Two tickets, please."))
        await fulfillment(of: [finishing], timeout: 2)
        XCTAssertEqual(capture.endedInputs, 1)
        withExtendedLifetime(observer) {}
    }

    func testConversationContextSendsRecentTurnsOnlyWhenEnabled() async throws {
        let firstRequest = expectation(description: "First turn requested")
        let secondRequest = expectation(description: "Second turn requested with context")
        let api = SuspendedTranslationAPI { firstRequest.fulfill() }
        let model = makeModel(api: api)

        model.sourceText = "Where is the exit?"
        model.translateNow()
        await fulfillment(of: [firstRequest], timeout: 2)
        XCTAssertEqual(api.receivedContexts.last, [])
        let firstDone = expectation(description: "First turn completed")
        let firstObserver = model.$turns.first(where: { $0.count == 1 }).sink { _ in firstDone.fulfill() }
        api.finish("出口在哪里？")
        await fulfillment(of: [firstDone], timeout: 2)
        firstObserver.cancel()

        try model.configureProvider(baseURL: model.configuration.baseURL, model: model.configuration.model,
                                    key: nil, usesModelDefaultTemperature: model.configuration.usesModelDefaultTemperature == true,
                                    usesConversationContext: true)
        api.onRequest = { secondRequest.fulfill() }
        model.sourceText = "Is it far?"
        model.translateNow()
        await fulfillment(of: [secondRequest], timeout: 2)
        XCTAssertEqual(api.receivedContexts.last, [TranslationContextTurn(sourceText: "Where is the exit?", translatedText: "出口在哪里？")])
        model.suspend()
        api.finish("远吗？")
    }

    func testCopyConversationFormatsTurnsWithLocalExpiringScope() async throws {
        let request = expectation(description: "Turn requested")
        let api = SuspendedTranslationAPI { request.fulfill() }
        let model = makeModel(api: api)
        XCTAssertFalse(model.copyConversation { _, _ in XCTFail("Empty conversation must not write to clipboard") })

        model.updateConfiguration { $0.sourceLanguage = "英语"; $0.targetLanguage = "中文" }
        model.sourceText = "Two tickets"
        model.translateNow()
        await fulfillment(of: [request], timeout: 2)
        let saved = expectation(description: "Turn completed")
        let observer = model.$turns.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        api.finish("两张票")
        await fulfillment(of: [saved], timeout: 2)
        observer.cancel()

        let now = Date.now
        var writtenText: String?
        var writtenOptions: [UIPasteboard.OptionsKey: Any] = [:]
        let copied = model.copyConversation(now: now) { items, options in
            writtenText = items.first?[UTType.utf8PlainText.identifier] as? String
            writtenOptions = options
        }
        XCTAssertTrue(copied)
        XCTAssertEqual(writtenText, "[英语 → 中文]\n原文：Two tickets\n译文：两张票")
        XCTAssertEqual(writtenOptions[.localOnly] as? Bool, true)
        XCTAssertEqual(writtenOptions[.expirationDate] as? Date, now.addingTimeInterval(600))
        XCTAssertEqual(model.noticeMessage, TranslationViewModel.copiedNotice)
    }
}

@MainActor
private final class ScriptedSpeechCapture: SpeechCapturing {
    private(set) var lastLocale: Locale?
    var inputPortIDs: Set<String> = ["test-mic"]
    var inputType: AVAudioSession.Port = .builtInMic
    var inputRoute: CaptureInputRoute { CaptureInputRoute(inputPortIDs.map { ($0, inputType) }) }
    var permissionStep = SpeechPermissionStep.granted
    var authorize: () async -> Bool = { true }
    var permissionIssue = SpeechPermissionIssue.microphoneDenied
    var onStart: (() -> Void)?
    var sendsAudioReady = true
    var startFails = false
    var receive: (@MainActor @Sendable (SpeechCaptureEvent) -> Void)?
    private(set) var endedInputs = 0
    private(set) var cancelledCaptures = 0
    private(set) var discardedInputs = 0
    private(set) var onDeviceOnlyRequests: [Bool] = []

    func requestAccess() async -> SpeechPermissionIssue? { await authorize() ? nil : permissionIssue }
    func start(locale: Locale, onDeviceOnly: Bool, receive: @escaping @MainActor @Sendable (SpeechCaptureEvent) -> Void) throws -> Set<String> {
        let initialInputs = inputPortIDs
        lastLocale = locale
        onDeviceOnlyRequests.append(onDeviceOnly)
        if startFails { throw SpeechStartupFailure() }
        self.receive = receive
        if sendsAudioReady { receive(.audioReady) }
        onStart?()
        return initialInputs
    }
    func endInput() { endedInputs += 1 }
    func cancel() { cancelledCaptures += 1 }
    func discardCaptureAfterMediaReset() { discardedInputs += 1; receive = nil }
}

private struct SpeechStartupFailure: Error {}

@MainActor
private final class SuspendedTranslationAPI: TranslationAPIProviding {
    var onRequest: () -> Void
    private var pendingRequests: [CheckedContinuation<String, Error>] = []
    private(set) var configuration: TranslationConfiguration?
    private(set) var requestedTexts: [String] = []
    private(set) var receivedContexts: [[TranslationContextTurn]] = []
    private(set) var catalogKeys: [String] = []
    var catalogResponse: () async -> [String] = { ["fixture"] }
    private(set) var apiKey: String?
    private(set) var partial: TranslationPartialHandler?

    init(onRequest: @escaping () -> Void) { self.onRequest = onRequest }

    func fetchModels(configuration: TranslationConfiguration, apiKey: String) async throws -> [String] {
        catalogKeys.append(apiKey)
        return await catalogResponse()
    }

    func translate(text: String, configuration: TranslationConfiguration, apiKey: String?, context: [TranslationContextTurn], onPartial: TranslationPartialHandler?) async throws -> String {
        receivedContexts.append(context)
        return try await translate(text: text, configuration: configuration, apiKey: apiKey, onPartial: onPartial)
    }

    func translate(text: String, configuration: TranslationConfiguration, apiKey: String?, onPartial: TranslationPartialHandler?) async throws -> String {
        requestedTexts.append(text)
        self.configuration = configuration
        self.apiKey = apiKey
        partial = onPartial
        return try await withCheckedThrowingContinuation { continuation in
            pendingRequests.append(continuation)
            onRequest()
        }
    }

    func finish(_ result: String = "late translation") {
        if !pendingRequests.isEmpty { pendingRequests.removeFirst().resume(returning: result) }
    }

    func fail(_ error: Error) {
        if !pendingRequests.isEmpty { pendingRequests.removeFirst().resume(throwing: error) }
    }
}
