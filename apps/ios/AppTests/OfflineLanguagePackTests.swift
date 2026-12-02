import XCTest
import SwiftUI
import UIKit
import Translation
import AVFoundation
import Speech
import MuralCore
@testable import Mural

@MainActor
final class OfflineLanguagePackTests: XCTestCase {
    func testPreparationRequiresUserActionAndAConfirmedInstallation() async {
        var availability = OfflineLanguagePack.Availability.supported
        var checks = 0
        let pack = OfflineLanguagePack { checks += 1; return availability }
        pack.requestPreparation()
        XCTAssertEqual(pack.phase, .checking)
        await pack.refresh()
        XCTAssertEqual(pack.phase, .downloadable)
        pack.requestPreparation()
        guard case .preparing(let id) = pack.phase else { return XCTFail("No preparation request") }
        pack.requestPreparation()
        await pack.refresh()
        XCTAssertEqual(pack.phase, .preparing(id))
        XCTAssertEqual(checks, 1)
        await pack.finishPreparation(id, issue: nil)
        XCTAssertEqual(pack.phase, .awaitingInstallation)
        availability = .installed
        await pack.refresh()
        XCTAssertEqual(pack.phase, .installed)
        pack.requestPreparation()
        XCTAssertEqual(pack.phase, .installed)
    }

    func testRetryAfterDismissalIgnoresCompletionFromPreviousPrompt() async {
        var availability = OfflineLanguagePack.Availability.supported
        let pack = OfflineLanguagePack { availability }
        await pack.refresh()
        pack.requestPreparation()
        guard case .preparing(let first) = pack.phase else { return XCTFail("No first request") }
        await pack.finishPreparation(first, issue: .stopped)
        XCTAssertEqual(pack.phase, .notPrepared(.stopped))
        pack.requestPreparation()
        XCTAssertEqual(pack.phase, .notPrepared(.stopped))
        await pack.refresh()
        pack.requestPreparation()
        guard case .preparing(let retry) = pack.phase else { return XCTFail("No retry") }
        XCTAssertNotEqual(first, retry)
        availability = .installed
        await pack.finishPreparation(first, issue: nil)
        XCTAssertEqual(pack.phase, .preparing(retry))
        await pack.finishPreparation(retry, issue: nil)
        XCTAssertEqual(pack.phase, .installed)
        pack.invalidate()
        await pack.finishPreparation(retry, issue: .other)
        XCTAssertEqual(pack.phase, .checking)
    }

    func testStoppingAStalledPreparationIgnoresLateInstallationUntilExplicitRecheck() async {
        let started = expectation(description: "System is still checking installation")
        var pending: CheckedContinuation<OfflineLanguagePack.Availability, Never>?
        var lookups = 0
        let pack = OfflineLanguagePack {
            lookups += 1
            if lookups == 2 { return await withCheckedContinuation { pending = $0; started.fulfill() } }
            return lookups == 1 ? .supported : .installed
        }
        await pack.refresh()
        pack.requestPreparation()
        guard case .preparing(let id) = pack.phase else { return XCTFail("No preparation") }
        let finishing = Task { await pack.finishPreparation(id, issue: nil) }
        await fulfillment(of: [started], timeout: 2)
        pack.stopWaiting(for: UUID())
        XCTAssertEqual(pack.phase, .preparing(id))
        pack.stopWaiting(for: id)
        pending?.resume(returning: .installed)
        await finishing.value
        pack.requestPreparation()
        XCTAssertEqual(pack.phase, .notPrepared(.stopped))
        XCTAssertEqual(lookups, 2)
        await pack.refresh()
        XCTAssertEqual(pack.phase, .installed)
        XCTAssertEqual(lookups, 3)
    }

