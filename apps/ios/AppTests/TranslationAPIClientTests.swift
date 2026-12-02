import Combine
import Foundation
import XCTest
import MuralCore
@testable import Mural

@MainActor
final class TranslationAPIClientTests: XCTestCase {
    private func makeClient(
        body: Data,
        contentType: String? = "application/json",
        status: Int = 200,
        finishes: Bool = true,
        forModels: Bool = false,
        forSpeech: Bool = false,
        redirectTo: URL? = nil,
        headers: [String: String] = [:],
        now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock().now },
        onStop: (() -> Void)? = nil
    ) -> (TranslationAPIClient, TranslationConfiguration, TranslationResponseFixture) {
        var configuration = TranslationConfiguration(baseURL: "https://example.invalid/\(UUID().uuidString)/v1", service: .custom)
        let endpoint = (forModels ? configuration.modelsURL : (forSpeech ? configuration.speechURL : configuration.endpointURL))!
        configuration.approvedEndpoint = forModels ? nil : configuration.endpointURL?.absoluteString
        let fixture = TranslationResponseFixture(body: body, contentType: contentType, status: status, finishes: finishes, redirectTo: redirectTo, headers: headers, onStop: onStop)
        TranslationResponseProtocol.register(fixture, for: endpoint)
        let redirectFixture = redirectTo.map { url in
            let fixture = TranslationResponseFixture(body: Data(), contentType: "application/json", status: 200, finishes: true, redirectTo: nil, onStop: nil)
            TranslationResponseProtocol.register(fixture, for: url)
            return (url, fixture)
        }
        let settings = TranslationAPIClient.providerSessionConfiguration()
        settings.protocolClasses = [TranslationResponseProtocol.self]
        settings.timeoutIntervalForRequest = 5
        settings.timeoutIntervalForResource = 10
        let session = URLSession(configuration: settings)
        addTeardownBlock {
            session.invalidateAndCancel()
            TranslationResponseProtocol.unregister(endpoint)
            if let redirectFixture { TranslationResponseProtocol.unregister(redirectFixture.0) }
        }
        return (TranslationAPIClient(session: session, now: now), configuration, fixture)
    }

    private func completion(_ choices: String) -> Data {
        Data("{\"id\":\"fixture\",\"object\":\"chat.completion\",\"created\":0,\"model\":\"fixture-model\",\"choices\":\(choices)}".utf8)
    }

    func testProviderSessionAndAllAuthenticatedRequestTypesAvoidCachesAndCookies() async throws {
        let settings = TranslationAPIClient.providerSessionConfiguration()
        XCTAssertNil(settings.urlCache)
        XCTAssertNil(settings.urlCredentialStorage)
        XCTAssertNil(settings.httpCookieStorage)
        XCTAssertFalse(settings.httpShouldSetCookies)

        func check(_ fixture: TranslationResponseFixture, count: Int) throws {
            XCTAssertEqual(fixture.requestCount, count)
            let request = try XCTUnwrap(fixture.lastRequest)
            let directives = (request.value(forHTTPHeaderField: "Cache-Control") ?? "").lowercased()
                .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            XCTAssertEqual(Set(directives), ["no-cache", "no-store"])
            XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
            XCTAssertFalse(request.httpShouldHandleCookies)
            XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        }

        let (catalog, destination, catalogFixture) = makeClient(body: Data(#"{"data":[{"id":"test-model"}]}"#.utf8), forModels: true)
        _ = try await catalog.fetchModels(configuration: destination, apiKey: "catalog-fixture")
        try check(catalogFixture, count: 1)

        let success = completion(#"[{"index":0,"message":{"role":"assistant","content":"OK"},"finish_reason":"stop"}]"#)
        let (translator, configuration, fixture) = makeClient(body: success)
        try await translator.testConnection(configuration: configuration, apiKey: "probe-fixture")
        try check(fixture, count: 1)
        _ = try await translator.translate(text: "Synthetic sentence", configuration: configuration, apiKey: "translation-fixture") { _ in }
        try check(fixture, count: 2)
    }

    func testSecureConnectionFailuresOfferProviderRecoveryWithoutEchoingNetworkDetails() {
        let cases: [(URLError.Code, String)] = [
            (.serverCertificateHasBadDate, "日期与时间"), (.serverCertificateNotYetValid, "日期与时间"),
            (.serverCertificateUntrusted, "接口证书"), (.serverCertificateHasUnknownRoot, "接口证书"),
            (.appTransportSecurityRequiresSecureConnection, "安全连接"), (.secureConnectionFailed, "安全连接"),
            (.clientCertificateRejected, "客户端证书"), (.clientCertificateRequired, "客户端证书")
        ]
        for (code, hint) in cases {
            let error = NSError(domain: NSURLErrorDomain, code: code.rawValue, userInfo: [NSLocalizedDescriptionKey: "private network detail"])
            let failure = TranslationAPIError.failure(for: error)
            XCTAssertEqual(failure.recovery, .checkProvider)
            XCTAssertTrue(failure.message.contains(hint))
            XCTAssertFalse(failure.message.contains("private network detail"))
            XCTAssertEqual(TranslationAPIError.feedback(for: error), failure.message)
        }
        XCTAssertEqual(TranslationAPIError.failure(for: URLError(.timedOut)).recovery, .retry)
    }

    func testNetworkFeedbackDistinguishesOfflineInterruptionAndTimeoutWithoutEchoingDetails() {
        let cases: [(URLError.Code, String)] = [
            (.notConnectedToInternet, "没有网络连接"), (.networkConnectionLost, "连接已中断"),
            (.timedOut, "响应超时"), (.dnsLookupFailed, "接口地址"),
            (.dataNotAllowed, "蜂窝数据"), (.internationalRoamingOff, "数据漫游"), (.callIsActive, "通话")
        ]
        for (code, hint) in cases {
            let error = URLError(code, userInfo: [NSLocalizedDescriptionKey: "private request details"])
            let failure = TranslationAPIError.failure(for: error)
            let message = failure.message
            XCTAssertEqual(failure.recovery, .retry)
            XCTAssertTrue(message.contains(hint))
            XCTAssertFalse(message.contains("private request details"))
            XCTAssertFalse(message.contains("API Key"))
        }
        let unknown = NSError(domain: "fixture", code: 1, userInfo: [NSLocalizedDescriptionKey: "private request details"])
        XCTAssertFalse(TranslationAPIError.feedback(for: unknown).contains("private request details"))
    }

    func testCatalogUsesOneAuthenticatedGetWithNoTranslationPayload() async throws {
        let body = Data(#"{"data":[{"id":"z-chat"},{"id":"a-chat"},{"id":""},{"id":"z-chat"}]}"#.utf8)
        let (api, configuration, fixture) = makeClient(body: body, forModels: true)
        var draft = configuration
        draft.model = ""

        let names = try await api.fetchModels(configuration: draft, apiKey: "catalog-fixture")

        XCTAssertEqual(names, ["a-chat", "z-chat"])
        XCTAssertEqual(fixture.requestCount, 1)
        let request = try XCTUnwrap(fixture.lastRequest)
        XCTAssertEqual(request.url, draft.modelsURL)
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer catalog-fixture")
        XCTAssertNil(request.httpBody)
        XCTAssertNil(request.httpBodyStream)
    }

    func testCatalogParsesAlternativeCompatibleSchemasAndStripsModelsPrefix() async throws {
        let bom = Data([0xEF, 0xBB, 0xBF])
        let cases: [(Data, [String])] = [
            (Data(#"{"models":[{"name":"models/gemini-2.5-flash"},{"name":"models/gemini-2.5-pro"}]}"#.utf8), ["gemini-2.5-flash", "gemini-2.5-pro"]),
            (Data(#"[{"id":"deepseek-chat"},{"model":"qwen-plus"}]"#.utf8), ["deepseek-chat", "qwen-plus"]),
            (Data(#"{"data":["qwen2.5:7b","llama3.2:latest"]}"#.utf8), ["llama3.2:latest", "qwen2.5:7b"]),
            (bom + Data(#"{"success":true,"data":{"data":[{"id":"claude-3-5-sonnet"},null,{"model_name":"gpt-4o-mini"}]}}"#.utf8), ["claude-3-5-sonnet", "gpt-4o-mini"])
        ]
        for (payload, expected) in cases {
            let (api, configuration, _) = makeClient(body: payload, forModels: true)
            let names = try await api.fetchModels(configuration: configuration, apiKey: "catalog-fixture")
            XCTAssertEqual(names, expected)
        }
    }

    func testUnavailableCatalogReportsFailureWithoutRetrying() async {
        for (status, payload) in [(200, #"{"data":[]}"#), (200, "invalid"), (401, ""), (404, "")] {
            let (api, configuration, fixture) = makeClient(body: Data(payload.utf8), status: status, forModels: true)
            do {
                _ = try await api.fetchModels(configuration: configuration, apiKey: "catalog-fixture")
                XCTFail("Expected a catalog failure")
            } catch { XCTAssertTrue(error is TranslationAPIError) }
            XCTAssertEqual(fixture.requestCount, 1)
        }
    }

    func testTransportRejectsUnapprovedDestinationOrSystemModeBeforeAnyRequest() async {
        let (api, approved, fixture) = makeClient(body: Data())
        var missing = approved, wrongPath = approved, system = approved
        missing.approvedEndpoint = nil
        wrongPath.approvedEndpoint = approved.normalizedBaseURL?.absoluteString
        system.service = .system
        for config in [missing, wrongPath, system] {
            do {
                _ = try await api.translate(text: "Private draft", configuration: config, apiKey: "fixture")
                XCTFail("Request should have been rejected locally")
            } catch {
                XCTAssertEqual((error as? TranslationAPIError)?.message, "尚未授权此翻译接口，未发送原文。")
            }
        }
        XCTAssertEqual(fixture.requestCount, 0)
    }

    func testOversizedInputIsRejectedBeforeAnyRequest() async {
        let (api, configuration, fixture) = makeClient(body: Data())
        let oversized = String(repeating: "a", count: TranslationConfiguration.maximumInputCharacters + 1)

        do {
            _ = try await api.translate(text: oversized, configuration: configuration, apiKey: "fixture")
            XCTFail("Oversized input must be rejected locally")
        } catch {
            XCTAssertEqual((error as? TranslationAPIError)?.message, "原文超过 5,000 字，请拆分后翻译。")
        }

        XCTAssertEqual(fixture.requestCount, 0)
    }

    func testFormattingOnlySourceDoesNotLeaveTheDevice() async {
        let (api, configuration, fixture) = makeClient(body: Data())
        do {
            _ = try await api.translate(text: "\u{2067}\u{200d}\u{2069}", configuration: configuration, apiKey: "fixture")
            XCTFail("Formatting is not a translation request")
        } catch {
            XCTAssertEqual((error as? TranslationAPIError)?.message, "没有检测到可翻译的内容。")
        }
        XCTAssertEqual(fixture.requestCount, 0)
    }

    func testServiceErrorsNeverEchoPrivateProviderDetails() async {
        let json = #"{"error":{"message":"private echoed content"}}"#
        for (status, mime, body) in [(503, "application/json", json), (200, "application/json", json), (200, "text/event-stream", "data: \(json)\n\n")] {
            let (api, configuration, _) = makeClient(body: Data(body.utf8), contentType: mime, status: status)
            do {
                _ = try await api.translate(text: "Private draft", configuration: configuration, apiKey: "fixture")
                XCTFail("Unexpected successful translation")
            } catch {
                XCTAssertTrue(error is TranslationAPIError)
                XCTAssertFalse(error.localizedDescription.contains("private echoed content"))
                if status == 503 { XCTAssertTrue(error.localizedDescription.contains("503")) }
            }
        }
    }

    func testHTTPFailuresDistinguishProviderSetupFromTransientAndSizeFailures() async {
        let cases: [(Int, TranslationAPIError.Recovery)] = [(307, .checkProvider), (400, .checkProvider), (401, .checkProvider), (402, .checkProvider), (403, .checkProvider), (404, .checkProvider), (405, .checkProvider), (408, .retry), (413, .shortenSource), (422, .checkProvider), (429, .retry), (500, .retry), (502, .retry), (503, .retry), (504, .retry)]
        for (status, expected) in cases {
            let (api, configuration, fixture) = makeClient(body: Data("private response details".utf8), status: status)
            do {
                _ = try await api.translate(text: "Fixture source", configuration: configuration, apiKey: "fixture")
                XCTFail("Unexpected success for HTTP \(status)")
            } catch {
                XCTAssertEqual((error as? TranslationAPIError)?.recovery, expected, "HTTP \(status)")
                XCTAssertFalse(error.localizedDescription.contains("private response details"))
            }
            XCTAssertEqual(fixture.requestCount, 1)
        }
    }

    func testProviderStatusMessagesSeparateBillingRateLimitsAndOutages() async {
        let cases: [(Int, [String], [String])] = [
            (402, ["HTTP 402", "余额", "原样重发通常无效"], ["稍后重试"]),
            (405, ["HTTP 405", "Base URL", "原样重发通常无效"], ["稍后重试"]),
            (408, ["HTTP 408", "检查网络"], ["API Key", "余额"]),
            (429, ["HTTP 429", "过于频繁", "额度"], ["API Key", "原样重发通常无效"]),
            (502, ["HTTP 502", "服务商一侧", "稍后重试"], ["API Key", "余额"]),
            (504, ["HTTP 504", "服务商一侧", "稍后重试"], ["API Key", "余额"]),
            (507, ["HTTP 507", "稍后重试"], ["API Key", "余额"])
        ]
        for (status, expected, unexpected) in cases {
            let (api, configuration, fixture) = makeClient(body: Data("private response details".utf8), status: status)
            do {
                _ = try await api.translate(text: "Fixture source", configuration: configuration, apiKey: "fixture")
                XCTFail("Unexpected success for HTTP \(status)")
            } catch {
                let message = (error as? TranslationAPIError)?.message ?? ""
                for phrase in expected { XCTAssertTrue(message.contains(phrase), "HTTP \(status) should mention \(phrase)") }
                for phrase in unexpected { XCTAssertFalse(message.contains(phrase), "HTTP \(status) should not mention \(phrase)") }
                XCTAssertFalse(message.contains("private response details"))
            }
            XCTAssertEqual(fixture.requestCount, 1)
        }
    }

    func testRejectedRequestSuggestsModelDefaultTemperatureOnlyWhileATemperatureIsSent() async {
        for (status, usesModelDefault) in [(400, false), (422, false), (400, true)] {
            let (api, base, fixture) = makeClient(body: Data("private response details".utf8), status: status)
            var configuration = base
            configuration.usesModelDefaultTemperature = usesModelDefault ? true : nil
            do {
                _ = try await api.translate(text: "Fixture source", configuration: configuration, apiKey: "fixture")
                XCTFail("Unexpected success for HTTP \(status)")
            } catch {
                let failure = error as? TranslationAPIError
                XCTAssertEqual(failure?.recovery, .checkProvider)
                XCTAssertEqual(failure?.message.contains("HTTP \(status)"), true)
                XCTAssertEqual(failure?.message.contains("使用模型默认温度"), !usesModelDefault)
                XCTAssertFalse(error.localizedDescription.contains("private response details"))
            }
            XCTAssertEqual(fixture.requestCount, 1)
        }
    }

    func testRetryAfterKeepsTheDraftAndBlocksEarlySendsUntilAnExplicitRetry() async throws {
        let clock = ResponseTestClock()
        let (api, configuration, limited) = makeClient(body: Data("private error".utf8), status: 429, headers: ["Retry-After": "60"], now: { clock.now })
        let service = "MuralTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: service))
        addTeardownBlock { defaults.removePersistentDomain(forName: service); try TranslationKeychain.remove(service: service) }
        let store = TranslationStore(defaults: defaults, historyDirectory: makeHistoryDirectory())
        store.configuration = configuration
        let output = RecordingSpeechOutput()
        let model = TranslationViewModel(store: store, api: api, speechOutput: output, credentialService: service)
        defer { model.suspend() }
        try model.saveTranslationKey("fixture")
        model.updateScenePhase(.active)
        model.sourceText = "Two tickets"
        let failed = expectation(description: "Provider requested a wait")
        let blocked = expectation(description: "Early retry did not reach the provider")
        let first = model.$errorMessage.compactMap { $0 }.first(where: { $0.contains("HTTP 429") }).sink { _ in failed.fulfill() }
        let second = model.$errorMessage.compactMap { $0 }.first(where: { $0.contains("此次未再次发送请求") }).sink { _ in blocked.fulfill() }
        defer { first.cancel(); second.cancel() }
        model.translateNow()
        await fulfillment(of: [failed], timeout: 3)
        XCTAssertEqual(limited.requestCount, 1)

        let successBody = completion(#"[{"index":0,"message":{"content":"两张票"},"finish_reason":"stop"}]"#)
        let success = TranslationResponseFixture(body: successBody, contentType: "application/json", status: 200, finishes: true, redirectTo: nil, onStop: nil)
        TranslationResponseProtocol.register(success, for: try XCTUnwrap(configuration.endpointURL))
        clock.advance(by: .seconds(59))
        model.translateNow()
        await fulfillment(of: [blocked], timeout: 3)
        do {
            try await api.testConnection(configuration: configuration, apiKey: "fixture")
            XCTFail("A probe must not bypass the same endpoint's wait")
        } catch { XCTAssertTrue(error.localizedDescription.contains("此次未再次发送请求")) }
        let (_, other, unaffected) = makeClient(body: successBody)
        let separate = try await api.translate(text: "Separate draft", configuration: other, apiKey: "fixture")
        XCTAssertEqual(separate, "两张票")
        XCTAssertEqual(unaffected.requestCount, 1)
        clock.advance(by: .seconds(1))
        XCTAssertEqual(success.requestCount, 0)
        XCTAssertEqual(model.sourceText, "Two tickets")
        XCTAssertEqual(model.turnRecovery, .retryTranslation)
        XCTAssertTrue(model.translatedText.isEmpty && store.records.isEmpty && output.spoken.isEmpty)
        XCTAssertFalse(model.errorMessage?.contains("private error") ?? true)

        let saved = expectation(description: "One manually retried turn was saved")
        let results = store.$records.first(where: { !$0.isEmpty }).sink { _ in saved.fulfill() }
        defer { results.cancel() }
        model.translateNow()
        await fulfillment(of: [saved], timeout: 3)
        XCTAssertEqual(store.records.map(\.translatedText), ["两张票"])
        XCTAssertEqual(success.requestCount, 1)
    }

    func testRetryAfterUsesServerClockAndRejectsPrivateOrInvalidHeaders() throws {
        let server = "Sun, 06 Nov 1994 08:49:37 GMT"
        let future = "Sun, 06 Nov 1994 08:50:37 GMT"
        let local = Date(timeIntervalSince1970: 784_111_777)
        XCTAssertEqual(ProviderRetryWindow.waitSeconds(future, serverDate: server, wallTime: .distantFuture), 60)
        XCTAssertEqual(ProviderRetryWindow.waitSeconds(future, serverDate: "invalid", wallTime: local), 60)
        XCTAssertEqual(ProviderRetryWindow.waitSeconds("\t0020 ", serverDate: nil, wallTime: local), 20)
        XCTAssertEqual(ProviderRetryWindow.waitSeconds(String(repeating: "9", count: 50), serverDate: nil, wallTime: local), 86_400)
        for invalid in ["", "0", "-1", "1.5", "1, 2", "private details", "60\n", server, future + " private"] {
            XCTAssertNil(ProviderRetryWindow.waitSeconds(invalid, serverDate: server, wallTime: local))
        }
        let url = try XCTUnwrap(URL(string: "https://example.invalid/v1/models"))
        for status in [200, 401, 429, 503] {
            let response = try XCTUnwrap(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Retry-After": "42"]))
            let window = ProviderRetryWindow(response: response, now: ContinuousClock().now, wallTime: local)
            XCTAssertEqual(window?.retryDate, [429, 503].contains(status) ? local.addingTimeInterval(42) : nil)
        }
    }

    func testCatalogHonorsServiceWaitBeforeReadingAnOpenErrorBody() async {
        let stopped = expectation(description: "Release the waiting 503 response")
        let (api, configuration, fixture) = makeClient(body: Data("private detail".utf8), status: 503, finishes: false, forModels: true, headers: ["Retry-After": "120"], onStop: { stopped.fulfill() })
        for blocked in [false, true] {
            do {
                _ = try await api.fetchModels(configuration: configuration, apiKey: "fixture")
                XCTFail("The catalog should be unavailable")
            } catch {
                XCTAssertTrue(error.localizedDescription.contains("HTTP 503"))
                XCTAssertEqual(error.localizedDescription.contains("此次未再次发送请求"), blocked)
                XCTAssertFalse(error.localizedDescription.contains("private detail"))
            }
        }
        await fulfillment(of: [stopped], timeout: 3)
        XCTAssertEqual(fixture.requestCount, 1)
    }

    func testRedirectPolicyRejectsRedirectedRequest() {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let originalURL = URL(string: "https://example.invalid/v1/chat/completions")!
        let redirectedURL = URL(string: "https://other.invalid/v1/chat/completions")!
        let task = session.dataTask(with: originalURL)
        let response = HTTPURLResponse(
            url: originalURL,
            statusCode: 302,
            httpVersion: "HTTP/1.1",
            headerFields: ["Location": redirectedURL.absoluteString]
        )!
        var followedRequest: URLRequest? = URLRequest(url: redirectedURL)

        TranslationRedirectPolicy().urlSession(
            session,
            task: task,
            willPerformHTTPRedirection: response,
            newRequest: followedRequest!
        ) { followedRequest = $0 }

        XCTAssertNil(followedRequest)
        task.cancel()

        var original = URLRequest(url: originalURL)
        original.setValue("Bearer secret-fixture", forHTTPHeaderField: "Authorization")
        let sameOriginURL = URL(string: "https://example.invalid/v1/chat/completions/")!
        let sameOriginResponse = HTTPURLResponse(url: originalURL, statusCode: 308, httpVersion: "HTTP/1.1", headerFields: ["Location": sameOriginURL.absoluteString])!
        let allowed = TranslationRedirectPolicy.allowedRedirect(from: original, response: sameOriginResponse, to: URLRequest(url: sameOriginURL))
        XCTAssertEqual(allowed?.url, sameOriginURL)
        XCTAssertEqual(allowed?.value(forHTTPHeaderField: "Authorization"), "Bearer secret-fixture")

        let downgradeURL = URL(string: "http://example.invalid/v1/chat/completions/")!
        let downgradeResponse = HTTPURLResponse(url: originalURL, statusCode: 301, httpVersion: "HTTP/1.1", headerFields: ["Location": downgradeURL.absoluteString])!
        XCTAssertNil(TranslationRedirectPolicy.allowedRedirect(from: original, response: downgradeResponse, to: URLRequest(url: downgradeURL)))
    }

    func testRedirectResponseShowsSafeEndpointAdviceWithoutRetrying() async {
        let redirectedURL = URL(string: "https://other.invalid/v1/chat/completions")!
        let (api, configuration, fixture) = makeClient(body: Data(), status: 302, redirectTo: redirectedURL)

        do {
            _ = try await api.translate(text: "Private draft", configuration: configuration, apiKey: "test-key")
            XCTFail("A redirect response must not be accepted")
        } catch {
            XCTAssertEqual((error as? TranslationAPIError)?.message, "接口要求跳转，已停止请求。请核对最终地址并重新授权。")
        }

        XCTAssertEqual(fixture.requestCount, 1)
        let redirectedFixture = TranslationResponseProtocol.fixture(for: redirectedURL)
        XCTAssertEqual(redirectedFixture?.requestCount, 0, "The redirect destination must never receive the API key or source text")
    }

    func testStreamingRequestAcceptsOrdinaryJSONWithoutRetrying() async throws {
        let body = completion(#"[{"index":0,"message":{"role":"assistant","content":"你好"},"finish_reason":"stop"}]"#)
        let (api, configuration, fixture) = makeClient(body: body)
        var updates: [String] = []

        let result = try await api.translate(text: "Hello", configuration: configuration, apiKey: "test-key") { updates.append($0) }

        XCTAssertEqual(result, "你好")
        XCTAssertEqual(updates, ["你好"])
        XCTAssertEqual(fixture.requestCount, 1, "A JSON fallback must not send a second paid request")
    }

    func testNonStreamingRequestSelectsPrimaryChoiceInsteadOfFirstArrayEntry() async throws {
        let body = completion(#"[{"index":1,"message":{"role":"assistant","content":"wrong"},"finish_reason":"stop"},{"index":0,"message":{"role":"assistant","content":"right"},"finish_reason":"stop"}]"#)
        let (api, configuration, _) = makeClient(body: body)

        let result = try await api.translate(text: "Hello", configuration: configuration, apiKey: "test-key")

        XCTAssertEqual(result, "right")
    }

    func testJSONTextPartsAreJoinedInOrder() async throws {
        let body = completion(#"[{"index":0,"message":{"role":"assistant","content":[{"type":"text","text":"Good "},{"type":"text","text":"morning"}]},"finish_reason":"stop"}]"#)
        let (api, configuration, _) = makeClient(body: body)

        let result = try await api.translate(text: "Hello", configuration: configuration, apiKey: "test-key")

        XCTAssertEqual(result, "Good morning")
    }

    func testIncompleteJSONIsRejectedWithoutPublishing() async throws {
        let cases: [(String, TranslationAPIError.Recovery)] = [(#""length""#, .shortenSource), (#""content_filter""#, .reviewSource),
            (#""tool_calls""#, .checkProvider), (#""function_call""#, .checkProvider), ("null", .retry)]
        for (finishReason, recovery) in cases {
            let body = completion("[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":\"partial\"},\"finish_reason\":\(finishReason)}]")
            let (api, configuration, _) = makeClient(body: body)
            var updates: [String] = []
            do {
                _ = try await api.translate(text: "Hello", configuration: configuration, apiKey: "test-key") { updates.append($0) }
                XCTFail("An incomplete JSON response was accepted: \(finishReason)")
            } catch {
                let failure = try XCTUnwrap(error as? TranslationAPIError)
                XCTAssertEqual(failure.recovery, recovery)
                if recovery == .retry { XCTAssertEqual(failure.message, "接口返回未完整结束，请重试。") }
                XCTAssertTrue(updates.isEmpty, "Incomplete JSON must not be published as a translation")
            }
        }
    }

    func testRequestTooLargeSuggestsLocalSplitWithoutEchoingBodyOrRetrying() async {
        let (api, configuration, fixture) = makeClient(body: Data("private echoed content".utf8), status: 413)
        do {
            _ = try await api.translate(text: "Private turn", configuration: configuration, apiKey: "fixture")
            XCTFail("Expected a length limit")
        } catch {
            XCTAssertEqual((error as? TranslationAPIError)?.recovery, .shortenSource)
            XCTAssertFalse(error.localizedDescription.contains("private echoed content"))
        }
        XCTAssertEqual(fixture.requestCount, 1)
    }

    func testJSONWithoutCompletionMarkerIsRejected() async throws {
        let body = completion(#"[{"index":0,"message":{"role":"assistant","content":"partial"}}]"#)
        let (api, configuration, _) = makeClient(body: body)
        do {
            _ = try await api.translate(text: "Hello", configuration: configuration, apiKey: "test-key")
            XCTFail("A missing finish_reason cannot prove a completed translation")
        } catch {
            XCTAssertEqual((error as? TranslationAPIError)?.message, "接口返回未完整结束，请重试。")
        }
    }

    func testSuccessfulWebPageResponsesCloseWithoutPublishingMarkupOrRetrying() async throws {
        for (contentType, forModels) in [("text/html; charset=utf-8", false), ("application/xhtml+xml", true)] {
            let stopped = expectation(description: "Do not wait for the web page to finish")
            let body = Data("<html>private login detail</html>".utf8)
            let (api, configuration, fixture) = makeClient(body: body, contentType: contentType, finishes: false, forModels: forModels, onStop: { stopped.fulfill() })
            let request = Task {
                if forModels { _ = try await api.fetchModels(configuration: configuration, apiKey: "fixture") }
                else { _ = try await api.translate(text: "Hello", configuration: configuration, apiKey: "fixture") { _ in XCTFail("A web page is not a caption") } }
            }
            await fulfillment(of: [stopped], timeout: 2)
            request.cancel()
            do { try await request.value; XCTFail("Expected provider setup recovery") }
            catch {
                let failure = try XCTUnwrap(error as? TranslationAPIError)
                XCTAssertEqual(failure.recovery, .checkProvider)
                XCTAssertTrue(failure.message.contains("Base URL"))
                XCTAssertFalse(failure.message.contains("private login detail"))
            }
            XCTAssertEqual(fixture.requestCount, 1)
        }
        let (api, configuration, _) = makeClient(body: Data(), contentType: "text/html", status: 401)
        do { _ = try await api.translate(text: "Hello", configuration: configuration, apiKey: "fixture"); XCTFail("Expected an authentication failure") }
        catch { XCTAssertTrue(try XCTUnwrap(error as? TranslationAPIError).message.contains("API Key")) }
    }

    func testUnlabeledUTF8BOMDoesNotLoseTheFirstJSONOrStreamTranslation() async throws {
        let bom = Data([0xEF, 0xBB, 0xBF])
        let json = completion(#"[{"index":0,"message":{"content":"你好"},"finish_reason":"stop"}]"#)
        let stream = Data("data: {\"choices\":[{\"delta\":{\"content\":\"你好\"},\"finish_reason\":\"stop\"}]}\n\n".utf8)
        for payload in [bom + Data(" \r\n".utf8) + json, bom + stream] {
            let (api, configuration, fixture) = makeClient(body: payload, contentType: nil)
            var updates: [String] = []
            let translation = try await api.translate(text: "Hello", configuration: configuration, apiKey: "fixture") { updates.append($0) }
            XCTAssertEqual(translation, "你好")
            XCTAssertEqual(updates, ["你好"])
            XCTAssertEqual(fixture.requestCount, 1)
        }
    }

    func testMissingContentTypeCanStillDecodeJSON() async throws {
        let body = completion(#"[{"index":0,"message":{"role":"assistant","content":"right"},"finish_reason":"stop"}]"#)
        let (api, configuration, _) = makeClient(body: body, contentType: nil)

        let result = try await api.translate(text: "Hello", configuration: configuration, apiKey: "test-key") { _ in }

        XCTAssertEqual(result, "right")
    }

    func testMissingContentTypeCanStillDecodeSSE() async throws {
        let body = Data("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"right\"},\"finish_reason\":\"stop\"}]}\n\n".utf8)
        let (api, configuration, _) = makeClient(body: body, contentType: nil)

        let result = try await api.translate(text: "Hello", configuration: configuration, apiKey: "test-key") { _ in }

        XCTAssertEqual(result, "right")
    }

    func testDoneWithoutStopClosesOpenTransportAndCannotReturnPartialText() async {
        let stopped = expectation(description: "Server sent DONE without closing the connection")
        let body = Data("data: {\"choices\":[{\"delta\":{\"content\":\"half\"}}]}\n\ndata: [DONE]\n\n".utf8)
        let (api, configuration, fixture) = makeClient(body: body, contentType: "text/event-stream", finishes: false, onStop: { stopped.fulfill() })
        var updates: [String] = []
        let request = Task {
            try await api.translate(text: "Hello", configuration: configuration, apiKey: "fixture") { updates.append($0) }
        }
        await fulfillment(of: [stopped], timeout: 2)
        request.cancel()
        do {
            _ = try await request.value
            XCTFail("An end marker without a successful stop must not finalize the draft")
        } catch {
            XCTAssertEqual((error as? TranslationAPIError)?.message, "接口返回未完整结束，请重试。")
        }
        XCTAssertEqual(updates, ["half"])
        XCTAssertEqual(fixture.requestCount, 1)
    }

    func testNamedStreamErrorClosesConnectionAndPreservesTheUnspokenUncommittedTurn() async throws {
        try await checkRejectedStream(terminalFrame: "event: error\ndata: {\"message\":\"private echoed text\"}",
                                      expectedMessage: "服务未完成翻译，请检查接口配置或稍后再试。", recovery: .retryTranslation)
    }

    func testDifferentCompletionCannotCommitSpeakOrResendAPartialTranslation() async throws {
        let terminal = #"data: {"id":"different-answer","choices":[{"message":{"content":"unrelated private answer"},"finish_reason":"stop"}]}"#
        try await checkRejectedStream(terminalFrame: terminal, expectedMessage: "接口在同一次翻译中返回了不同的回答编号，已停止拼接译文。请向服务商核对流式接口；原文未自动重发。", recovery: .checkProvider)
    }

    func testInvisibleFinalAnswerCannotCommitOrSpeakAnEarlierCaption() async throws {
        let terminal = #"data: {"choices":[{"message":{"content":"\u2067\u2069"},"finish_reason":"stop"}]}"#
        try await checkRejectedStream(terminalFrame: terminal, expectedMessage: "接口返回中没有译文。", recovery: .retryTranslation)
    }

    func testToolCallCannotSaveOrSpeakAnEarlierCaptionEvenWithASuccessfulStop() async throws {
        let terminal = #"data: {"choices":[{"delta":{"tool_calls":[{"function":{"name":"private"}}]},"finish_reason":"stop"}]}"#
        try await checkRejectedStream(terminalFrame: terminal, expectedMessage: "接口返回的不是助手的翻译文本。请在接口设置中核对模型，选择能直接返回文字的对话模型。", recovery: .checkProvider)
    }

    func testRefusedTranslationKeepsSourceForReviewAndNeverCommitsOrRepeatsAPartial() async throws {
        for terminal in [#"data: {"choices":[{"delta":{},"finish_reason":"content_filter"}]}"#,
                         #"data: {"choices":[{"delta":{"refusal":"private provider detail"}}]}"#] {
            try await checkRejectedStream(terminalFrame: terminal, expectedMessage: "接口拒绝了这次翻译，没有返回完整译文。可核对原文，不会自动重发。", recovery: .reviewSource)
        }
    }

    private func checkRejectedStream(terminalFrame: String, expectedMessage: String, recovery: TurnRecovery) async throws {
        let stopped = expectation(description: "Do not wait for the provider to close after an error")
        let body = Data("data: {\"id\":\"first-answer\",\"choices\":[{\"delta\":{\"content\":\"半句\"}}]}\n\n\(terminalFrame)\n\n".utf8)
        let (api, configuration, fixture) = makeClient(body: body, contentType: "text/event-stream", finishes: false, onStop: { stopped.fulfill() })
        let name = "MuralTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name); try TranslationKeychain.remove(service: name) }
        let store = TranslationStore(defaults: defaults, historyDirectory: makeHistoryDirectory())
        store.configuration = configuration
        let output = RecordingSpeechOutput()
        let model = TranslationViewModel(store: store, api: api, speechOutput: output, credentialService: name)
        defer { model.suspend() }
        try model.saveTranslationKey("fixture")
        model.updateScenePhase(.active)
        model.updateSpeechPreferences { $0.autoSpeak = true }
        model.sourceText = "Two tickets, please."
        let partial = expectation(description: "Caption appeared before the error")
        let preview = model.$translatedText.first(where: { $0 == "半句" }).sink { _ in partial.fulfill() }
        let failed = expectation(description: "Safe local error shown immediately")
        let feedback = model.$errorMessage.compactMap { $0 }.first().sink { _ in failed.fulfill() }
        defer { preview.cancel(); feedback.cancel() }

        model.translateNow()
        await fulfillment(of: [partial, failed, stopped], timeout: 3)

        XCTAssertEqual(model.errorMessage, expectedMessage)
        XCTAssertEqual(model.turnRecovery, recovery)
        XCTAssertEqual(model.sourceText, "Two tickets, please.")
        XCTAssertTrue(model.translatedText.isEmpty && model.turns.isEmpty && store.records.isEmpty)
        XCTAssertTrue(output.spoken.isEmpty)
        XCTAssertEqual(fixture.requestCount, 1)
    }

    func testCorrectedFinalMessageIsTheOnlyTranslationSavedAndSpoken() async throws {
        let stopped = expectation(description: "Close the stream after the final message")
        let frames = [
            #"{"choices":[{"delta":{"content":"可以进入。"}}]}"#,
            #"{"choices":[{"index":1,"message":{"content":"其他候选"},"finish_reason":"stop"},{"index":0,"message":{"content":"不可以进入。"},"finish_reason":"stop"}]}"#
        ]
        let body = Data(frames.map { "data: \($0)\n\n" }.joined().utf8)
        let (api, configuration, fixture) = makeClient(body: body, contentType: "text/event-stream", finishes: false, onStop: { stopped.fulfill() })
        let name = "MuralTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name); try TranslationKeychain.remove(service: name) }
        let directory = makeHistoryDirectory()
        let store = TranslationStore(defaults: defaults, historyDirectory: directory)
        store.configuration = configuration
        let output = RecordingSpeechOutput()
        let model = TranslationViewModel(store: store, api: api, speechOutput: output, credentialService: name)
        defer { model.suspend() }
        try model.saveTranslationKey("fixture")
        model.updateScenePhase(.active)
        model.updateSpeechPreferences { $0.autoSpeak = true }
        model.sourceText = "Do not enter."
        let caption = expectation(description: "Provisional caption displayed")
        let finished = expectation(description: "Turn persisted")
        let preview = model.$translatedText.first(where: { $0 == "可以进入。" }).sink { _ in caption.fulfill() }
        let saved = store.$records.first(where: { !$0.isEmpty }).sink { _ in finished.fulfill() }
        defer { preview.cancel(); saved.cancel() }
        model.translateNow()
        await fulfillment(of: [caption, finished, stopped], timeout: 3)
        XCTAssertEqual(model.turns.map(\.translatedText), ["不可以进入。"])
        XCTAssertEqual(TranslationStore(defaults: defaults, historyDirectory: directory).records, model.turns)
        XCTAssertEqual(output.spoken.map(\.speechString), ["不可以进入。"])
        XCTAssertEqual(fixture.requestCount, 1)
    }

    func testModelReasoningPreambleIsNeverShownSavedOrSpoken() async throws {
        let stopped = expectation(description: "Close the stream after the answer stops")
        let frames = [
            #"{"choices":[{"delta":{"content":"<think>The traveller wants "}}]}"#,
            #"{"choices":[{"delta":{"content":"a polite tone.</think>\n\n请给我"}}]}"#,
            #"{"choices":[{"delta":{"content":"两张票。"},"finish_reason":"stop"}]}"#
        ]
        let body = Data(frames.map { "data: \($0)\n\n" }.joined().utf8)
        let (api, configuration, fixture) = makeClient(body: body, contentType: "text/event-stream", finishes: false, onStop: { stopped.fulfill() })
        let name = "MuralTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        addTeardownBlock { defaults.removePersistentDomain(forName: name); try TranslationKeychain.remove(service: name) }
        let directory = makeHistoryDirectory()
        let store = TranslationStore(defaults: defaults, historyDirectory: directory)
        store.configuration = configuration
        let output = RecordingSpeechOutput()
        let model = TranslationViewModel(store: store, api: api, speechOutput: output, credentialService: name)
        defer { model.suspend() }
        try model.saveTranslationKey("fixture")
        model.updateScenePhase(.active)
        model.updateSpeechPreferences { $0.autoSpeak = true }
        model.sourceText = "Two tickets, please."
        var shown: [String] = []
        let finished = expectation(description: "Turn persisted")
        let captions = model.$translatedText.sink { shown.append($0) }
        let saved = store.$records.first(where: { !$0.isEmpty }).sink { _ in finished.fulfill() }
        defer { captions.cancel(); saved.cancel() }

        model.translateNow()
        await fulfillment(of: [finished, stopped], timeout: 3)

        XCTAssertTrue(shown.contains("请给我"), "The answer should still appear as it streams")
        XCTAssertFalse(shown.contains { $0.localizedCaseInsensitiveContains("think") || $0.contains("polite") })
        XCTAssertEqual(model.turns.map(\.translatedText), ["请给我两张票。"])
        XCTAssertEqual(TranslationStore(defaults: defaults, historyDirectory: directory).records, model.turns)
        XCTAssertEqual(output.spoken.map(\.speechString), ["请给我两张票。"])
        XCTAssertEqual(fixture.requestCount, 1)
    }

    func testReasoningWithoutAnAnswerAsksForAnotherModelAndQuotedTagsStayInTheTranslation() async throws {
        let thinking = completion(#"[{"index":0,"message":{"role":"assistant","content":"<think>Only planning.</think>\n"},"finish_reason":"stop"}]"#)
        let (api, configuration, fixture) = makeClient(body: thinking)
        var updates: [String] = []
        do {
            _ = try await api.translate(text: "Hello", configuration: configuration, apiKey: "fixture") { updates.append($0) }
            XCTFail("Reasoning alone must not be returned as a translation")
        } catch {
            let failure = error as? TranslationAPIError
            XCTAssertEqual(failure?.message, "模型只返回了思考过程，没有给出译文。请在接口设置中换用直接输出译文的模型，或在服务商处关闭思考输出。")
            XCTAssertEqual(failure?.recovery, .checkProvider)
        }
        XCTAssertTrue(updates.isEmpty)
        XCTAssertEqual(fixture.requestCount, 1, "The source must not be resent automatically")

        let quoted = completion(#"[{"index":0,"message":{"role":"assistant","content":"<think>标签</think>包起来"},"finish_reason":"stop"}]"#)
        let (quotingAPI, quotingConfiguration, _) = makeClient(body: quoted)
        let kept = try await quotingAPI.translate(text: "Wrap it in <think> tags.", configuration: quotingConfiguration, apiKey: "fixture")
        XCTAssertEqual(kept, "<think>标签</think>包起来")
    }

    func testBufferedStreamPublishesOrderedMainActorCaptionsBeforeReturning() async throws {
        let chunks = ["两", "张", "票"]
        let events = chunks.map { "data: {\"choices\":[{\"delta\":{\"content\":\"\($0)\"}}]}\n\n" }.joined()
        let stop = "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n"
        let (api, configuration, fixture) = makeClient(body: Data((events + stop).utf8), contentType: "text/event-stream")
        var updates: [String] = []
        let result = try await api.translate(text: "Two tickets", configuration: configuration, apiKey: "fixture") { text in
            MainActor.preconditionIsolated()
            updates.append(text)
        }
        XCTAssertEqual(updates, ["两", "两张", "两张票"])
        XCTAssertEqual(result, "两张票")
        XCTAssertEqual(fixture.requestCount, 1)
    }

    func testCancellationAtFirstCaptionSuppressesBufferedDeltasAndCompletion() async {
        let event = "data: {\"choices\":[{\"delta\":{\"content\":\"字\"}}]}\n\n"
        let stop = "data: {\"choices\":[{\"delta\":{},\"finish_reason\":\"stop\"}]}\n\n"
        let (api, configuration, fixture) = makeClient(body: Data((String(repeating: event, count: 100) + stop).utf8), contentType: "text/event-stream")
        var updates: [String] = []
        let request = Task {
            try await api.translate(text: "A long phrase", configuration: configuration, apiKey: "fixture") { text in
                updates.append(text)
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            _ = try await request.value
            XCTFail("A cancelled stream must not complete from buffered data")
        } catch {
            XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled)
        }
        XCTAssertEqual(updates, ["字"])
        XCTAssertEqual(fixture.requestCount, 1)
    }

    func testCompletedSSEClosesAnOtherwiseOpenTransport() async throws {
        let stopped = expectation(description: "Completed stream transport stopped")
        let body = Data("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"right\"},\"finish_reason\":\"stop\"}]}\n\n".utf8)
        let (api, configuration, _) = makeClient(body: body, contentType: "text/event-stream; charset=utf-8", finishes: false, onStop: { stopped.fulfill() })

        let result = try await api.translate(text: "Hello", configuration: configuration, apiKey: "test-key") { _ in }

        XCTAssertEqual(result, "right")
        await fulfillment(of: [stopped], timeout: 2)
    }

    func testCancellingSSEClosesTransportWithoutPublishingMoreText() async throws {
        let partial = expectation(description: "Partial translation received")
        let stopped = expectation(description: "Cancelled transport stopped")
        let body = Data("data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"partial\"}}]}\n\n".utf8)
        let (api, configuration, _) = makeClient(body: body, contentType: "text/event-stream", finishes: false, onStop: { stopped.fulfill() })
        var updates: [String] = []
        let request = Task {
            try await api.translate(text: "Hello", configuration: configuration, apiKey: "test-key") {
                updates.append($0)
                partial.fulfill()
            }
        }
        await fulfillment(of: [partial], timeout: 2)
        request.cancel()
        do {
            _ = try await request.value
            XCTFail("A cancelled request must not return a completed translation")
        } catch {
            XCTAssertTrue(error is CancellationError || (error as? URLError)?.code == .cancelled)
        }
        await fulfillment(of: [stopped], timeout: 2)
        XCTAssertEqual(updates, ["partial"])
    }

    func testOversizedJSONIsRejectedBeforePublishing() async throws {
        let body = completion("[{\"index\":0,\"message\":{\"role\":\"assistant\",\"content\":\"\(String(repeating: "x", count: 2_097_152))\"},\"finish_reason\":\"stop\"}]")
        let (api, configuration, _) = makeClient(body: body)
        var updates: [String] = []
        do {
            _ = try await api.translate(text: "Hello", configuration: configuration, apiKey: "test-key") { updates.append($0) }
            XCTFail("An oversized JSON response was accepted")
        } catch {
            XCTAssertEqual((error as? TranslationAPIError)?.message, "接口返回的数据过大。")
            XCTAssertTrue(updates.isEmpty)
        }
    }

    func testHTTPAuthenticationFailureKeepsLocalizedAdvice() async throws {
        let (api, configuration, _) = makeClient(body: Data(#"{"error":{"message":"unauthorized"}}"#.utf8), status: 401)
        do {
            _ = try await api.translate(text: "Hello", configuration: configuration, apiKey: "test-key") { _ in }
            XCTFail("A failed HTTP request was accepted")
        } catch {
            XCTAssertTrue((error as? TranslationAPIError)?.message.contains("API Key") == true)
        }
    }

    func testMalformedJSONDoesNotPublishATranslation() async throws {
        let (api, configuration, _) = makeClient(body: Data("{broken}".utf8))
        var updates: [String] = []
        do {
            _ = try await api.translate(text: "Hello", configuration: configuration, apiKey: "test-key") { updates.append($0) }
            XCTFail("Malformed JSON was accepted")
        } catch {
            XCTAssertEqual((error as? TranslationAPIError)?.message, "接口返回格式无法解析。")
            XCTAssertTrue(updates.isEmpty)
        }
    }

    func testSynthesizeSpeechPostsAuthenticatedRequestCachesRepliesAndHonorsCacheClear() async throws {
        let fakeMP3 = Data([0x49, 0x44, 0x33, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00])
        let (api, configuration, fixture) = makeClient(body: fakeMP3, contentType: "audio/mpeg", forSpeech: true)

        let first = try await api.synthesizeSpeech(
            text: "你好世界",
            configuration: configuration,
            apiKey: "speech-fixture",
            model: "tts-1-hd",
            voice: "coral",
            speed: 1.0
        )
        XCTAssertEqual(first, fakeMP3)
        XCTAssertEqual(fixture.requestCount, 1)
        let request = try XCTUnwrap(fixture.lastRequest)
        XCTAssertEqual(request.url, configuration.speechURL)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer speech-fixture")
        XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
        XCTAssertFalse(request.httpShouldHandleCookies)
        let bodyData = try XCTUnwrap(fixture.lastRequestBody)
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(payload["model"] as? String, "tts-1-hd")
        XCTAssertEqual(payload["voice"] as? String, "coral")
        XCTAssertEqual(payload["input"] as? String, "你好世界")
        XCTAssertEqual(payload["response_format"] as? String, "mp3")
        XCTAssertEqual(payload["speed"] as? Double, 1.0)

        let cached = try await api.synthesizeSpeech(
            text: "你好世界",
            configuration: configuration,
            apiKey: "speech-fixture",
            model: "tts-1-hd",
            voice: "coral",
            speed: 1.0
        )
        XCTAssertEqual(cached, fakeMP3)
        XCTAssertEqual(fixture.requestCount, 1)

        api.clearSpeechCache()
        let refetched = try await api.synthesizeSpeech(
            text: "你好世界",
            configuration: configuration,
            apiKey: "speech-fixture",
            model: "tts-1-hd",
            voice: "coral",
            speed: 1.0
        )
        XCTAssertEqual(refetched, fakeMP3)
        XCTAssertEqual(fixture.requestCount, 2)
    }

    func testSynthesizeSpeechRejectsUnapprovedEndpointAndNonAudioResponses() async {
        let (api, approved, fixture) = makeClient(body: Data([0x49, 0x44, 0x33]), contentType: "audio/mpeg", forSpeech: true)
        var unapproved = approved
        unapproved.approvedEndpoint = nil
        var system = approved
        system.service = .system
        for config in [unapproved, system] {
            do {
                _ = try await api.synthesizeSpeech(text: "Hello", configuration: config, apiKey: "fixture", model: "tts-1", voice: "nova", speed: 1.0)
                XCTFail("Unapproved endpoint must not send speech requests")
            } catch {
                XCTAssertTrue(error is TranslationAPIError)
            }
        }
        XCTAssertEqual(fixture.requestCount, 0)

        let (notFoundAPI, notFoundConfig, notFoundFixture) = makeClient(body: Data(), contentType: "application/json", status: 404, forSpeech: true)
        do {
            _ = try await notFoundAPI.synthesizeSpeech(text: "Hello", configuration: notFoundConfig, apiKey: "fixture", model: "tts-1", voice: "nova", speed: 1.0)
            XCTFail("404 must fail")
        } catch {
            XCTAssertTrue((error as? TranslationAPIError)?.message.contains("404") == true)
        }
        XCTAssertEqual(notFoundFixture.requestCount, 1)

        for (contentType, body) in [
            ("application/json", Data(#"{"error":{"message":"unsupported"}}"#.utf8)),
            ("application/octet-stream", Data(#"{"error":{"message":"unsupported"}}"#.utf8))
        ] {
            let (badAPI, badConfig, _) = makeClient(body: body, contentType: contentType, forSpeech: true)
            do {
                _ = try await badAPI.synthesizeSpeech(text: "Hello", configuration: badConfig, apiKey: "fixture", model: "tts-1", voice: "nova", speed: 1.0)
                XCTFail("Non-audio response must fail")
            } catch {
                XCTAssertEqual((error as? TranslationAPIError)?.message, "接口返回的不是音频数据。")
            }
        }
    }
}

@MainActor
final class TranslationAPIProvidingTests: XCTestCase {
    func testDefaultConnectionProbeUsesTranslationAPIWithoutStoreSideEffects() async throws {
        let api = ProbeTranslationAPI()
        try await api.testConnection(configuration: TranslationConfiguration(), apiKey: "key")
        XCTAssertEqual(api.texts, ["请仅回复 OK。"])
    }
}

@MainActor
private final class ProbeTranslationAPI: TranslationAPIProviding {
    var texts: [String] = []
    func fetchModels(configuration: TranslationConfiguration, apiKey: String) async throws -> [String] {
        XCTFail("A connection probe must not fetch the catalog"); return []
    }
    func translate(text: String, configuration: TranslationConfiguration, apiKey: String?, onPartial: TranslationPartialHandler?) async throws -> String {
        texts.append(text)
        return "OK"
    }
}

private final class ResponseTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant = ContinuousClock().now
    var now: ContinuousClock.Instant { lock.withLock { instant } }
    func advance(by duration: Duration) { lock.withLock { instant = instant.advanced(by: duration) } }
}

private final class TranslationResponseFixture: @unchecked Sendable {
    let body: Data
    let contentType: String?
    let status: Int
    let finishes: Bool
    let redirectTo: URL?
    let headers: [String: String]
    let onStop: (() -> Void)?
    private let lock = NSLock()
    private var requests = 0
    private var recordedRequest: URLRequest?
    private var recordedBody: Data?

    init(body: Data, contentType: String?, status: Int, finishes: Bool, redirectTo: URL?, headers: [String: String] = [:], onStop: (() -> Void)?) {
        self.body = body
        self.contentType = contentType
        self.status = status
        self.finishes = finishes
        self.redirectTo = redirectTo
        self.headers = headers
        self.onStop = onStop
    }

    var requestCount: Int { lock.withLock { requests } }
    var lastRequest: URLRequest? { lock.withLock { recordedRequest } }
    var lastRequestBody: Data? { lock.withLock { recordedBody } }
    func recordRequest(_ request: URLRequest) {
        let capturedBody: Data?
        if let httpBody = request.httpBody {
            capturedBody = httpBody
        } else if let stream = request.httpBodyStream {
            stream.open()
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            stream.close()
            capturedBody = data
        } else {
            capturedBody = nil
        }
        lock.withLock {
            requests += 1
            recordedRequest = request
            recordedBody = capturedBody
        }
    }
}

private final class TranslationResponseProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private static var fixtures: [URL: TranslationResponseFixture] = [:]
    private var activeFixture: TranslationResponseFixture?

    static func register(_ fixture: TranslationResponseFixture, for url: URL) {
        lock.withLock { fixtures[url] = fixture }
    }

    static func unregister(_ url: URL) {
        _ = lock.withLock { fixtures.removeValue(forKey: url) }
    }

    static func fixture(for url: URL) -> TranslationResponseFixture? {
        lock.withLock { fixtures[url] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let fixture = Self.lock.withLock({ Self.fixtures[url] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.unsupportedURL))
            return
        }
        activeFixture = fixture
        fixture.recordRequest(request)
        var headers = fixture.headers
        headers["Content-Type"] = fixture.contentType
        if let redirectTo = fixture.redirectTo { headers["Location"] = redirectTo.absoluteString }
        let response = HTTPURLResponse(url: url, statusCode: fixture.status, httpVersion: "HTTP/1.1", headerFields: headers)!
        if let redirectTo = fixture.redirectTo {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: redirectTo), redirectResponse: response)
            if fixture.finishes { client?.urlProtocolDidFinishLoading(self) }
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: fixture.body)
        if fixture.finishes { client?.urlProtocolDidFinishLoading(self) }
    }

    override func stopLoading() { activeFixture?.onStop?() }
}
