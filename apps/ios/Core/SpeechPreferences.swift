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
}

public struct SpeechPreferences: Codable, Equatable, Sendable {
    private enum VoiceChoice: Codable, Equatable, Sendable { case system, installed(String, locale: String?) }
    private var languageVoices: [String: VoiceChoice]?
    private var autoFinishPause: Bool?
    public var autoSpeak: Bool
    public var voiceIdentifier: String?
    public var rate: SpeechRate
    public var automaticMicrophoneLanguage: ConversationLanguage?

    public var autoFinishOnPause: Bool {
        get { autoFinishPause == true }
        set { autoFinishPause = newValue ? true : nil }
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
