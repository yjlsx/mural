import Foundation
import MuralCore

final class TranslationRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(Self.allowedRedirect(from: task.originalRequest, response: response, to: request))
    }

    static func allowedRedirect(from original: URLRequest?, response: HTTPURLResponse, to redirected: URLRequest) -> URLRequest? {
        guard let sourceURL = response.url ?? original?.url,
              let targetURL = redirected.url,
              sourceURL.scheme?.lowercased() == "https",
              targetURL.scheme?.lowercased() == "https",
              let sourceHost = sourceURL.host?.lowercased(),
              let targetHost = targetURL.host?.lowercased(),
              sourceHost == targetHost,
              (sourceURL.port ?? 443) == (targetURL.port ?? 443),
              sourceURL.absoluteString != targetURL.absoluteString else {
            return nil
        }
        var safeRequest = redirected
        safeRequest.cachePolicy = .reloadIgnoringLocalCacheData
        safeRequest.httpShouldHandleCookies = false
        if let auth = original?.value(forHTTPHeaderField: "Authorization"),
           safeRequest.value(forHTTPHeaderField: "Authorization") == nil {
            safeRequest.setValue(auth, forHTTPHeaderField: "Authorization")
        }
        return safeRequest
    }
}

struct TranslationAPIError: LocalizedError, Equatable {
    enum Recovery: Equatable { case retry, checkProvider, shortenSource, reviewSource }
    let message: String
    var recovery: Recovery = .retry
    /// A brief network or server hiccup (timeout, dropped connection, HTTP 408/425/5xx without
    /// Retry-After). A failed live caption with this error does not stop the turn's final request.
    var isTransient = false
    var errorDescription: String? { message }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.message == rhs.message && lhs.recovery == rhs.recovery }

    static func failure(for error: Error) -> Self {
        if let service = error as? Self { return service }
        switch (error as? URLError)?.code {
        case .serverCertificateHasBadDate, .serverCertificateNotYetValid:
            return Self(message: "接口证书已过期或尚未生效。请核对 iPhone 的日期与时间；如果时间正确，请联系服务商检查证书。不需要重填 API Key。", recovery: .checkProvider)
        case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot:
            return Self(message: "iPhone 无法验证接口证书。请核对 HTTPS 地址；如果地址正确，请联系服务商检查证书链。不需要重填 API Key。", recovery: .checkProvider)
        case .appTransportSecurityRequiresSecureConnection, .secureConnectionFailed:
            return Self(message: "无法与接口建立符合系统要求的安全连接。请核对服务商的 HTTPS 地址和 TLS 配置，不要改用未加密的连接。", recovery: .checkProvider)
        case .clientCertificateRequired, .clientCertificateRejected:
            return Self(message: "接口需要客户端证书，或拒绝了现有证书。Mural 设置仅支持 API Key，请向服务商确认兼容的接口地址。", recovery: .checkProvider)
        case .notConnectedToInternet: return Self(message: "当前没有网络连接，请联网后再试。若其他 App 可以上网，请在 iPhone「设置」中确认已允许 Mural 翻译联网。")
        case .dataNotAllowed: return Self(message: "当前无法使用蜂窝数据。请连接 Wi‑Fi，或在 iPhone「设置 → 蜂窝网络」确认蜂窝数据已打开，并允许 Mural 翻译使用。")
        case .internationalRoamingOff: return Self(message: "数据漫游已关闭，无法通过蜂窝网络联网。请连接 Wi‑Fi，或在 iPhone「设置 → 蜂窝网络」打开数据漫游（运营商可能收取漫游费用）。")
        case .callIsActive: return Self(message: "通话期间当前网络无法传输数据。请结束通话或连接 Wi‑Fi 后再试。")
        case .networkConnectionLost: return Self(message: "与接口的连接已中断，请在网络稳定后再试。", isTransient: true)
        case .timedOut: return Self(message: "接口响应超时，请稍后再试。", isTransient: true)
        case .cannotFindHost, .dnsLookupFailed, .cannotConnectToHost: return Self(message: "无法连接到接口，请检查网络和接口地址。")
        default: return Self(message: "请求未完成，请检查网络和接口配置。")
        }
    }

    static func feedback(for error: Error) -> String { failure(for: error).message }
}

typealias TranslationPartialHandler = @MainActor @Sendable (String) -> Void

