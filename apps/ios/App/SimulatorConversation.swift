#if DEBUG && targetEnvironment(simulator)
import AVFoundation
import Foundation
import MuralCore
import Translation

@MainActor
final class SimulatorConversation: SpeechCapturing, TurnSpeechOutput, TranslationAPIProviding {
    static let enabled = ProcessInfo.processInfo.arguments.contains("-mural-ui-conversation")
    private static let holdEnglishFinal = ProcessInfo.processInfo.arguments.contains("-mural-ui-wait-english-final")
    private static let providerRecovery = ProcessInfo.processInfo.arguments.contains("-mural-ui-provider-recovery")
    private static let keychainUnavailable = ProcessInfo.processInfo.arguments.contains("-mural-ui-keychain-unavailable")
    private static let providerSetup = ProcessInfo.processInfo.arguments.contains("-mural-ui-provider-setup")
    private static let historyRecovery = ProcessInfo.processInfo.arguments.contains("-mural-ui-history-recovery")
    private static let historyPreferenceReview = ProcessInfo.processInfo.arguments.contains("-mural-ui-history-preference-review")
    private static var namespace: String {
        if historyRecovery { return "mural.simulator.history-recovery-tests" }
        if providerSetup { return "mural.simulator.provider-setup-tests" }
        if keychainUnavailable { return "mural.simulator.keychain-tests" }
        return providerRecovery ? "mural.simulator.provider-recovery-tests" : "mural.simulator.conversation-tests"
    }
    private var providerIsReady = false
    private var delayNextProbe = ProcessInfo.processInfo.arguments.contains("-mural-ui-delay-first-probe")
    private struct Line {
        let source, target: ConversationLanguage
        let partial, preview, finalText, translation: String
    }
    private static let lines = [
        ProcessInfo.processInfo.arguments.contains("-mural-ui-long-original")
            ? Line(source: .en, target: .zh, partial: "Two tickets", preview: "两张票", finalText: "Two tickets, please.\nFor tomorrow.\nOne adult.\nOne child.\nBoth one way.\nNo bags.", translation: "请给我一大一小两张明天的单程票，不带行李。")
            : Line(source: .en, target: .zh, partial: "Two tickets", preview: "两张票", finalText: "Two tickets, please.", translation: "请给我两张票。"),
        Line(source: .zh, target: .en, partial: "明天下午", preview: "Tomorrow afternoon", finalText: "明天下午三点。", translation: "Tomorrow at three in the afternoon.")
    ]
    private var finishInput: (() -> Void)?
    var permissionStep: SpeechPermissionStep { .granted }
    var inputRoute: CaptureInputRoute { CaptureInputRoute([("simulated-mic", .builtInMic)]) }
    private(set) var outputRoute = ProcessInfo.processInfo.arguments.contains("-mural-ui-headphones-disconnect-on-play")
        ? TurnOutputRoute([("silent-headphones", .headphones)]) : TurnOutputRoute([("silent-simulator", .builtInSpeaker)])
    var onEnd: ((AVSpeechUtterance, TurnSpeechEnd) -> Void)?

    static func makeModel() -> TranslationViewModel {
        let defaults = UserDefaults(suiteName: namespace)!
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(namespace, isDirectory: true)
        let fresh = !ProcessInfo.processInfo.arguments.contains("-mural-ui-reopen")
        if fresh && historyRecovery {
            let first = TranslationRecord(sourceLanguage: "英语", targetLanguage: "中文", sourceText: "Platform two", translatedText: "二号站台")
            let second = TranslationRecord(id: first.id, sourceLanguage: "英语", targetLanguage: "中文", sourceText: "Last train", translatedText: "末班车", isFavorite: true)
            let file = directory.appendingPathComponent("history-v1.json")
            do {
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
                defaults.set(try JSONEncoder().encode([first, second]), forKey: TranslationHistoryFile.legacyKey)
            } catch { preconditionFailure("Cannot initialize the simulator history recovery fixture") }
        }
        if fresh && historyPreferenceReview { defaults.set("unknown", forKey: TranslationStore.historyPreferenceKey) }
        let store = TranslationStore(defaults: defaults, historyDirectory: directory)
        if fresh {
            if !historyRecovery { store.deleteAll() }
            if providerSetup {
                do { try TranslationKeychain.remove(service: namespace) }
                catch { preconditionFailure("Cannot reset the simulator setup fixture") }
                store.configuration = TranslationConfiguration(baseURL: "https://setup.invalid/v1", sourceLanguage: "英语", targetLanguage: "中文")
            } else {
                store.configuration = TranslationConfiguration(sourceLanguage: "英语", targetLanguage: "中文", service: .system)
            }
            store.speechPreferences = SpeechPreferences()
            if !historyPreferenceReview { store.keepsHistory = true }
        }
        let fixture = SimulatorConversation()
        if keychainUnavailable {
            var config = TranslationConfiguration(baseURL: "https://fixture.invalid/v1", sourceLanguage: "英语", targetLanguage: "中文", service: .custom)
            config.approvedEndpoint = config.endpointURL?.absoluteString
            store.configuration = config
            return TranslationViewModel(store: store, api: fixture, recognizer: fixture, speechOutput: fixture, credentialService: namespace, credentialReader: { _, _ in (.unavailable, nil) })
        }
        let model = TranslationViewModel(store: store, api: fixture, recognizer: fixture, finalResultTimeout: holdEnglishFinal ? .seconds(6) : .seconds(2), speechOutput: fixture, credentialService: namespace)
        if providerRecovery {
            do { try model.configureProvider(baseURL: "https://recovery.invalid/v1", model: "fixture", key: UUID().uuidString) }
            catch { preconditionFailure("Cannot initialize the simulator provider fixture") }
        }
        return model
    }

