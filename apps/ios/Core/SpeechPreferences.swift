import Foundation

public enum SpeechRate: String, CaseIterable, Codable, Equatable, Sendable {
    case slow
    case normal
    case fast

    public var title: String {
        switch self {
        case .slow: "慢速"
        case .normal: "正常"
        case .fast: "快速"
        }
    }

    /// Values are deliberately kept as a preference-level scale. AVFoundation
    /// maps this to its Float speech-rate range in the app target.
    public var value: Double {
        switch self {
        case .slow: 0.38
        case .normal: 0.50
        case .fast: 0.62
        }
    }

    public var providerSpeed: Double {
        switch self {
        case .slow: 0.85
        case .normal: 1.0
        case .fast: 1.18
        }
    }
}

public enum SpeechEngine: String, CaseIterable, Codable, Equatable, Sendable {
    case system
    case provider

    public var title: String {
        switch self {
        case .system: "本机声音"
        case .provider: "AI 拟真声音"
        }
    }
}

public enum SpeechPitch: String, CaseIterable, Codable, Equatable, Sendable {
    case warm
    case natural
    case bright

    public var title: String {
        switch self {
        case .warm: "沉稳"
        case .natural: "自然"
        case .bright: "清亮"
        }
    }

    public var multiplier: Double {
        switch self {
        case .warm: 0.90
        case .natural: 1.00
        case .bright: 1.12
        }
    }
}

public struct ProviderSpeechVoice: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let subtitle: String

    public static let defaultID = "nova"
    public static let defaultModel = "tts-1"
    public static let recommendedModels: [String] = ["tts-1", "tts-1-hd", "gpt-4o-mini-tts"]

    public static let presets: [ProviderSpeechVoice] = [
        ProviderSpeechVoice(id: "nova", title: "Nova", subtitle: "活泼清晰 · 女声"),
        ProviderSpeechVoice(id: "shimmer", title: "Shimmer", subtitle: "温柔清亮 · 女声"),
        ProviderSpeechVoice(id: "coral", title: "Coral", subtitle: "温暖亲切 · 女声"),
        ProviderSpeechVoice(id: "alloy", title: "Alloy", subtitle: "自然均衡 · 中性"),
        ProviderSpeechVoice(id: "sage", title: "Sage", subtitle: "知性柔和 · 舒缓"),
        ProviderSpeechVoice(id: "echo", title: "Echo", subtitle: "温和自然 · 男声"),
        ProviderSpeechVoice(id: "ash", title: "Ash", subtitle: "干练清晰 · 男声"),
        ProviderSpeechVoice(id: "onyx", title: "Onyx", subtitle: "低沉稳重 · 男声"),
        ProviderSpeechVoice(id: "fable", title: "Fable", subtitle: "富有表现力 · 叙事"),
        ProviderSpeechVoice(id: "ballad", title: "Ballad", subtitle: "轻柔抒情 · 温和"),
        ProviderSpeechVoice(id: "verse", title: "Verse", subtitle: "节奏明快 · 清晰")
    ]

    public static func displayName(for id: String) -> String {
        presets.first(where: { $0.id.caseInsensitiveCompare(id) == .orderedSame })?.title ?? id
    }
}

public struct SpeechPreferences: Codable, Equatable, Sendable {
    private enum VoiceChoice: Codable, Equatable, Sendable { case system, installed(String, locale: String?) }
    private var languageVoices: [String: VoiceChoice]?
    private var autoFinishPause: Bool?
    private var storedEngine: SpeechEngine?
    private var storedPitch: SpeechPitch?
    private var storedProviderVoice: String?
    private var storedProviderSpeechModel: String?
    public var autoSpeak: Bool
    public var voiceIdentifier: String?
    public var rate: SpeechRate
    public var automaticMicrophoneLanguage: ConversationLanguage?

    public var autoFinishOnPause: Bool {
        get { autoFinishPause == true }
        set { autoFinishPause = newValue ? true : nil }
    }

    public var engine: SpeechEngine {
        get { storedEngine ?? .system }
        set { storedEngine = newValue == .system ? nil : newValue }
    }

    public var pitch: SpeechPitch {
        get { storedPitch ?? .natural }
        set { storedPitch = newValue == .natural ? nil : newValue }
    }

    public var providerVoice: String {
        get {
            let trimmed = storedProviderVoice?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? ProviderSpeechVoice.defaultID : trimmed
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            storedProviderVoice = (trimmed.isEmpty || trimmed == ProviderSpeechVoice.defaultID) ? nil : trimmed
        }
    }

    public var providerSpeechModel: String {
        get {
            let trimmed = storedProviderSpeechModel?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? ProviderSpeechVoice.defaultModel : trimmed
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            storedProviderSpeechModel = (trimmed.isEmpty || trimmed == ProviderSpeechVoice.defaultModel) ? nil : trimmed
        }
    }

    public init(autoSpeak: Bool = false, voiceIdentifier: String? = nil, rate: SpeechRate = .normal, automaticMicrophoneLanguage: ConversationLanguage? = nil, autoFinishOnPause: Bool = false) {
        self.autoSpeak = autoSpeak
        self.voiceIdentifier = voiceIdentifier
        self.rate = rate
        self.automaticMicrophoneLanguage = automaticMicrophoneLanguage
        self.autoFinishPause = autoFinishOnPause ? true : nil
    }

    public func preferredVoice(for language: ConversationLanguage) -> String? {
        switch languageVoices?[language.rawValue] {
        case .installed(let identifier, _): identifier
        case .system: nil
        case nil: voiceIdentifier
        }
    }

    public func hasChosenVoice(for language: ConversationLanguage) -> Bool {
        if case .installed = languageVoices?[language.rawValue] { return true }
        return false
    }

    public func preferredVoiceLocale(for language: ConversationLanguage) -> String? {
        guard case .installed(_, let locale) = languageVoices?[language.rawValue] else { return nil }
        return locale
    }

    public mutating func selectVoice(_ identifier: String?, for language: ConversationLanguage, locale: String? = nil) {
        var choices = languageVoices ?? [:]
        choices[language.rawValue] = identifier.map { .installed($0, locale: locale) } ?? .system
        languageVoices = choices
    }

    public func recognitionLocale(for source: String, deviceLocale: Locale = .current) -> Locale? {
        if source == "自动识别" {
            return automaticMicrophoneLanguage.map { Locale(identifier: $0.speechLocaleIdentifier) } ?? deviceLocale
        }
        return ConversationLanguage.allCases.first { $0.title == source }.map { Locale(identifier: $0.speechLocaleIdentifier) }
    }
}
