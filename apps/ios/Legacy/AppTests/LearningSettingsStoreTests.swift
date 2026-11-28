import XCTest
import MuralCore
@testable import Mural

@MainActor final class LearningSettingsStoreTests: XCTestCase {
    func testConfigurationPersistsSeparatelyFromTranslation() throws {
        let suite = "learning-settings-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("untouched", forKey: "translation.configuration.v1")
        let store = LearningSettingsStore(defaults: defaults)
        let config = LearningAPIConfiguration(baseURL: "https://example.com/v1", assessmentModel: "assess", liveModel: "live")
        try store.save(config)
        XCTAssertEqual(LearningSettingsStore(defaults: defaults).configuration, config)
        XCTAssertEqual(defaults.string(forKey: "translation.configuration.v1"), "untouched")
        XCTAssertThrowsError(try store.save(LearningAPIConfiguration(baseURL: "")))
        XCTAssertEqual(store.configuration, config)
    }
}