    func requestAccess() async -> SpeechPermissionIssue? { nil }

    func start(locale: Locale, onDeviceOnly: Bool, receive: @escaping @MainActor @Sendable (SpeechCaptureEvent) -> Void) throws -> Set<String> {
        guard onDeviceOnly, let line = Self.lines.first(where: { $0.source.rawValue == locale.language.languageCode?.identifier }) else { throw CocoaError(.featureUnsupported) }
        if line.source == .en, ProcessInfo.processInfo.arguments.contains("-mural-ui-unavailable-english-mic") { throw CocoaError(.featureUnsupported) }
        finishInput = { if line.source != .en || !Self.holdEnglishFinal { receive(.final(line.finalText)) } }
        receive(.audioReady)
        if !ProcessInfo.processInfo.arguments.contains("-mural-ui-no-partial") { receive(.partial(line.partial)) }
        return inputRoute.portIDs
    }

    func endInput() {
        let finish = finishInput
        finishInput = nil
        finish?()
    }
    func cancel() { finishInput = nil }
    func discardCaptureAfterMediaReset() { finishInput = nil }

    static func translation(for request: DeviceTranslationRequest) -> Result<TurnTranslation, Error> {
        if #available(iOS 18, *), !request.requiresInstalledPack, request.text == "OK", request.pair.target.languageCode?.identifier == "zh" {
            if request.pair.source == nil { return .failure(TranslationError.unableToIdentifyLanguage) }
            if request.pair.source?.languageCode?.identifier == "en" { return .success(TurnTranslation("好")) }
        }
        guard let line = lines.first(where: { line in
            line.target.rawValue == request.pair.target.languageCode?.identifier &&
                (line.source.rawValue == request.pair.source?.languageCode?.identifier ||
                 (request.pair.source == nil && !request.requiresInstalledPack && line.finalText == request.text))
        }) else { return .failure(CocoaError(.featureUnsupported)) }
        if request.requiresInstalledPack, request.text == line.partial { return .success(TurnTranslation(line.preview)) }
        if !request.requiresInstalledPack, request.text == line.finalText { return .success(TurnTranslation(line.translation)) }
        return .failure(CocoaError(.featureUnsupported))
    }

    func preparePlayback(for turn: TranslationRecord, preferences: SpeechPreferences) throws -> AVSpeechUtterance {
        guard Self.lines.contains(where: { $0.target.title == turn.targetLanguage && $0.translation == turn.translatedText }) else { throw TurnSpeechError.unavailableOutput }
        outputRoute = TurnOutputRoute([("silent-simulator", .builtInSpeaker)])
        return AVSpeechUtterance(string: turn.translatedText)
    }
    func speak(_ utterance: AVSpeechUtterance) {}
    func stop() {}
    func releaseAudio() {}
    func discardPlaybackAfterMediaReset() {}

    func fetchModels(configuration: TranslationConfiguration, apiKey: String) async throws -> [String] { throw CocoaError(.featureUnsupported) }
    func translate(text: String, configuration: TranslationConfiguration, apiKey: String?, onPartial: TranslationPartialHandler?) async throws -> String {
        if Self.providerSetup {
            guard configuration.service == .custom, configuration.hasApprovedEndpoint,
                  configuration.endpointURL?.host == "setup.invalid", apiKey?.isEmpty == false,
                  let line = Self.lines.first(where: { $0.finalText == text }) else { throw CocoaError(.featureUnsupported) }
            return line.translation
        }
        guard Self.providerRecovery else { throw CocoaError(.featureUnsupported) }
        if text == "请仅回复 OK。" {
            if delayNextProbe {
                delayNextProbe = false
                try await Task.sleep(for: .seconds(30))
            }
            providerIsReady = true
            return "OK"
        }
        guard providerIsReady else { throw TranslationAPIError(message: "接口拒绝了请求，请检查权限或模型访问权。", recovery: .checkProvider) }
        guard let line = Self.lines.first(where: { $0.finalText == text }) else { throw CocoaError(.featureUnsupported) }
        return line.translation
    }
}
#endif
