import Foundation

public struct ProviderSettingsDraft {
    public enum SaveAction: Equatable { case update, authorize(URL), reauthorize(URL) }

    public private(set) var address: String
    public var modelName: String
    public var enteredKey = ""
    public var usesModelDefaultTemperature: Bool
    public var usesConversationContext: Bool

    public init(_ saved: TranslationConfiguration) {
        address = saved.baseURL
        modelName = saved.model
        usesModelDefaultTemperature = saved.usesModelDefaultTemperature == true
        usesConversationContext = saved.usesConversationContext == true
    }

    private func trimmed(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var candidate: TranslationConfiguration { TranslationConfiguration(baseURL: address, model: modelName) }
    private var newKey: String { trimmed(enteredKey) }
    public var hasInvalidKey: Bool { newKey.contains(where: \.isWhitespace) }
    public var modelsURL: URL? { candidate.modelsURL }
    public var addressIssue: TranslationConfiguration.AddressIssue? {
        if case .failure(let issue) = candidate.validatedBaseURL { return issue }
        return nil
    }

    public mutating func changeAddress(to value: String) {
        guard address != value else { return }
        let oldURL = modelsURL
        address = value
        if oldURL == nil || oldURL != modelsURL { enteredKey = "" }
    }

    public func hasChanges(from saved: TranslationConfiguration) -> Bool {
        !newKey.isEmpty || trimmed(address) != trimmed(saved.baseURL) || trimmed(modelName) != trimmed(saved.model) ||
            usesModelDefaultTemperature != (saved.usesModelDefaultTemperature == true) ||
            usesConversationContext != (saved.usesConversationContext == true)
    }

    public func matchesSavedEndpoint(_ saved: TranslationConfiguration, hasBoundKey: Bool) -> Bool {
        guard hasBoundKey, let endpoint = candidate.endpointURL else { return false }
        return endpoint.absoluteString == saved.endpointURL?.absoluteString
    }

    public func canReuseKey(from saved: TranslationConfiguration, hasBoundKey: Bool) -> Bool {
        saved.hasApprovedEndpoint && matchesSavedEndpoint(saved, hasBoundKey: hasBoundKey)
    }

    public func saveAction(from saved: TranslationConfiguration, hasBoundKey: Bool) -> SaveAction? {
        guard candidate.isValid, let endpoint = candidate.endpointURL, !hasInvalidKey else { return nil }
        if !newKey.isEmpty { return .authorize(endpoint) }
        guard matchesSavedEndpoint(saved, hasBoundKey: hasBoundKey) else { return nil }
        if !saved.hasApprovedEndpoint { return .reauthorize(endpoint) }
        return hasChanges(from: saved) ? .update : nil
    }

    public func canFetchModels(from saved: TranslationConfiguration, hasBoundKey: Bool) -> Bool {
        modelsURL != nil && !hasInvalidKey && (!newKey.isEmpty || canReuseKey(from: saved, hasBoundKey: hasBoundKey))
    }
}
