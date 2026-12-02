import Foundation

public enum TranslationService: String, Codable, Hashable, Sendable {
    case system, custom
}

public enum ProviderSpeechMode: String, CaseIterable, Codable, Equatable, Sendable {
    case live = "边说边译"
    case finalOnly = "仅翻译定稿"
}

public struct TranslationConfiguration: Codable, Equatable, Sendable {
    public static let maximumInputCharacters = 5_000

    public var baseURL: String
    public var model: String
    public var sourceLanguage: String
    public var targetLanguage: String
    public var temperature: Double
    public var service: TranslationService?
    public var approvedEndpoint: String?
    public var providerSpeechMode: ProviderSpeechMode?
    public var usesModelDefaultTemperature: Bool?
    public var usesConversationContext: Bool?

    public init(
        baseURL: String = "https://api.openai.com/v1",
        model: String = "gpt-4o-mini",
        sourceLanguage: String = "中文",
        targetLanguage: String = "英语",
        temperature: Double = 0.2,
        service: TranslationService? = nil
    ) {
        self.baseURL = baseURL
        self.model = model
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.temperature = temperature
        self.service = service
    }

    public var hasApprovedEndpoint: Bool {
        guard let approvedEndpoint else { return false }
        return isValid && endpointURL?.absoluteString == approvedEndpoint
    }

    public var requestTemperature: Double? {
        usesModelDefaultTemperature == true ? nil : min(2, max(0, temperature))
    }

    public var migratingLegacyProxy: Self {
        guard normalizedBaseURL?.host?.lowercased() == "mural-translation-proxy.workers.dev" else { return self }
        var updated = self
        updated.baseURL = TranslationConfiguration().baseURL
        updated.service = nil
        updated.approvedEndpoint = nil
        updated.providerSpeechMode = nil
        return updated
    }

    public enum AddressIssue: Error, Equatable {
        case missing, invalidURL, credentialsOrParameters, insecureHTTP

        public var guidance: String {
            switch self {
            case .missing: "请输入服务商提供的 Base URL，保留版本路径（如 /v1）。"
            case .invalidURL: "请输入含 https:// 或 http:// 的完整接口地址，检查主机名，并移除地址内的空格、换行或反斜杠。"
            case .credentialsOrParameters: "请移除地址中的登录信息、查询参数或 # 片段。API Key 只填在下方密钥栏。"
            case .insecureHTTP: "公网接口必须使用 HTTPS。只有本机或局域网地址可以使用未加密的 HTTP。"
            }
        }
    }

    public var validatedBaseURL: Result<URL, AddressIssue> {
        let raw = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return .failure(.missing) }
        guard !raw.contains(where: \.isWhitespace), !raw.contains("\\"),
              let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http", let host = url.host, !host.isEmpty else { return .failure(.invalidURL) }
        guard url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return .failure(.credentialsOrParameters) }
        guard scheme == "https" || Self.isLocalNetworkHost(host) else { return .failure(.insecureHTTP) }
        let hadEmptyPath = url.path.isEmpty || url.path == "/"
        var value = raw
        while value.last == "/" { value.removeLast() }
        for suffix in ["/chat/completions", "/models", "/responses"] {
            if value.hasSuffix(suffix), URL(string: value)?.path.hasSuffix(suffix) == true {
                value.removeLast(suffix.count)
                while value.last == "/" { value.removeLast() }
                break
            }
        }
        guard var base = URL(string: value) else { return .failure(.invalidURL) }
        if hadEmptyPath {
            base = base.appendingPathComponent("v1")
        }
        return .success(base)
    }

    public var normalizedBaseURL: URL? { try? validatedBaseURL.get() }

    public var endpointURL: URL? {
        guard let base = normalizedBaseURL else { return nil }
        return base.appendingPathComponent("chat/completions")
    }

    public var modelsURL: URL? { normalizedBaseURL?.appendingPathComponent("models") }

    public var speechURL: URL? { normalizedBaseURL?.appendingPathComponent("audio/speech") }

    public mutating func selectSourceLanguage(_ language: String) {
        if targetLanguage == language {
            targetLanguage = sourceLanguage == "自动识别" ? (language == "中文" ? "英语" : "中文") : sourceLanguage
        }
        sourceLanguage = language
    }

    public mutating func selectTargetLanguage(_ language: String) {
        guard language != "自动识别" else { return }
        if sourceLanguage == language { sourceLanguage = targetLanguage }
        targetLanguage = language
    }

    public var isValid: Bool {
        endpointURL != nil && !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !sourceLanguage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !targetLanguage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public var swappedLanguages: TranslationConfiguration {
        guard sourceLanguage != "自动识别", targetLanguage != "自动识别" else { return self }
        var swapped = self
        swapped.sourceLanguage = targetLanguage
        swapped.targetLanguage = sourceLanguage
        return swapped
    }

    private static func isLocalNetworkHost(_ host: String) -> Bool {
        let normalized = host.lowercased()
        if normalized == "localhost" || normalized == "127.0.0.1" || normalized == "::1" || normalized.hasSuffix(".local") { return true }
        let parts = normalized.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4, parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }) else { return false }
        let octets = parts.compactMap { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) else { return false }
        return octets[0] == 10 || (octets[0] == 172 && (16...31).contains(octets[1])) ||
            (octets[0] == 192 && octets[1] == 168) || (octets[0] == 169 && octets[1] == 254)
    }
}
