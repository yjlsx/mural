import XCTest
import MuralCore
@testable import Mural

@MainActor
final class LearningAPIClientTests: XCTestCase {
    func testBlankCredentialFailsBeforeNetwork() async {
        for key in ["", "   "] {
            let client = LearningAPIClient(configuration: .init(), credentialReader: { key })
            do {
                _ = try await client.post("responses", body: [:])
                XCTFail("Blank credential was accepted")
            } catch LearningAPIClient.APIError.missingKey {}
            catch { XCTFail("Unexpected error: " + String(describing: error)) }
        }
    }

    func testMissingCredentialFailsBeforeNetwork() async {
        let client = LearningAPIClient(configuration: LearningAPIConfiguration(), credentialReader: { nil })
        do {
            _ = try await client.respond(instructions: "fixture", input: "fixture")
            XCTFail("Expected missing credential")
        } catch LearningAPIClient.APIError.missingKey {} catch { XCTFail("Unexpected error: " + String(describing: error)) }
    }

    func testInvalidEndpointFailsBeforeNetwork() async {
        let client = LearningAPIClient(configuration: LearningAPIConfiguration(baseURL: "http://example.com"), credentialReader: { "fixture" })
        do {
            _ = try await client.post("responses", body: [:])
            XCTFail("Expected invalid configuration")
        } catch LearningAPIClient.APIError.invalidConfiguration {} catch { XCTFail("Unexpected error: " + String(describing: error)) }
    }

    func testUnrecognizedPathCannotSendCredential() async {
        let client = LearningAPIClient(configuration: LearningAPIConfiguration(), credentialReader: { "fixture" })
        do {
            _ = try await client.post("../other", body: [:])
            XCTFail("Expected path rejection")
        } catch LearningAPIClient.APIError.invalidConfiguration {} catch { XCTFail("Unexpected error: " + String(describing: error)) }
    }
}