@MainActor
protocol TranslationAPIProviding {
    func fetchModels(configuration: TranslationConfiguration, apiKey: String) async throws -> [String]
    func translate(text: String, configuration: TranslationConfiguration, apiKey: String?, onPartial: TranslationPartialHandler?) async throws -> String
    func translate(text: String, configuration: TranslationConfiguration, apiKey: String?, context: [TranslationContextTurn], onPartial: TranslationPartialHandler?) async throws -> String
    func testConnection(configuration: TranslationConfiguration, apiKey: String?) async throws
    func synthesizeSpeech(text: String, configuration: TranslationConfiguration, apiKey: String?, model: String, voice: String, speed: Double) async throws -> Data
    func clearSpeechCache()
}

extension TranslationAPIProviding {
    func translate(text: String, configuration: TranslationConfiguration, apiKey: String?, context: [TranslationContextTurn], onPartial: TranslationPartialHandler?) async throws -> String {
        try await translate(text: text, configuration: configuration, apiKey: apiKey, onPartial: onPartial)
    }

    func testConnection(configuration: TranslationConfiguration, apiKey: String?) async throws {
        _ = try await translate(text: "请仅回复 OK。", configuration: configuration, apiKey: apiKey, onPartial: nil)
    }

    func synthesizeSpeech(text: String, configuration: TranslationConfiguration, apiKey: String?, model: String, voice: String, speed: Double) async throws -> Data {
        throw TranslationAPIError(message: "当前接口暂不支持 AI 朗读。")
    }

    func clearSpeechCache() {}
}

@MainActor
final class TranslationAPIClient: TranslationAPIProviding {
    private let transport: TranslationHTTPTransport
    private var speechCacheGeneration: UInt64 = 0

