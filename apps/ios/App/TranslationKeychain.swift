import Foundation
import Security

enum TranslationKeychain {
    private struct ProviderCredential: Codable {
        let endpoint: String
        let key: String
    }

    enum ProviderStatus: Equatable {
        case missing, unavailable, unbound, bound(String)

        var isPresent: Bool {
            switch self { case .bound, .unbound: true; case .missing, .unavailable: false }
        }

        func matches(_ endpoint: URL?) -> Bool {
            guard let endpoint, case .bound(let address) = self else { return false }
            return address == endpoint.absoluteString
        }
    }

    typealias ProviderAccess = (status: ProviderStatus, key: String?)
    typealias ProviderReader = (URL?, String) -> ProviderAccess

    static func providerAccess(for endpoint: URL?, service: String) -> ProviderAccess {
        let result = readData(credential: .translation, service: service)
        return resolveAccess(status: result.status, data: result.data, for: endpoint)
    }

    static func resolveAccess(status: OSStatus, data: Data?, for endpoint: URL?) -> ProviderAccess {
        if status == errSecItemNotFound { return (.missing, nil) }
        guard status == errSecSuccess, let data else { return (.unavailable, nil) }
        guard let credential = try? JSONDecoder().decode(ProviderCredential.self, from: data),
              !credential.key.isEmpty, !credential.key.contains(where: \.isWhitespace) else { return (.unbound, nil) }
        let binding = ProviderStatus.bound(credential.endpoint)
        return (binding, binding.matches(endpoint) ? credential.key : nil)
    }

    static func saveProviderKey(_ rawValue: String, for endpoint: URL, service: String) throws {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(where: \.isWhitespace) else { throw KeychainError.invalid }
        let data = try JSONEncoder().encode(ProviderCredential(endpoint: endpoint.absoluteString, key: value))
        try save(String(decoding: data, as: UTF8.self), service: service)
    }

    enum Credential: String {
        case translation = "api-key"
        case realtimeSpeech = "realtime-speech-key"
        case learning = "learning-api-key"
    }

    private static func query(credential: Credential, service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: credential.rawValue,
         kSecAttrSynchronizable as String: false]
    }

    static func read(credential: Credential = .translation, service: String = "com.mural.translation") -> String? {
        let result = readData(credential: credential, service: service)
        guard result.status == errSecSuccess, let data = result.data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private static func readData(credential: Credential, service: String) -> (status: OSStatus, data: Data?) {
        var request = query(credential: credential, service: service)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        return (status, result as? Data)
    }

    static func save(_ rawValue: String, credential: Credential = .translation, service: String = "com.mural.translation") throws {
        let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, !value.contains(where: \.isWhitespace) else { throw KeychainError.invalid }
        let query = query(credential: credential, service: service)
        let data = Data(value.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = data
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let addStatus = SecItemAdd(item as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError.save(addStatus) }
        } else if status != errSecSuccess { throw KeychainError.save(status) }
    }

    static func remove(credential: Credential = .translation, service: String = "com.mural.translation") throws {
        let status = SecItemDelete(query(credential: credential, service: service) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError.remove(status) }
    }

    enum KeychainError: LocalizedError {
        case invalid, unavailable
        case save(OSStatus), remove(OSStatus)
        var errorDescription: String? {
            switch self {
            case .invalid: "API Key 格式不正确。"
            case .unavailable: "暂时无法读取本机钥匙串。请解锁设备后重新检查，无需先重填 Key。"
            case .save(let status): "API Key 保存失败（系统错误码：\(status)），请重试。"
            case .remove(let status): "API Key 删除失败（系统错误码：\(status)）。"
            }
        }
    }
}
