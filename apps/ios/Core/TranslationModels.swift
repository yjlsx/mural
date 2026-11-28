import Foundation

public struct TranslationRecord: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let sourceLanguage: String
    private let reportedSourceCode: String?
    public let targetLanguage: String
    public let sourceText: String
    public let translatedText: String
    public let createdAt: Date
    public var isFavorite: Bool

    public var effectiveSourceLanguage: String {
        guard sourceLanguage == "自动识别", let reportedSourceCode,
              let language = ConversationLanguage(rawValue: reportedSourceCode), language.title != targetLanguage else { return sourceLanguage }
        return language.title
    }

    public init(id: UUID = UUID(), sourceLanguage: String, targetLanguage: String, sourceText: String, translatedText: String, createdAt: Date = .now, isFavorite: Bool = false, reportedSource: ConversationLanguage? = nil) {
        self.id = id; self.sourceLanguage = sourceLanguage; self.targetLanguage = targetLanguage
        self.reportedSourceCode = sourceLanguage == "自动识别" && reportedSource?.title != targetLanguage ? reportedSource?.rawValue : nil
        self.sourceText = sourceText; self.translatedText = translatedText; self.createdAt = createdAt; self.isFavorite = isFavorite
    }
}

public enum TranslationMode: String, CaseIterable, Codable, Hashable, Sendable {
    case live
    case text
    case twoPerson

    public var title: String {
        switch self {
        case .live: "实时翻译"
        case .text: "文字翻译"
        case .twoPerson: "双人对话"
        }
    }

    public static var userSelectable: [TranslationMode] { [.live, .text] }
}

public enum ConversationSpeaker: String, CaseIterable, Codable, Hashable, Sendable {
    case a
    case b

    public var title: String { self == .a ? "A 方" : "B 方" }
}

public struct TwoPersonPreferences: Codable, Equatable, Sendable {
    public var speakerALanguage: String
    public var speakerBLanguage: String
    public var speakerAVoiceIdentifier: String?
    public var speakerBVoiceIdentifier: String?
    public var speakerARate: SpeechRate
    public var speakerBRate: SpeechRate
    public var autoAdvance: Bool

    public init(
        speakerALanguage: String = "英语",
        speakerBLanguage: String = "中文",
        speakerAVoiceIdentifier: String? = nil,
        speakerBVoiceIdentifier: String? = nil,
        speakerARate: SpeechRate = .normal,
        speakerBRate: SpeechRate = .normal,
        autoAdvance: Bool = true
    ) {
        self.speakerALanguage = speakerALanguage
        self.speakerBLanguage = speakerBLanguage
        self.speakerAVoiceIdentifier = speakerAVoiceIdentifier
        self.speakerBVoiceIdentifier = speakerBVoiceIdentifier
        self.speakerARate = speakerARate
        self.speakerBRate = speakerBRate
        self.autoAdvance = autoAdvance
    }

    public func language(for speaker: ConversationSpeaker) -> String {
        speaker == .a ? speakerALanguage : speakerBLanguage
    }

    public func voiceIdentifier(for speaker: ConversationSpeaker) -> String? {
        speaker == .a ? speakerAVoiceIdentifier : speakerBVoiceIdentifier
    }

    public func rate(for speaker: ConversationSpeaker) -> SpeechRate {
        speaker == .a ? speakerARate : speakerBRate
    }

    public var isValid: Bool {
        let supported = Set(["中文", "英语", "日语", "韩语", "法语", "德语", "西班牙语", "俄语"])
        return speakerALanguage != speakerBLanguage &&
            supported.contains(speakerALanguage) && supported.contains(speakerBLanguage)
    }

    public func translationConfiguration(for speaker: ConversationSpeaker, provider: TranslationConfiguration) -> TranslationConfiguration {
        var result = provider
        result.sourceLanguage = language(for: speaker)
        result.targetLanguage = language(for: speaker == .a ? .b : .a)
        return result
    }

    /// Speech is played in the other participant's language after this speaker's turn.
    public func outputSpeech(for speaker: ConversationSpeaker, autoSpeak: Bool) -> SpeechPreferences {
        let receiver = speaker == .a ? ConversationSpeaker.b : .a
        return SpeechPreferences(
            autoSpeak: autoSpeak,
            voiceIdentifier: voiceIdentifier(for: receiver),
            rate: rate(for: receiver)
        )
    }
}

public struct TranslationTurn: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let speaker: ConversationSpeaker
    public let sourceLanguage: String
    public let targetLanguage: String
    public let sourceText: String
    public let translatedText: String
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        speaker: ConversationSpeaker,
        sourceLanguage: String,
        targetLanguage: String,
        sourceText: String,
        translatedText: String,
        createdAt: Date = .now
    ) {
        self.id = id
        self.speaker = speaker
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.createdAt = createdAt
    }
}
