import Foundation
import MuralCore

enum RealtimeSpeechEvent {
    case requestingPermission, connecting, capturing, message(Data), interrupted(String), closed
}

@MainActor
protocol RealtimeSpeechTransporting: AnyObject {
    var onEvent: ((UUID, RealtimeSpeechEvent) -> Void)? { get set }
    func start(sessionID: UUID, configuration: RealtimeSpeechConfiguration, apiKey: String, languageHints: [ConversationLanguage]) async throws
    func testConnection(configuration: RealtimeSpeechConfiguration, apiKey: String, languageHints: [ConversationLanguage]) async throws
    func finishInput(sessionID: UUID) async throws
    func cancel(sessionID: UUID)
}

@MainActor
protocol RealtimeSocketConnection: AnyObject {
    func open(url: URL, maximumMessageBytes: Int) async throws
    func send(_ message: URLSessionWebSocketTask.Message) async throws
    func receive() async throws -> URLSessionWebSocketTask.Message
    func cancel()
}

@MainActor
final class RealtimeSpeechTransport: RealtimeSpeechTransporting {
    var onEvent: ((UUID, RealtimeSpeechEvent) -> Void)?
    private let socketFactory: () -> any RealtimeSocketConnection
    private let audio: any RealtimeAudioCapturing
    private let sleep: (Duration) async throws -> Void
    private var sessionID: UUID?
    private var socket: (any RealtimeSocketConnection)?
    private var pcm: RealtimePCMBuffer?
    private var writer: Task<Void, Error>?
    private var receiver: Task<Void, Never>?
    private var timeout: Task<Void, Never>?

    init(socketFactory: (() -> any RealtimeSocketConnection)? = nil, audio: (any RealtimeAudioCapturing)? = nil, sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.socketFactory = socketFactory ?? { URLSessionRealtimeSocket() }
        self.audio = audio ?? RealtimeAudioCapture()
        self.sleep = sleep
    }

