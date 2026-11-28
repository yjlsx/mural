import Foundation

/// Configuration for the original learning protocols, separate from translation.
/// Credentials remain in the application Keychain, never in this value.
public struct LearningAPIConfiguration: Codable, Equatable, Sendable {
    public var baseURL: String
    public var assessmentModel: String
    public var liveModel: String

    public init(baseURL: String = "https://api.openai.com/v1", assessmentModel: String = "gpt-5.6-luna", liveModel: String = "gpt-live-1") {
        self.baseURL = baseURL
        self.assessmentModel = assessmentModel
        self.liveModel = liveModel
    }

    public var normalizedBaseURL: URL? {
        TranslationConfiguration(baseURL: baseURL).normalizedBaseURL
    }
    public var responsesURL: URL? { normalizedBaseURL?.appendingPathComponent("responses") }
    public func requiresCredentialReuseConfirmation(from previous: Self, hasStoredKey: Bool, replacementKey: String) -> Bool {
        hasStoredKey && replacementKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        normalizedBaseURL != previous.normalizedBaseURL
    }
    public var liveSessionsURL: URL? { normalizedBaseURL?.appendingPathComponent("live/sessions") }
    public var isValid: Bool {
        normalizedBaseURL != nil &&
        !assessmentModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
        !liveModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