    func testPreparationFailuresExplainRecoveryWithoutOverridingAnInstalledPack() async {
        let cases: [(Error, OfflineLanguagePack.PreparationIssue)] = [(CancellationError(), .stopped), (CocoaError(.userCancelled), .stopped), (URLError(.notConnectedToInternet), .offline), (CocoaError(.fileWriteOutOfSpace), .storage), (URLError(.unknown), .other)]
        for (error, expected) in cases {
            let issue = OfflineLanguagePack.PreparationIssue(error)
            XCTAssertEqual(issue, expected)
            for availability in [OfflineLanguagePack.Availability.unknown, .supported, .installed] {
                var current = OfflineLanguagePack.Availability.supported
                let pack = OfflineLanguagePack { current }
                await pack.refresh()
                pack.requestPreparation()
                guard case .preparing(let id) = pack.phase else { return XCTFail("No preparation") }
                current = availability
                await pack.finishPreparation(id, issue: issue)
                XCTAssertEqual(pack.phase, availability == .installed ? .installed : .notPrepared(expected))
            }
        }
    }

    func testLateAvailabilityCannotReplaceNewerUnsupportedResult() async {
        let started = expectation(description: "First lookup started")
        var pending: CheckedContinuation<OfflineLanguagePack.Availability, Never>?
        let pack = OfflineLanguagePack {
            if pending != nil { return .unsupported }
            return await withCheckedContinuation { pending = $0; started.fulfill() }
        }
        let old = Task { await pack.refresh() }
        await fulfillment(of: [started], timeout: 2)
        pack.invalidate()
        await pack.refresh()
        pending?.resume(returning: .installed)
        await old.value
        XCTAssertEqual(pack.phase, .unsupported)
        pack.requestPreparation()
        XCTAssertEqual(pack.phase, .unsupported)
    }

    func testUnknownAvailabilityIsNeverPresentedAsDownloadable() async {
        let pack = OfflineLanguagePack { .unknown }
        await pack.refresh()
        pack.requestPreparation()
        XCTAssertEqual(pack.phase, .unknown)
    }

    func testOfflinePairMatchesTranslationIncludingChineseScript() throws {
        var configuration = TranslationConfiguration()
        let pair = try XCTUnwrap(DeviceLanguagePair(configuration: configuration))
        let request = try XCTUnwrap(DeviceTranslationRequest(id: UUID(), text: "你好", configuration: configuration))
        XCTAssertEqual(pair, request.pair)
        XCTAssertEqual(pair.source, Locale.Language(identifier: "zh-Hans"))
        XCTAssertEqual(pair.target, Locale.Language(identifier: "en"))
        let microphone = Locale(identifier: "ja-JP")
        XCTAssertEqual(DeviceLanguagePair(configuration: configuration, previewLocale: microphone), pair)
        configuration.sourceLanguage = "自动识别"
        XCTAssertNil(try XCTUnwrap(DeviceLanguagePair(configuration: configuration)).source)
        let pack = try XCTUnwrap(DeviceLanguagePair(configuration: configuration, previewLocale: microphone))
        let preview = try XCTUnwrap(DeviceTranslationRequest(id: UUID(), text: "こんにちは", configuration: configuration, previewLocale: microphone))
        XCTAssertEqual(pack.source, microphone.language)
        XCTAssertEqual(pack, preview.pair)
        XCTAssertTrue(preview.requiresInstalledPack)
        XCTAssertFalse(request.requiresInstalledPack)
        XCTAssertNil(DeviceLanguagePair(configuration: configuration, previewLocale: Locale(identifier: "en-GB")))
        XCTAssertNil(DeviceTranslationRequest(id: UUID(), text: "Hello", configuration: configuration, previewLocale: Locale(identifier: "en-GB")))
        XCTAssertNil(try XCTUnwrap(DeviceTranslationRequest(id: UUID(), text: "こんにちは", configuration: configuration)).pair.source)
        configuration.sourceLanguage = configuration.targetLanguage
        XCTAssertNil(DeviceLanguagePair(configuration: configuration))
    }

    func testAddedLanguagesBuildMatchingDeviceTranslationPairs() throws {
        for (name, identifier) in [("葡萄牙语", "pt"), ("意大利语", "it"), ("阿拉伯语", "ar"), ("印地语", "hi"), ("泰语", "th"), ("越南语", "vi")] {
            var configuration = TranslationConfiguration()
            configuration.sourceLanguage = name
            configuration.targetLanguage = "英语"
            let pair = try XCTUnwrap(DeviceLanguagePair(configuration: configuration))
            XCTAssertEqual(pair.source, Locale.Language(identifier: identifier), name)
            XCTAssertEqual(pair.target, Locale.Language(identifier: "en"), name)
        }
    }

