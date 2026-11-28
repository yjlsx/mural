import XCTest
@testable import MuralCore

final class LearningAPIConfigurationTests: XCTestCase {
    func testExistingCredentialReuseRequiresConfirmationWhenEndpointChanges() {
        let original = LearningAPIConfiguration(baseURL: "https://example.com/v1")
        let changed = LearningAPIConfiguration(baseURL: "https://other.example/v1")
        XCTAssertTrue(changed.requiresCredentialReuseConfirmation(from: original, hasStoredKey: true, replacementKey: " "))
        XCTAssertFalse(changed.requiresCredentialReuseConfirmation(from: original, hasStoredKey: true, replacementKey: "new-key"))
        XCTAssertFalse(changed.requiresCredentialReuseConfirmation(from: original, hasStoredKey: false, replacementKey: ""))
        XCTAssertFalse(original.requiresCredentialReuseConfirmation(from: original, hasStoredKey: true, replacementKey: ""))
        let otherPath = LearningAPIConfiguration(baseURL: "https://example.com/other/v1")
        XCTAssertTrue(otherPath.requiresCredentialReuseConfirmation(from: original, hasStoredKey: true, replacementKey: ""))
    }

    func testCustomBaseBuildsOriginalProtocolEndpoints() {
        let config = LearningAPIConfiguration(baseURL: "https://example.com/proxy/v1/", assessmentModel: "assessment-custom", liveModel: "live-custom")
        XCTAssertEqual(config.responsesURL?.absoluteString, "https://example.com/proxy/v1/responses")
        XCTAssertEqual(config.liveSessionsURL?.absoluteString, "https://example.com/proxy/v1/live/sessions")
        XCTAssertTrue(config.isValid)
    }

    func testUnsafeOrAmbiguousAddressesAreRejected() {
        for value in ["http://example.com/v1", "https://user:secret@example.com/v1", "https://example.com/v1?key=x", "https://example.com/v1#fragment", ""] {
            XCTAssertFalse(LearningAPIConfiguration(baseURL: value).isValid, value)
        }
    }

    func testModelsAndConfigurationRoundTrip() throws {
        let config = LearningAPIConfiguration(baseURL: "https://example.com/v1", assessmentModel: "custom", liveModel: "voice")
        XCTAssertEqual(try JSONDecoder().decode(LearningAPIConfiguration.self, from: JSONEncoder().encode(config)), config)
        XCTAssertFalse(LearningAPIConfiguration(assessmentModel: " " ).isValid)
        XCTAssertFalse(LearningAPIConfiguration(liveModel: "" ).isValid)
    }
}
