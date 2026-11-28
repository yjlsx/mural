import Foundation
import XCTest
import MuralCore
@testable import Mural

@MainActor
final class LearningRequestTests: XCTestCase {
    func testCustomEndpointModelAndSchemaAreSent() async throws {
        let config = LearningAPIConfiguration(baseURL: "https://fixture.invalid/custom/v1", assessmentModel: "owner-model")
        let fixture = LearningHTTPFixture(status: 200, body: #"{"status":"completed","output":[{"content":[{"type":"output_text","text":"你好"}]}],"usage":{"input_tokens":7,"output_tokens":2}}"#)
        let url = try XCTUnwrap(config.responsesURL)
        LearningHTTPProtocol.register(fixture, url: url)
        defer { LearningHTTPProtocol.remove(url) }
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let api = LearningAPIClient(configuration: config, session: session, credentialReader: { "fixture-key" })
        let result = try await api.respond(instructions: "instruction", input: "input", schema: LearningAPIClient.object(["answer": LearningAPIClient.string]))
        let request = try XCTUnwrap(fixture.request)
        XCTAssertEqual(request.url, url)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer fixture-key")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let data = try XCTUnwrap(fixture.requestBody)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, "owner-model")
        XCTAssertEqual(body["store"] as? Bool, false)
        XCTAssertEqual(body["instructions"] as? String, "instruction")
        let format = (body["text"] as? [String: Any])?["format"] as? [String: Any]
        XCTAssertEqual(format?["strict"] as? Bool, true)
        XCTAssertEqual(format?["type"] as? String, "json_schema")
        XCTAssertEqual(result.text, "你好")
        XCTAssertEqual(result.usage.input, 7)
        XCTAssertEqual(result.usage.output, 2)
    }

    func testIncompleteResponseIsNotAccepted() async throws {
        let config = LearningAPIConfiguration(baseURL: "https://fixture.invalid/" + UUID().uuidString)
        let url = try XCTUnwrap(config.responsesURL)
        LearningHTTPProtocol.register(LearningHTTPFixture(status: 200, body: #"{"status":"incomplete","output":[{"content":[{"type":"output_text","text":"partial"}]}]}"#), url: url)
        defer { LearningHTTPProtocol.remove(url) }
        let session = makeSession()
        defer { session.invalidateAndCancel() }
        let api = LearningAPIClient(configuration: config, session: session, credentialReader: { "fixture-key" })
        do {
            _ = try await api.respond(instructions: "fixture", input: "fixture")
            XCTFail("Incomplete response accepted")
        } catch LearningAPIClient.APIError.incomplete {}
    }

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [LearningHTTPProtocol.self]
        return URLSession(configuration: config)
    }
}

private final class LearningHTTPFixture: @unchecked Sendable {
    let status: Int
    let body: Data
    private let lock = NSLock()
    private var captured: URLRequest?
    private var capturedBody: Data?
    init(status: Int, body: String) { self.status = status; self.body = Data(body.utf8) }
    var request: URLRequest? { lock.withLock { captured } }
    var requestBody: Data? { lock.withLock { capturedBody } }
    func capture(_ request: URLRequest) {
        var data = request.httpBody
        if data == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            var bytes = Data()
            while true {
                let count = stream.read(&buffer, maxLength: 4096)
                guard count > 0 else { break }
                bytes.append(contentsOf: buffer.prefix(count))
            }
            data = bytes
        }
        lock.withLock { captured = request; capturedBody = data }
    }
}

private final class LearningHTTPProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var fixtures: [URL: LearningHTTPFixture] = [:]
    static func register(_ fixture: LearningHTTPFixture, url: URL) { lock.withLock { fixtures[url] = fixture } }
    static func remove(_ url: URL) { _ = lock.withLock { fixtures.removeValue(forKey: url) } }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url, let fixture = Self.lock.withLock({ Self.fixtures[url] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL)); return
        }
        fixture.capture(request)
        let response = HTTPURLResponse(url: url, statusCode: fixture.status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: fixture.body)
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