    func testPreparedReplyDirectionMatchesTheActualCardReplyInsteadOfSwappingLocaleVariants() throws {
        let config = TranslationConfiguration(sourceLanguage: "自动识别", targetLanguage: "英语", service: .system)
        let microphone = Locale(identifier: "zh-Hant-TW")
        let forward = try XCTUnwrap(OfflineCaptionDirection(configuration: config, microphone: microphone))
        XCTAssertEqual(forward.microphone, microphone)
        XCTAssertEqual(forward.source, microphone.language)
        XCTAssertEqual(forward.title, "中文（繁体） → 英语")
        let planned = try XCTUnwrap(forward.reply)
        let turn = TranslationRecord(sourceLanguage: config.sourceLanguage, targetLanguage: config.targetLanguage, sourceText: "早安", translatedText: "Good morning", reportedSource: .zh)
        let reply = try XCTUnwrap(ReplyDirection(to: turn))
        XCTAssertEqual(planned.microphone, SpeechPreferences().recognitionLocale(for: reply.source.title))
        var next = config
        next.sourceLanguage = reply.source.title
        next.targetLanguage = reply.target.title
        let request = try XCTUnwrap(DeviceTranslationRequest(id: UUID(), text: "Thanks", configuration: next, previewLocale: Locale(identifier: reply.source.speechLocaleIdentifier)))
        XCTAssertEqual(planned.source, try XCTUnwrap(request.pair.source))
        XCTAssertEqual(planned.target, request.pair.target)
        XCTAssertEqual(planned.target, Locale.Language(identifier: "zh-Hans"))
        XCTAssertEqual(planned.title, "英语 → 中文")
        let unselectable = try XCTUnwrap(OfflineCaptionDirection(configuration: config, microphone: Locale(identifier: "nl-NL")))
        XCTAssertNil(unselectable.reply)
        XCTAssertNil(OfflineCaptionDirection(configuration: config, microphone: Locale(identifier: "en-GB")))
    }

    func testSystemFailuresGiveDifferentRecoveryActions() throws {
        guard #available(iOS 18, *) else { throw XCTSkip("Apple Translation requires iOS 18") }
        XCTAssertEqual(DeviceTranslationFeedback(error: CancellationError()), .cancelled)
        let cases: [(TranslationError, TurnRecovery)] = [(.unableToIdentifyLanguage, .chooseSourceLanguage), (.unsupportedSourceLanguage, .chooseSourceLanguage), (.unsupportedTargetLanguage, .chooseTargetLanguage), (.unsupportedLanguagePairing, .changeLanguagePair)]
        for (error, expected) in cases {
            guard case .failure(_, let recovery) = DeviceTranslationFeedback(error: error) else { return XCTFail("Missing action") }
            XCTAssertEqual(recovery, expected)
        }
    }

    func testOfflineSpeechReadinessSeparatesPermissionFromRecognitionSupport() {
        func check(_ speech: SFSpeechRecognizerAuthorizationStatus, _ microphone: AVAudioApplication.recordPermission,
                   available: Bool = true, local: Bool = true) -> OfflineSpeechReadiness {
            OfflineSpeechReadiness(authorization: speech, microphone: microphone, available: available, supportsLocal: local)
        }
        XCTAssertEqual(check(.authorized, .granted), .local(needsPermission: false))
        XCTAssertEqual(check(.notDetermined, .granted), .local(needsPermission: true))
        XCTAssertEqual(check(.authorized, .undetermined), .local(needsPermission: true))
        XCTAssertEqual(check(.denied, .granted), .blocked(.recognitionDenied))
        XCTAssertEqual(check(.notDetermined, .denied), .blocked(.microphoneDenied))
        XCTAssertEqual(check(.denied, .denied), .blocked(.bothDenied))
        XCTAssertEqual(check(.restricted, .undetermined, available: false), .blocked(.restricted))
        XCTAssertEqual(check(.authorized, .granted, available: false), .unavailable)
        XCTAssertEqual(check(.authorized, .granted, local: false), .noLocalRecognition)
    }