    func testConnection(configuration: RealtimeSpeechConfiguration, apiKey: String, languageHints: [ConversationLanguage]) async throws {
        guard configuration.isValid, let url = configuration.validatedURL, !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RealtimeSpeechError(message: "请先配置有效的实时语音接口、模型和 Key。")
        }
        let connection = socketFactory()
        let message = try configurationMessage(configuration: configuration, apiKey: apiKey, languageHints: languageHints)
        let sleep = self.sleep
        do {
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask { @MainActor in
                    try Task.checkCancellation()
                    try await connection.open(url: url, maximumMessageBytes: 262_144)
                    try Task.checkCancellation()
                    try await connection.send(.string(String(decoding: message, as: UTF8.self)))
                }
                group.addTask { @MainActor in
                    defer { connection.cancel() }
                    try await sleep(.seconds(15))
                    throw RealtimeSpeechError(message: "实时语音连接测试超时，请检查接口地址和网络。")
                }
                defer { group.cancelAll() }
                try await group.next()
            }
            connection.cancel()
        } catch is CancellationError {
            connection.cancel()
            throw CancellationError()
        } catch {
            connection.cancel()
            if let error = error as? RealtimeSpeechError { throw error }
            throw RealtimeSpeechError(message: "实时语音连接测试失败，请检查接口、模型、Key 和网络。")
        }
    }

    func start(sessionID id: UUID, configuration: RealtimeSpeechConfiguration, apiKey: String, languageHints: [ConversationLanguage]) async throws {
        if let current = sessionID { cancel(sessionID: current) }
        guard configuration.isValid, let url = configuration.validatedURL, !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw RealtimeSpeechError(message: "请先配置有效的实时语音接口、模型和 Key。")
        }
        sessionID = id
        onEvent?(id, .requestingPermission)
        let allowed = await audio.requestPermission()
        try ensureCurrent(id)
        guard allowed else {
            cancel(sessionID: id)
            throw RealtimeSpeechError(message: "请在系统设置中允许麦克风权限。")
        }
        let connection = socketFactory()
        socket = connection
        onEvent?(id, .connecting)
        timeout = Task { [weak self, sleep] in
            do { try await sleep(.seconds(15)) } catch { return }
            self?.fail(id, message: "实时语音连接超时，请检查接口地址和网络。")
        }
        do {
            try await connection.open(url: url, maximumMessageBytes: 262_144)
            try ensureCurrent(id)
            let data = try configurationMessage(configuration: configuration, apiKey: apiKey, languageHints: languageHints)
            try await connection.send(.string(String(decoding: data, as: UTF8.self)))
            try ensureCurrent(id)
            let buffer = RealtimePCMBuffer()
            pcm = buffer
            try audio.start(onPCM: { [weak self] data in
                guard buffer.append(data) else {
                    guard buffer.claimFailureNotification() else { return }
                    Task { @MainActor [weak self] in self?.fail(id, message: "音频发送积压超过两秒，会话已结束。") }
                    return
                }
            }, onInterruption: { [weak self] reason in
                guard buffer.claimFailureNotification(forInterruption: true) else { return }
                Task { @MainActor [weak self] in self?.fail(id, message: reason) }
            })
            timeout?.cancel(); timeout = nil
            onEvent?(id, .capturing)
            writer = Task { [weak self] in
                do {
                    for await _ in buffer.signals {
                        try Task.checkCancellation()
                        while let frame = buffer.take() {
                            try await connection.send(.data(frame))
                            buffer.sent(byteCount: frame.count)
                            try Task.checkCancellation()
                        }
                        if buffer.inputHasDrained { try await connection.send(.data(Data())); return }
                    }
                } catch {
                    self?.fail(id, message: "实时语音连接中断，请检查网络。")
                    throw error
                }
            }
            receiver = Task { [weak self] in
                do {
                    while !Task.isCancelled {
                        let frame = try await connection.receive()
                        guard let self, self.sessionID == id, !Task.isCancelled else { return }
                        let data: Data
                        switch frame {
                        case .data(let bytes): data = bytes
                        case .string(let text): data = Data(text.utf8)
                        @unknown default: throw RealtimeSpeechError(message: "无法解析实时语音消息。")
                        }
                        guard data.count <= 262_144 else { throw RealtimeSpeechError(message: "实时语音消息过大。") }
                        self.onEvent?(id, .message(data))
                    }
                } catch { self?.fail(id, message: "实时语音连接中断，请检查网络。") }
            }
        } catch {
            if sessionID == id { cancel(sessionID: id) }
            if error is CancellationError { throw error }
            throw RealtimeSpeechError(message: "实时语音启动失败，请检查接口、模型、Key 和网络。")
        }
    }

    func finishInput(sessionID id: UUID) async throws {
        try ensureCurrent(id)
        audio.stop()
        pcm?.finish()
        try await writer?.value
        try ensureCurrent(id)
    }

    func cancel(sessionID id: UUID) {
        guard sessionID == id else { return }
        sessionID = nil
        timeout?.cancel(); timeout = nil
        audio.stop()
        pcm?.cancel(); pcm = nil
        writer?.cancel(); writer = nil
        receiver?.cancel(); receiver = nil
        socket?.cancel(); socket = nil
    }

    private func ensureCurrent(_ id: UUID) throws {
        guard sessionID == id else { throw CancellationError() }
        try Task.checkCancellation()
    }

    private func configurationMessage(configuration: RealtimeSpeechConfiguration, apiKey: String, languageHints: [ConversationLanguage]) throws -> Data {
        try JSONSerialization.data(withJSONObject: [
            "api_key": apiKey, "model": configuration.model.trimmingCharacters(in: .whitespacesAndNewlines),
            "audio_format": "s16le", "sample_rate": 16_000, "num_channels": 1,
            "language_hints": languageHints.map(\.rawValue), "enable_speaker_diarization": true,
            "enable_language_identification": true, "enable_endpoint_detection": true
        ])
    }

    private func fail(_ id: UUID, message: String) {
        guard sessionID == id else { return }
        onEvent?(id, .interrupted(message))
        cancel(sessionID: id)
        onEvent?(id, .closed)
    }
}

@MainActor
private final class URLSessionRealtimeSocket: NSObject, RealtimeSocketConnection, URLSessionWebSocketDelegate {
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var opening: CheckedContinuation<Void, Error>?

    func open(url: URL, maximumMessageBytes: Int) async throws {
        cancel()
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        let socket = session.webSocketTask(with: url)
        socket.maximumMessageSize = maximumMessageBytes
        self.session = session
        task = socket
        try await withCheckedThrowingContinuation { continuation in
            opening = continuation
            socket.resume()
        }
    }

    func send(_ message: URLSessionWebSocketTask.Message) async throws {
        guard let task else { throw CancellationError() }
        try await task.send(message)
    }

    func receive() async throws -> URLSessionWebSocketTask.Message {
        guard let task else { throw CancellationError() }
        return try await task.receive()
    }

    func cancel() {
        let continuation = opening; opening = nil
        task?.cancel(with: .goingAway, reason: nil); task = nil
        session?.invalidateAndCancel(); session = nil
        continuation?.resume(throwing: CancellationError())
    }

    nonisolated func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        Task { @MainActor [weak self] in
            guard let self, self.task === webSocketTask else { return }
            let continuation = self.opening; self.opening = nil
            continuation?.resume()
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.task === task else { return }
            let continuation = self.opening; self.opening = nil
            continuation?.resume(throwing: URLError(.cannotConnectToHost))
        }
    }

    nonisolated func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        Task { @MainActor [weak self] in
            guard let self, self.task === webSocketTask else { return }
            let continuation = self.opening; self.opening = nil
            continuation?.resume(throwing: URLError(.networkConnectionLost))
        }
    }
}