    init(session: URLSession? = nil, now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock().now }) {
        transport = TranslationHTTPTransport(session: session ?? URLSession(configuration: Self.providerSessionConfiguration()), now: now)
    }

    static func providerSessionConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 35
        configuration.timeoutIntervalForResource = 90
        configuration.httpMaximumConnectionsPerHost = 6
        configuration.waitsForConnectivity = false
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        return configuration
    }

    private func providerRequest(to endpoint: URL, apiKey: String) -> URLRequest {
        var request = URLRequest(url: endpoint)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpShouldHandleCookies = false
        request.setValue("no-store, no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        return request
    }

    func fetchModels(configuration: TranslationConfiguration, apiKey: String) async throws -> [String] {
        guard let endpoint = configuration.modelsURL else { throw TranslationAPIError(message: "请检查接口地址。") }
        guard !apiKey.isEmpty, !apiKey.contains(where: \.isWhitespace) else { throw TranslationAPIError(message: "请检查 API Key。") }
        var request = providerRequest(to: endpoint, apiKey: apiKey)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return try await transport.modelNames(for: request)
    }

    func translate(
        text: String,
        configuration: TranslationConfiguration,
        apiKey: String?,
        onPartial: TranslationPartialHandler? = nil
    ) async throws -> String {
        try await translate(text: text, configuration: configuration, apiKey: apiKey, context: [], onPartial: onPartial)
    }

    func translate(
        text: String,
        configuration: TranslationConfiguration,
        apiKey: String?,
        context: [TranslationContextTurn],
        onPartial: TranslationPartialHandler? = nil
    ) async throws -> String {
        guard configuration.isValid, let endpoint = configuration.endpointURL else {
            throw TranslationAPIError(message: "请先在设置中填写有效的接口地址和模型。")
        }
        guard configuration.service == .custom, configuration.hasApprovedEndpoint else {
            throw TranslationAPIError(message: "尚未授权此翻译接口，未发送原文。")
        }
        let cleanedKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !cleanedKey.isEmpty else { throw TranslationAPIError(message: "请先在设置中填写 API Key。") }
        let input = TranslationInput(text)
        guard !input.content.isEmpty else { throw TranslationAPIError(message: "没有检测到可翻译的内容。") }
        guard !input.exceedsLimit else {
            throw TranslationAPIError(message: "原文超过 5,000 字，请拆分后翻译。")
        }

        var request = providerRequest(to: endpoint, apiKey: cleanedKey)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(onPartial == nil ? "application/json" : "text/event-stream, application/json", forHTTPHeaderField: "Accept")
        let body = TranslationPrompts.chatCompletionBody(text: String(input.content), configuration: configuration, stream: onPartial != nil, context: context)
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try await transport.readResponse(
            request: request,
            sentTemperature: configuration.requestTemperature != nil,
            stripsReasoningPreamble: !TranslationText.mentionsReasoningTag(String(input.content)),
            onPartial: onPartial
        )
    }

    func synthesizeSpeech(text: String, configuration: TranslationConfiguration, apiKey: String?, model: String, voice: String, speed: Double) async throws -> Data {
        guard configuration.service == .custom, configuration.hasApprovedEndpoint, let endpoint = configuration.speechURL else {
            throw TranslationAPIError(message: "请先在设置中配置并授权自选接口。")
        }
        let cleanedKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !cleanedKey.isEmpty else { throw TranslationAPIError(message: "请先在设置中填写 API Key。") }
        let cleanedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedText.isEmpty else { throw TranslationAPIError(message: "没有可朗读的译文。") }
        let clampedSpeed = min(4.0, max(0.25, speed))
        let chosenModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosenVoice = voice.trimmingCharacters(in: .whitespacesAndNewlines)
        let effectiveModel = chosenModel.isEmpty ? ProviderSpeechVoice.defaultModel : chosenModel
        let effectiveVoice = chosenVoice.isEmpty ? ProviderSpeechVoice.defaultID : chosenVoice

        var request = providerRequest(to: endpoint, apiKey: cleanedKey)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("audio/mpeg, audio/aac, audio/wav, audio/*", forHTTPHeaderField: "Accept")
        let body: [String: Any] = [
            "model": effectiveModel,
            "input": String(cleanedText.prefix(4_096)),
            "voice": effectiveVoice,
            "response_format": "mp3",
            "speed": clampedSpeed
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let cacheKey = "\(endpoint.absoluteString)|\(effectiveModel)|\(effectiveVoice)|\(String(format: "%.2f", clampedSpeed))|\(cleanedText)"
        return try await transport.audioData(for: request, cacheKey: cacheKey, generation: speechCacheGeneration)
    }

    func clearSpeechCache() {
        speechCacheGeneration &+= 1
        let generation = speechCacheGeneration
        Task { await transport.clearSpeechCache(through: generation) }
    }
}

private actor TranslationHTTPTransport {
    private let session: URLSession
    private let redirectPolicy = TranslationRedirectPolicy()
    private let now: @Sendable () -> ContinuousClock.Instant
    private var retryWindows: [URL: ProviderRetryWindow] = [:]
    private var speechCache: [(key: String, data: Data)] = []
    private var speechCacheGeneration: UInt64 = 0

    init(session: URLSession, now: @escaping @Sendable () -> ContinuousClock.Instant) {
        self.session = session
        self.now = now
    }

    private func open(_ request: URLRequest) async throws -> (URLSession.AsyncBytes, HTTPURLResponse) {
        try Task.checkCancellation()
        guard let url = request.url else { throw URLError(.badURL) }
        let started = now()
        retryWindows = retryWindows.filter { $0.value.deadline > started }
        if let window = retryWindows[url] { throw window.failure(blockedLocally: true) }
        let (bytes, response) = try await session.bytes(for: request, delegate: redirectPolicy)
        guard let http = response as? HTTPURLResponse else {
            bytes.task.cancel()
            throw TranslationAPIError(message: "接口返回无效响应。")
        }
        if let window = ProviderRetryWindow(response: http, now: now()) {
            bytes.task.cancel()
            let effective = retryWindows[url].flatMap { $0.deadline > window.deadline ? $0 : nil } ?? window
            retryWindows[url] = effective
            throw effective.failure(blockedLocally: false)
        }
        if (200..<300).contains(http.statusCode), http.value(forHTTPHeaderField: "Content-Type") != nil,
           let type = http.mimeType?.lowercased(), ["text/html", "application/xhtml+xml"].contains(type) {
            bytes.task.cancel()
            throw TranslationAPIError(message: "此地址返回了网页，不是翻译 API。请核对服务商提供的 Base URL，不要填写官网登录地址。", recovery: .checkProvider)
        }
        return (bytes, http)
    }

    func clearSpeechCache(through generation: UInt64) {
        guard generation >= speechCacheGeneration else { return }
        speechCacheGeneration = generation
        speechCache.removeAll()
    }

    func audioData(for request: URLRequest, cacheKey: String, generation: UInt64) async throws -> Data {
        if generation > speechCacheGeneration {
            speechCacheGeneration = generation
            speechCache.removeAll()
        }
        if generation == speechCacheGeneration, let index = speechCache.firstIndex(where: { $0.key == cacheKey }) {
            let hit = speechCache.remove(at: index)
            speechCache.append(hit)
            return hit.data
        }
        let (bytes, http) = try await open(request)
        let task = bytes.task
        defer { task.cancel() }
        try Task.checkCancellation()
        if http.statusCode == 404 || http.statusCode == 405 {
            throw TranslationAPIError(message: "当前接口未提供 AI 语音合成接口（HTTP \(http.statusCode)）。")
        }
        guard (200..<300).contains(http.statusCode) else { throw Self.providerError(status: http.statusCode) }
        if let mime = http.mimeType?.lowercased(), mime == "application/json" || mime.hasSuffix("+json") || mime.hasPrefix("text/") {
            throw TranslationAPIError(message: "接口返回的不是音频数据。")
        }
        let audio = try await withTaskCancellationHandler {
            var data = Data()
            if http.expectedContentLength > 0 {
                data.reserveCapacity(min(Int(http.expectedContentLength), 524_288))
            }
            for try await byte in bytes {
                if data.count & 4095 == 0 { try Task.checkCancellation() }
                guard data.count < 8_388_608 else { throw TranslationAPIError(message: "音频响应过大。") }
                data.append(byte)
            }
            try Task.checkCancellation()
            guard !data.isEmpty else { throw TranslationAPIError(message: "接口没有返回可播放的音频。") }
            if data.first == UInt8(ascii: "{"),
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               object["error"] != nil {
                throw TranslationAPIError(message: "接口返回的不是音频数据。")
            }
            return data
        } onCancel: {
            task.cancel()
        }
        if generation == speechCacheGeneration {
            if speechCache.count >= 24 { speechCache.removeFirst() }
            speechCache.append((key: cacheKey, data: audio))
        }
        return audio
    }

    func modelNames(for request: URLRequest) async throws -> [String] {
        let (bytes, http) = try await open(request)
        let task = bytes.task
        defer { task.cancel() }
        try Task.checkCancellation()
        if http.statusCode == 404 || http.statusCode == 405 {
            throw TranslationAPIError(message: "未找到模型列表接口（HTTP \(http.statusCode)），请核对 Base URL（通常需含 /v1），或直接手动填写模型名称。")
        }
        guard (200..<300).contains(http.statusCode) else { throw Self.providerError(status: http.statusCode) }
        return try await withTaskCancellationHandler {
            var data = Data()
            if http.expectedContentLength > 0 {
                data.reserveCapacity(min(Int(http.expectedContentLength), 524_288))
            }
            for try await byte in bytes {
                if data.count & 4095 == 0 { try Task.checkCancellation() }
                guard data.count < 8_388_608 else { throw TranslationAPIError(message: "模型列表过大。") }
                data.append(byte)
            }
            try Task.checkCancellation()
            guard let names = Self.parseModelNames(from: data) else {
                throw TranslationAPIError(message: "该接口没有返回兼容的模型列表。")
            }
            guard !names.isEmpty else { throw TranslationAPIError(message: "该接口没有列出可用模型。") }
            return names
        } onCancel: {
            task.cancel()
        }
    }

    private static func parseModelNames(from data: Data) -> [String]? {
        var payload = data
        let utf8BOM: [UInt8] = [0xEF, 0xBB, 0xBF]
        if payload.starts(with: utf8BOM) { payload.removeFirst(utf8BOM.count) }
        guard let json = try? JSONSerialization.jsonObject(with: payload),
              let rawItems = extractModelItems(from: json) else { return nil }
        var names = Set<String>()
        for item in rawItems {
            let raw: String?
            if let text = item as? String {
                raw = text
            } else if let entry = item as? [String: Any] {
                raw = (entry["id"] as? String)
                    ?? (entry["name"] as? String)
                    ?? (entry["model"] as? String)
                    ?? (entry["model_name"] as? String)
            } else {
                continue
            }
            guard var value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { continue }
            if value.hasPrefix("models/"), value.count > 7 { value.removeFirst(7) }
            names.insert(value)
        }
        return names.sorted()
    }

    private static func extractModelItems(from json: Any) -> [Any]? {
        if let list = json as? [Any] { return list }
        guard let object = json as? [String: Any] else { return nil }
        for key in ["data", "models", "result", "items", "list"] {
            if let list = object[key] as? [Any] { return list }
            if let nested = object[key] as? [String: Any] {
                for nestedKey in ["data", "models", "items", "list"] {
                    if let list = nested[nestedKey] as? [Any] { return list }
                }
            }
        }
        return nil
    }

    func readResponse(request: URLRequest, sentTemperature: Bool, stripsReasoningPreamble: Bool, onPartial: TranslationPartialHandler?) async throws -> String {
        let (bytes, http) = try await open(request)
        defer { bytes.task.cancel() }
        try Task.checkCancellation()
        let transportTask = bytes.task
        return try await withTaskCancellationHandler {
            try await decodeResponse(bytes: bytes, http: http, sentTemperature: sentTemperature, stripsReasoningPreamble: stripsReasoningPreamble, onPartial: onPartial)
        } onCancel: {
            transportTask.cancel()
        }
    }

    @MainActor private static func publish(_ text: String, to handler: TranslationPartialHandler) throws {
        try Task.checkCancellation()
        handler(text)
    }

    private func decodeResponse(bytes: URLSession.AsyncBytes, http: HTTPURLResponse, sentTemperature: Bool, stripsReasoningPreamble: Bool, onPartial: TranslationPartialHandler?) async throws -> String {
        if http.statusCode == 413 { throw TranslationAPIError(message: "接口不接受这么长的请求。请缩短或拆分原文后再翻译。", recovery: .shortenSource) }
        if http.statusCode == 400 || http.statusCode == 422 {
            let advice = sentTemperature
                ? "请核对模型名称；若该模型不接受自定义温度（常见于推理模型），请在接口设置中打开「使用模型默认温度」。"
                : "请核对模型名称，并确认该模型支持对话补全接口。"
            throw TranslationAPIError(message: "接口未接受这次请求（HTTP \(http.statusCode)），原样重发通常无效。" + advice, recovery: .checkProvider)
        }
        guard (200..<300).contains(http.statusCode) else {
            throw Self.providerError(status: http.statusCode)
        }
        let mimeType = http.mimeType?.lowercased()
        var isJSON: Bool?
        if mimeType == "application/json" || mimeType?.hasSuffix("+json") == true {
            isJSON = true
        } else if mimeType == "text/event-stream" {
            isJSON = false
        }
        var data = Data()
        if isJSON == true, http.expectedContentLength > 0 {
            data.reserveCapacity(min(Int(http.expectedContentLength), 65_536))
        }
        let utf8BOM: [UInt8] = [0xEF, 0xBB, 0xBF]
        var decoder = TranslationStreamDecoder(stripsReasoningPreamble: stripsReasoningPreamble)
        var lastPublishAt: ContinuousClock.Instant?
        var pendingPartial: String?
        let publishInterval = Duration.milliseconds(30)
        var byteCount = 0
        do {
            for try await byte in bytes {
                byteCount &+= 1
                if byteCount & 1023 == 0 { try Task.checkCancellation() }
                if isJSON == nil {
                    data.append(byte)
                    guard data.count <= 65_536 else { throw TranslationStreamDecoder.Failure.tooLarge }
                    if data.count <= utf8BOM.count, utf8BOM.starts(with: data) { continue }
                    if [UInt8(9), 10, 13, 32].contains(byte) { continue }
                    // Some compatible endpoints omit Content-Type. Inspect this response, never retry it.
                    isJSON = byte == 123 || byte == 91
                    if isJSON == true, data.starts(with: utf8BOM) {
                        data.removeFirst(utf8BOM.count)
                    } else if isJSON == false {
                        for buffered in data {
                            if let update = try decoder.consume(byte: buffered), let onPartial {
                                let tick = now()
                                if lastPublishAt == nil || tick >= lastPublishAt!.advanced(by: publishInterval) {
                                    lastPublishAt = tick
                                    pendingPartial = nil
                                    try await Self.publish(update, to: onPartial)
                                } else {
                                    pendingPartial = update
                                }
                            }
                        }
                        data.removeAll(keepingCapacity: false)
                    }
                } else if isJSON == true {
                    guard data.count < 2_097_152 else { throw TranslationStreamDecoder.Failure.tooLarge }
                    data.append(byte)
                } else {
                    if let update = try decoder.consume(byte: byte), let onPartial {
                        let tick = now()
                        if lastPublishAt == nil || tick >= lastPublishAt!.advanced(by: publishInterval) {
                            lastPublishAt = tick
                            pendingPartial = nil
                            try await Self.publish(update, to: onPartial)
                        } else {
                            pendingPartial = update
                        }
                    }
                }
                if decoder.isTerminal { break }
            }
            if !decoder.isTerminal, let pendingPartial, let onPartial {
                try await Self.publish(pendingPartial, to: onPartial)
            }
            try Task.checkCancellation()
            if isJSON == true {
                let result = try TranslationStreamDecoder.completedText(from: data, stripsReasoningPreamble: stripsReasoningPreamble)
                if let onPartial { try await Self.publish(result, to: onPartial) }
                try Task.checkCancellation()
                return result
            }
            return try decoder.finish()
        } catch let failure as TranslationStreamDecoder.Failure {
            switch failure {
            case .malformed: throw TranslationAPIError(message: "接口返回格式无法解析。")
            case .provider: throw TranslationAPIError(message: "服务未完成翻译，请检查接口配置或稍后再试。")
            case .tooLarge: throw TranslationAPIError(message: "接口返回的数据过大。")
            case .empty: throw TranslationAPIError(message: "接口返回中没有译文。")
            case .incomplete: throw TranslationAPIError(message: "接口返回未完整结束，请重试。")
            case .outputLimit: throw TranslationAPIError(message: "译文达到接口的输出长度上限。请缩短或拆分原文后再翻译。", recovery: .shortenSource)
            case .notTranslation: throw TranslationAPIError(message: "接口返回的不是助手的翻译文本。请在接口设置中核对模型，选择能直接返回文字的对话模型。", recovery: .checkProvider)
            case .mixedResponses: throw TranslationAPIError(message: "接口在同一次翻译中返回了不同的回答编号，已停止拼接译文。请向服务商核对流式接口；原文未自动重发。", recovery: .checkProvider)
            case .refused: throw TranslationAPIError(message: "接口拒绝了这次翻译，没有返回完整译文。可核对原文，不会自动重发。", recovery: .reviewSource)
            case .reasoningOnly: throw TranslationAPIError(message: "模型只返回了思考过程，没有给出译文。请在接口设置中换用直接输出译文的模型，或在服务商处关闭思考输出。", recovery: .checkProvider)
            }
        }
    }

    private static func providerError(status: Int) -> TranslationAPIError {
        switch status {
        case 300..<400: TranslationAPIError(message: "接口要求跳转，已停止请求。请核对最终地址并重新授权。", recovery: .checkProvider)
        case 401: TranslationAPIError(message: "API Key 无效，请在设置中检查。", recovery: .checkProvider)
        case 402: TranslationAPIError(message: "服务商提示账户余额或额度不足（HTTP 402），原样重发通常无效。请到服务商处核对账单和用量上限，或在接口设置中换用其他服务。", recovery: .checkProvider)
        case 403: TranslationAPIError(message: "接口拒绝了请求，请检查权限或模型访问权。", recovery: .checkProvider)
        case 404: TranslationAPIError(message: "找不到接口或模型，请检查 Base URL 和模型名称。", recovery: .checkProvider)
        case 408, 425: TranslationAPIError(message: "接口没有及时收到完整请求（HTTP \(status)）。请检查网络后重试。", isTransient: true)
        case 429: TranslationAPIError(message: "接口限制了请求（HTTP 429），可能是请求过于频繁，也可能是额度已用完。请稍等片刻再重试；多次仍被限制时，请到服务商处核对用量上限。")
        case 400..<500: TranslationAPIError(message: "接口未接受这次请求（HTTP \(status)），原样重发通常无效。请核对 Base URL 和模型名称，或联系服务商。", recovery: .checkProvider)
        case 500, 502, 503, 504, 520..<530: TranslationAPIError(message: "接口服务暂时出错（HTTP \(status)），通常是服务商一侧的故障。请稍后重试；持续出现时请联系服务商。", isTransient: true)
        default: TranslationAPIError(message: "接口错误（HTTP \(status)），请稍后重试或联系服务商。")
        }
    }
}
