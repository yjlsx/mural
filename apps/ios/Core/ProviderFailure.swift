import Foundation

public enum ProviderFailureKind: String, Sendable {
    case authentication, modelAccess, quota, rateLimit, unavailable, invalidRequest, unknown
    public static func classify(status: Int, code: String?) -> Self {
        if status == 401 { return .authentication }
        if status == 403 || status == 404 { return .modelAccess }
        if status == 429 { return code == "insufficient_quota" ? .quota : .rateLimit }
        if status == 408 || status >= 500 { return .unavailable }
        if status == 400 || status == 422 { return .invalidRequest }
        return .unknown
    }
}

/// Keeps a provider's safe category and support reference, never its message or response body.
public struct ProviderFailure: LocalizedError, Sendable {
    public let status: Int
    public let code: String?
    public let reference: String?
    public var kind: ProviderFailureKind { .classify(status: status, code: code) }
    public init(status: Int, body: Data = Data(), reference: String? = nil) {
        self.status = status
        let json = body.count <= 16_384 ? (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] : nil
        let code = (json?["error"] as? [String: Any])?["code"] as? String
        self.code = Self.safeCode(code)
        self.reference = Self.safeReference(reference)
    }
    public static func safeCode(_ value: String?) -> String? {
        guard let value, ["invalid_api_key", "insufficient_quota", "rate_limit_exceeded", "model_not_found", "permission_denied", "server_error"].contains(value) else { return nil }
        return value
    }
    public static func safeReference(_ value: String?) -> String? {
        guard let value, !value.isEmpty, value.utf8.count <= 128,
              value.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else { return nil }
        return value
    }
    public var errorDescription: String? {
        let message: String = switch kind {
        case .authentication: "API 密钥未被接受，请在学习设置中检查。"
        case .modelAccess: "无法访问指定模型或接口，请检查模型名称、Base URL 和服务权限。"
        case .quota: "学习服务的 API 余额或配额不足，请检查账单和用量上限。"
        case .rateLimit: "学习服务正在限制请求，请稍候重试；若持续出现，请检查服务限额。"
        case .unavailable: "语音或学习服务暂时不可用，请稍后重试。"
        case .invalidRequest: "服务无法接受此请求，请检查接口兼容性与配置。"
        case .unknown: "服务未能完成请求，请稍后重试。"
        }
        return reference.map { message + "\n\n服务请求编号：" + $0 } ?? message
    }
}
