import Foundation

public struct ConversationSegmentID: Codable, Hashable, Sendable {
    public let sessionID: UUID
    public let sequence: Int

    public init(sessionID: UUID, sequence: Int) {
        self.sessionID = sessionID
        self.sequence = sequence
    }
}

public struct TranscriptSegment: Codable, Equatable, Sendable {
    public let id: ConversationSegmentID
    public let speakerID: String?
    public let languageCode: String?
    public let text: String
    public let startMS: Int?
    public let endMS: Int?

    public init(id: ConversationSegmentID, speakerID: String?, languageCode: String?, text: String, startMS: Int? = nil, endMS: Int? = nil) {
        self.id = id
        self.speakerID = speakerID
        self.languageCode = languageCode
        self.text = text
        self.startMS = startMS
        self.endMS = endMS
    }
}

public enum ConversationTranslationStatus: String, Codable, Equatable, Sendable {
    case pending, translating, completed, failed, cancelled, manualRequired
}

public struct ConversationTranslation: Codable, Equatable, Sendable {
    public let targetLanguage: ConversationLanguage
    public let status: ConversationTranslationStatus
    public let text: String?
    public let errorMessage: String?

    public init(targetLanguage: ConversationLanguage, status: ConversationTranslationStatus = .pending, text: String? = nil, errorMessage: String? = nil) {
        self.targetLanguage = targetLanguage
        let isComplete = status == .completed && text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
        self.status = status == .completed && !isComplete ? .failed : status
        self.text = isComplete ? text : nil
        self.errorMessage = errorMessage
    }

    private enum CodingKeys: String, CodingKey { case targetLanguage, status, text, errorMessage }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            targetLanguage: try values.decode(ConversationLanguage.self, forKey: .targetLanguage),
            status: try values.decode(ConversationTranslationStatus.self, forKey: .status),
            text: try values.decodeIfPresent(String.self, forKey: .text),
            errorMessage: try values.decodeIfPresent(String.self, forKey: .errorMessage)
        )
    }
}

public struct ConversationTranslationUpdate: Sendable {
    public let targetLanguage: ConversationLanguage
    public let status: ConversationTranslationStatus
    public let text: String?
    public let partialText: String?
    public let errorMessage: String?

    public init(targetLanguage: ConversationLanguage, status: ConversationTranslationStatus, text: String? = nil, partialText: String? = nil, errorMessage: String? = nil) {
        let translation = ConversationTranslation(targetLanguage: targetLanguage, status: status, text: text, errorMessage: errorMessage)
        self.targetLanguage = targetLanguage
        self.status = translation.status
        self.text = translation.text
        self.partialText = status == .translating ? partialText : nil
        self.errorMessage = errorMessage
    }
}

public enum ConversationPlaybackStatus: String, Codable, Equatable, Sendable {
    case notSpoken, queued, speaking, spoken, cancelled
}

public struct ConversationRecord: Codable, Identifiable, Equatable, Sendable {
    public let segment: TranscriptSegment
    public var translations: [ConversationTranslation]
    public var speakerName: String?
    public let createdAt: Date
    public var playbackStatus: ConversationPlaybackStatus
    public var id: ConversationSegmentID { segment.id }

    public init(segment: TranscriptSegment, translations: [ConversationTranslation] = [], speakerName: String? = nil, createdAt: Date = .now, playbackStatus: ConversationPlaybackStatus = .notSpoken) {
        self.segment = segment
        self.translations = translations
        self.speakerName = speakerName
        self.createdAt = createdAt
        self.playbackStatus = playbackStatus
    }
}

public enum ConversationRecordSelection {
    public static func currentSession(_ records: [ConversationRecord], sessionID: UUID?) -> [ConversationRecord] {
        guard let sessionID else { return [] }
        return records
            .filter { $0.id.sessionID == sessionID }
            .sorted { $0.id.sequence < $1.id.sequence }
    }
}
