import SwiftUI
import Translation
import MuralCore

struct DeviceLanguagePair: Hashable {
    let source: Locale.Language?
    let target: Locale.Language

    init?(configuration: TranslationConfiguration, previewLocale: Locale? = nil) {
        func language(_ name: String) -> Locale.Language? {
            guard let language = ConversationLanguage.allCases.first(where: { $0.title == name }) else { return nil }
            return Locale.Language(identifier: language.translationLocaleIdentifier)
        }
        guard let target = language(configuration.targetLanguage), configuration.sourceLanguage != configuration.targetLanguage else { return nil }
        let source = language(configuration.sourceLanguage)
        guard source != nil || configuration.sourceLanguage == "自动识别" else { return nil }
        if source == nil, let previewLocale, ConversationLanguage.microphoneMatchesTarget(previewLocale, target: configuration.targetLanguage) { return nil }
        self.source = source ?? previewLocale?.language
        self.target = target
    }
}

struct DeviceTranslationRequest: Identifiable {
    let id: UUID
    let text: String
    let pair: DeviceLanguagePair
    let requiresInstalledPack: Bool

    init?(id: UUID, text: String, configuration: TranslationConfiguration, previewLocale: Locale? = nil) {
        guard let pair = DeviceLanguagePair(configuration: configuration, previewLocale: previewLocale) else { return nil }
        self.id = id
        self.text = text
        self.pair = pair
        self.requiresInstalledPack = previewLocale != nil
    }
}

struct TurnTranslation: Sendable {
    let text: String
    let reportedSource: ConversationLanguage?

    init(_ text: String, sourceLanguage: Locale.Language? = nil) {
        self.text = text
        reportedSource = (sourceLanguage?.languageCode?.identifier.lowercased()).flatMap(ConversationLanguage.init(rawValue:))
    }
}

enum DeviceTranslationFeedback: Equatable {
    case cancelled, failure(String, recovery: TurnRecovery = .retryTranslation)

    init(error: Error) {
        if error is CancellationError || (error as? CocoaError)?.code == .userCancelled || (error as? URLError)?.code == .cancelled {
            self = .cancelled
            return
        }
        #if compiler(>=6.2)
        if #available(iOS 26, *), TranslationError.alreadyCancelled ~= error {
            self = .cancelled
            return
        }
        #endif
        if #available(iOS 18, *), TranslationError.unableToIdentifyLanguage ~= error {
            self = .failure("无法判断原文语言。请选定原文语言后再翻译。", recovery: .chooseSourceLanguage)
            return
        }
        if #available(iOS 18, *), TranslationError.unsupportedSourceLanguage ~= error {
            self = .failure("系统不支持此原文语言。请选择其他原文语言。", recovery: .chooseSourceLanguage)
            return
        }
        if #available(iOS 18, *), TranslationError.unsupportedTargetLanguage ~= error {
            self = .failure("系统不支持此目标语言。请选择其他目标语言。", recovery: .chooseTargetLanguage)
            return
        }
        if #available(iOS 18, *), TranslationError.unsupportedLanguagePairing ~= error {
            self = .failure("系统不支持这个翻译方向。请选择其他原文语言或目标语言。", recovery: .changeLanguagePair)
            return
        }
        #if compiler(>=6.2)
        if #available(iOS 26, *), TranslationError.notInstalled ~= error {
            self = .failure("所需语言包尚未就绪。请连接网络，在「设置 → 会话语言包」检查翻译方向并准备语言包。")
            return
        }
        #endif
        self = .failure("本机翻译未完成。请到「设置 → 会话语言包」检查语言包；首次下载需要联网。原文已保留。")
    }
}

enum DevicePreviewUnavailable: Error, Equatable {
    case needsLanguagePack, unsupportedPair, unknown

    init?(error: Error) {
        if let reason = error as? Self {
            self = reason
            return
        }
        #if compiler(>=6.2)
        if #available(iOS 26, *), TranslationError.notInstalled ~= error {
            self = .needsLanguagePack
            return
        }
        #endif
        if #available(iOS 18, *), TranslationError.unsupportedSourceLanguage ~= error || TranslationError.unsupportedTargetLanguage ~= error || TranslationError.unsupportedLanguagePairing ~= error {
            self = .unsupportedPair
            return
        }
        return nil
    }

    var message: String {
        switch self {
        case .needsLanguagePack: "此语言对的离线包尚未安装；说完后可按系统提示下载，再翻译整句。"
        case .unsupportedPair: "系统不支持这个字幕语言对；可以结束本段后更换语言。"
        case .unknown: "暂时无法确认离线语言包是否可用，本段不再更新翻译，仍可继续说话。"
        }
    }
}

@available(iOS 18.0, *)
struct DeviceTranslationJob: View {
    let request: DeviceTranslationRequest
    let finish: @MainActor (DeviceTranslationRequest, Result<TurnTranslation, Error>) -> Void
    #if compiler(>=6.2)
    @State private var installedSession: TranslationSession?
    #endif
    @State private var verifiedInstalledPack = false

    @ViewBuilder var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26, *), request.requiresInstalledPack, let source = request.pair.source {
            Color.clear.task { @MainActor in
                guard !Task.isCancelled else { return }
                let session = TranslationSession(installedSource: source, target: request.pair.target)
                installedSession = session
                await translate(using: session)
            }.onDisappear {
                installedSession?.cancel()
                installedSession = nil
            }
        } else {
            standardTaskBody
        }
        #else
        standardTaskBody
        #endif
    }

    @ViewBuilder private var standardTaskBody: some View {
        if request.requiresInstalledPack {
            if verifiedInstalledPack {
                Color.clear.translationTask(source: request.pair.source, target: request.pair.target) { session in
                    await translate(using: session)
                }
            } else {
                Color.clear.task { @MainActor in
                    await verifyInstalledPackBeforeTask()
                }
            }
        } else {
            Color.clear.translationTask(source: request.pair.source, target: request.pair.target) { session in
                await translate(using: session)
            }
        }
    }

    @MainActor private func verifyInstalledPackBeforeTask() async {
        do {
            try Task.checkCancellation()
            guard let source = request.pair.source else { throw DevicePreviewUnavailable.unknown }
            switch await LanguageAvailability().status(from: source, to: request.pair.target) {
            case .installed:
                try Task.checkCancellation()
                verifiedInstalledPack = true
            case .supported: throw DevicePreviewUnavailable.needsLanguagePack
            case .unsupported: throw DevicePreviewUnavailable.unsupportedPair
            @unknown default: throw DevicePreviewUnavailable.unknown
            }
        } catch {
            finish(request, .failure(error))
        }
    }

    @MainActor private func translate(using session: TranslationSession) async {
        do {
            try Task.checkCancellation()
            let response = try await session.translate(request.text)
            try Task.checkCancellation()
            finish(request, .success(TurnTranslation(response.targetText, sourceLanguage: response.sourceLanguage)))
        } catch {
            finish(request, .failure(error))
        }
    }
}
