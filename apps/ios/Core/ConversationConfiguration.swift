import Foundation

public enum ConversationLanguage: String, CaseIterable, Codable, Hashable, Sendable {
    case zh, en, ja, ko, fr, de, es, ru, pt, it, ar, hi, th, vi

    public init?(serviceCode: String) { self.init(rawValue: serviceCode) }

    public static func displayName(for locale: Locale) -> String {
        guard let code = locale.language.languageCode?.identifier else { return locale.identifier }
        return Self(rawValue: code)?.title ?? Locale(identifier: "zh-Hans").localizedString(forLanguageCode: code) ?? code
    }

    public var title: String {
        switch self {
        case .zh: "中文"
        case .en: "英语"
        case .ja: "日语"
        case .ko: "韩语"
        case .fr: "法语"
        case .de: "德语"
        case .es: "西班牙语"
        case .ru: "俄语"
        case .pt: "葡萄牙语"
        case .it: "意大利语"
        case .ar: "阿拉伯语"
        case .hi: "印地语"
        case .th: "泰语"
        case .vi: "越南语"
        }
    }

    public var translationLocaleIdentifier: String { rawValue == "zh" ? "zh-Hans" : rawValue }

    public static func microphoneMatchesTarget(_ locale: Locale, target: String) -> Bool {
        let spoken = locale.language
        guard let code = spoken.languageCode?.identifier, let language = Self(rawValue: code), language.title == target else { return false }
        let written = Locale.Language(identifier: language.translationLocaleIdentifier)
        let spokenScript = Locale.Language(identifier: spoken.maximalIdentifier).script
        return spokenScript != nil && spokenScript == Locale.Language(identifier: written.maximalIdentifier).script
    }

    public var speechLocaleIdentifier: String {
        switch self {
        case .zh: "zh-CN"
        case .en: "en-US"
        case .ja: "ja-JP"
        case .ko: "ko-KR"
        case .fr: "fr-FR"
        case .de: "de-DE"
        case .es: "es-ES"
        case .ru: "ru-RU"
        case .pt: "pt-BR"
        case .it: "it-IT"
        case .ar: "ar-SA"
        case .hi: "hi-IN"
        case .th: "th-TH"
        case .vi: "vi-VN"
        }
    }
}

public struct RealtimeSpeechConfiguration: Codable, Equatable, Sendable {
    public var webSocketURL: String
    public var model: String

    public init(webSocketURL: String = "wss://stt-rt.soniox.com/transcribe-websocket", model: String = "stt-rt-v5") {
        self.webSocketURL = webSocketURL
        self.model = model
    }

    public var validatedURL: URL? {
        let value = webSocketURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: value), url.scheme?.lowercased() == "wss",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
        return url
    }

    public var isValid: Bool {
        validatedURL != nil && !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

public struct ConversationVoiceSettings: Codable, Equatable, Sendable {
    public var voiceIdentifier: String?
    public var rate: SpeechRate

    public init(voiceIdentifier: String? = nil, rate: SpeechRate = .normal) {
        self.voiceIdentifier = voiceIdentifier
        self.rate = rate
    }
}

public struct ConversationPreferences: Codable, Equatable, Sendable {
    public var receiverLanguages: [ConversationLanguage]
    public var playbackLanguage: ConversationLanguage?
    public var voices: [String: ConversationVoiceSettings]

    public init(receiverLanguages: [ConversationLanguage] = [.zh, .en], playbackLanguage: ConversationLanguage? = .zh, voices: [String: ConversationVoiceSettings] = [:]) {
        self.receiverLanguages = receiverLanguages
        self.playbackLanguage = playbackLanguage
        self.voices = voices
    }

    public var distinctReceiverLanguages: [ConversationLanguage] {
        var seen = Set<ConversationLanguage>()
        return receiverLanguages.filter { seen.insert($0).inserted }
    }

    public var isValid: Bool {
        let languages = distinctReceiverLanguages
        return (2...3).contains(languages.count) && (playbackLanguage == nil || languages.contains(playbackLanguage!))
    }

    public func targets(for serviceCode: String?) -> [ConversationLanguage] {
        guard let serviceCode, let source = ConversationLanguage(serviceCode: serviceCode) else { return [] }
        return distinctReceiverLanguages.filter { $0 != source }
    }
}
