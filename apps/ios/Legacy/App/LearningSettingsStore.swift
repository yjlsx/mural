import Foundation
import Observation
import MuralCore

@MainActor @Observable final class LearningSettingsStore {
    private(set) var configuration: LearningAPIConfiguration
    private(set) var loadError: String?
    @ObservationIgnored private let defaults: UserDefaults
    private static let key = "learning.api-configuration.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        configuration = LearningAPIConfiguration()
        if let data = defaults.data(forKey: Self.key) {
            do { configuration = try JSONDecoder().decode(LearningAPIConfiguration.self, from: data) }
            catch { loadError = "学习接口配置无法读取。原数据仍保留，请检查后重新保存。" }
        }
    }

    func save(_ value: LearningAPIConfiguration) throws {
        guard value.isValid else { throw LearningAPIClient.APIError.invalidConfiguration }
        let data = try JSONEncoder().encode(value)
        defaults.set(data, forKey: Self.key)
        configuration = value
        loadError = nil
    }
}