    func testBlockedSpeechNeverAsksForTheOtherPermissionOrOffersAnUnusableSettingsLink() {
        let blocked: [(SFSpeechRecognizerAuthorizationStatus, AVAudioApplication.recordPermission, SpeechPermissionIssue, Bool)] = [
            (.notDetermined, .denied, .microphoneDenied, true), (.denied, .undetermined, .recognitionDenied, true),
            (.denied, .denied, .bothDenied, true), (.restricted, .undetermined, .restricted, false),
            (.restricted, .denied, .restricted, false)
        ]
        for (speech, microphone, issue, settings) in blocked {
            let step = SpeechPermissionStep(speech, microphone)
            XCTAssertEqual(step, .blocked(issue))
            XCTAssertFalse(step.needsPrompt)
            XCTAssertEqual(issue.offersSettings, settings)
        }
        XCTAssertEqual(SpeechPermissionStep(.notDetermined, .undetermined), .askRecognition)
        XCTAssertEqual(SpeechPermissionStep(.authorized, .undetermined), .askMicrophone)
        XCTAssertEqual(SpeechPermissionStep(.authorized, .granted), .granted)
        XCTAssertFalse(SpeechPermissionIssue.unknown.offersSettings)
    }

    func testOfflineSpeechInspectionDoesNotChangeSystemPermissions() {
        let speech = SFSpeechRecognizer.authorizationStatus()
        let microphone = AVAudioApplication.shared.recordPermission
        _ = SpeechRecognizer.offlineReadiness(for: Locale(identifier: "en-US"))
        XCTAssertEqual(SFSpeechRecognizer.authorizationStatus(), speech)
        XCTAssertEqual(AVAudioApplication.shared.recordPermission, microphone)
    }

    #if compiler(>=6.2)
    @available(iOS 26, *)
    func testInstalledSessionErrorsDistinguishMissingPackFromCancellation() {
        XCTAssertEqual(DevicePreviewUnavailable(error: TranslationError.notInstalled), .needsLanguagePack)
        XCTAssertEqual(DevicePreviewUnavailable(error: TranslationError.unsupportedLanguagePairing), .unsupportedPair)
        XCTAssertEqual(DevicePreviewUnavailable(error: DevicePreviewUnavailable.unknown), .unknown)
        XCTAssertNil(DevicePreviewUnavailable(error: TranslationError.alreadyCancelled))
        XCTAssertNil(DevicePreviewUnavailable(error: CancellationError()))
    }

    #if !targetEnvironment(simulator)
    @available(iOS 26, *)
    func testDeviceCaptionJobUsesInstalledEnglishChinesePackOrReportsItMissing() async throws {
        let configuration = TranslationConfiguration(sourceLanguage: "英语", targetLanguage: "中文", service: .system)
        let request = try XCTUnwrap(DeviceTranslationRequest(id: UUID(), text: "Two train tickets, please.", configuration: configuration, previewLocale: Locale(identifier: "en-US")))
        let source = try XCTUnwrap(request.pair.source)
        let status = await LanguageAvailability().status(from: source, to: request.pair.target)
        guard status == .installed || status == .supported else { throw XCTSkip("此 iPhone 不支持英译中") }
        let finished = expectation(description: "Installed-only preview completes without downloading a language pack")
        var outcome: Result<TurnTranslation, Error>?
        let job = DeviceTranslationJob(request: request) { completed, result in
            XCTAssertEqual(completed.id, request.id)
            outcome = result
            finished.fulfill()
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: job)
        window.isHidden = false
        defer { window.isHidden = true }
        await fulfillment(of: [finished], timeout: 30)
        switch try XCTUnwrap(outcome) {
        case .success(let translation):
            XCTAssertEqual(status, .installed)
            XCTAssertFalse(translation.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            XCTAssertNotEqual(translation.text, request.text)
        case .failure(let error):
            XCTAssertEqual(status, .supported)
            XCTAssertTrue(TranslationError.notInstalled ~= error, "预览应由仅限已安装语言包的系统会话返回缺包错误")
        }
    }
    #endif
    #endif
}
