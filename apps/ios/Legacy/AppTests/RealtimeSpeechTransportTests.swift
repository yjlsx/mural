import Foundation
import XCTest
import MuralCore
@testable import Mural

@MainActor
final class RealtimeSpeechTransportTests: XCTestCase {
    func testConnectionSendsConfigurationWithoutRequestingPermissionOrStartingAudio() async throws {
        let socket = TestRealtimeSocket()
        let audio = TestRealtimeAudio()
        let transport = RealtimeSpeechTransport(socketFactory: { socket }, audio: audio)

        try await transport.testConnection(configuration: .init(), apiKey: "fixture", languageHints: [.zh, .en])

        XCTAssertTrue(socket.opened)
        XCTAssertEqual(socket.sent.count, 1)
        XCTAssertFalse(audio.started)
        XCTAssertTrue(socket.cancelled)
    }

    func testConnectionTimeoutCancelsSocketWithoutStartingAudio() async throws {
        let socket = TestRealtimeSocket()
        socket.holdOpen = true
        let audio = TestRealtimeAudio()
        let opening = expectation(description: "Socket open started before timeout")
        socket.onOpen = { opening.fulfill() }
        let transport = RealtimeSpeechTransport(socketFactory: { socket }, audio: audio, sleep: { duration in
            XCTAssertEqual(duration, .seconds(15))
            await self.fulfillment(of: [opening], timeout: 2)
        })

        do {
            try await transport.testConnection(configuration: .init(), apiKey: "fixture", languageHints: [.zh, .en])
            XCTFail("A timed out connection test must fail")
        } catch let error as RealtimeSpeechError {
            XCTAssertEqual(error.message, "实时语音连接测试超时，请检查接口地址和网络。")
        }
        XCTAssertTrue(socket.cancelled)
        XCTAssertFalse(audio.started)
    }
    func testFirstMessageUsesDocumentedConfiguration() async throws {
        let socket = TestRealtimeSocket()
        let audio = TestRealtimeAudio()
        let transport = RealtimeSpeechTransport(socketFactory: { socket }, audio: audio)
        let id = UUID()
        try await transport.start(sessionID: id, configuration: RealtimeSpeechConfiguration(), apiKey: "fixture", languageHints: [.zh, .en])
        guard case .string(let text) = socket.sent.first else { return XCTFail("Configuration must be a JSON text frame") }
        let config = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        XCTAssertEqual(config["api_key"] as? String, "fixture")
        XCTAssertEqual(config["audio_format"] as? String, "s16le")
        XCTAssertEqual(config["sample_rate"] as? Int, 16_000)
        XCTAssertEqual(config["num_channels"] as? Int, 1)
        XCTAssertEqual(config["language_hints"] as? [String], ["zh", "en"])
        for key in ["enable_speaker_diarization", "enable_language_identification", "enable_endpoint_detection"] {
            XCTAssertEqual(config[key] as? Bool, true)
        }
        XCTAssertNil(config["type"])
        XCTAssertTrue(audio.started)
        transport.cancel(sessionID: id)
    }

    func testCancelledPermissionCannotOpenSocketOrStartCapture() async throws {
        let audio = TestRealtimeAudio()
        let permission = expectation(description: "Permission requested")
        audio.authorize = { await withCheckedContinuation { audio.permission = $0; permission.fulfill() } }
        let socket = TestRealtimeSocket()
        let transport = RealtimeSpeechTransport(socketFactory: { socket }, audio: audio)
        let id = UUID()
        let task = Task { try await transport.start(sessionID: id, configuration: RealtimeSpeechConfiguration(), apiKey: "fixture", languageHints: [.zh, .en]) }
        await fulfillment(of: [permission], timeout: 2)
        transport.cancel(sessionID: id)
        audio.permission?.resume(returning: true)
        _ = try? await task.value
        XCTAssertFalse(socket.opened)
        XCTAssertFalse(audio.started)
    }

    func testFinishSendsEmptyFrameAfterBufferedPCM() async throws {
        let socket = TestRealtimeSocket()
        let audio = TestRealtimeAudio()
        let transport = RealtimeSpeechTransport(socketFactory: { socket }, audio: audio)
        let id = UUID()
        try await transport.start(sessionID: id, configuration: RealtimeSpeechConfiguration(), apiKey: "fixture", languageHints: [.en, .zh])
        audio.pcm?(Data([1, 2, 3, 4]))
        try await transport.finishInput(sessionID: id)
        let frames = socket.sent.compactMap { message -> Data? in if case .data(let data) = message { return data }; return nil }
        XCTAssertEqual(frames, [Data([1, 2, 3, 4]), Data()])
        XCTAssertFalse(audio.started)
        transport.cancel(sessionID: id)
    }

    func testUnexpectedSocketClosureInterruptsCapture() async throws {
        let socket = TestRealtimeSocket()
        let audio = TestRealtimeAudio()
        let transport = RealtimeSpeechTransport(socketFactory: { socket }, audio: audio)
        let interrupted = expectation(description: "Interrupted")
        transport.onEvent = { _, event in if case .interrupted = event { interrupted.fulfill() } }
        let id = UUID()
        try await transport.start(sessionID: id, configuration: RealtimeSpeechConfiguration(), apiKey: "fixture", languageHints: [.en, .zh])
        await Task.yield()
        socket.close()
        await fulfillment(of: [interrupted], timeout: 2)
        XCTAssertFalse(audio.started)
    }

    func testOldSessionMessageCannotReachNewSession() async throws {
        let first = TestRealtimeSocket()
        let second = TestRealtimeSocket()
        var sockets = [first, second]
        let audio = TestRealtimeAudio()
        let transport = RealtimeSpeechTransport(socketFactory: { sockets.removeFirst() }, audio: audio)
        let old = UUID(), new = UUID()
        try await transport.start(sessionID: old, configuration: RealtimeSpeechConfiguration(), apiKey: "fixture", languageHints: [.en, .zh])
        transport.cancel(sessionID: old)
        var messages: [UUID] = []
        transport.onEvent = { id, event in if case .message = event { messages.append(id) } }
        try await transport.start(sessionID: new, configuration: RealtimeSpeechConfiguration(), apiKey: "fixture", languageHints: [.en, .zh])
        first.emit(.string("old"))
        await Task.yield()
        XCTAssertTrue(messages.isEmpty)
        XCTAssertTrue(audio.started)
        transport.cancel(sessionID: new)
    }

    func testConnectionTimeoutCancelsResources() async throws {
        let socket = TestRealtimeSocket(), audio = TestRealtimeAudio()
        socket.holdOpen = true
        var clock: CheckedContinuation<Void, Error>?
        let pending = expectation(description: "Timeout scheduled")
        let interrupted = expectation(description: "Connection interrupted")
        let transport = RealtimeSpeechTransport(socketFactory: { socket }, audio: audio, sleep: { duration in
            XCTAssertEqual(duration, .seconds(15))
            try await withCheckedThrowingContinuation { clock = $0; pending.fulfill() }
        })
        transport.onEvent = { _, event in if case .interrupted = event { interrupted.fulfill() } }
        let id = UUID()
        let start = Task { try await transport.start(sessionID: id, configuration: .init(), apiKey: "fixture", languageHints: [.zh, .en]) }
        await fulfillment(of: [pending], timeout: 2)
        clock?.resume(); clock = nil
        await fulfillment(of: [interrupted], timeout: 2)
        _ = try? await start.value
        XCTAssertFalse(audio.started)
        XCTAssertTrue(socket.cancelled)
        XCTAssertTrue(socket.sent.isEmpty)
    }

    func testRouteAndBackgroundInterruptionsReleaseCapture() async throws {
        for reason in ["route lost", "background"] {
            let socket = TestRealtimeSocket(), audio = TestRealtimeAudio()
            let transport = RealtimeSpeechTransport(socketFactory: { socket }, audio: audio)
            let interrupted = expectation(description: reason)
            transport.onEvent = { _, event in if case .interrupted = event { interrupted.fulfill() } }
            try await transport.start(sessionID: UUID(), configuration: .init(), apiKey: "fixture", languageHints: [.en, .zh])
            audio.interruption?(reason)
            await fulfillment(of: [interrupted], timeout: 2)
            XCTAssertFalse(audio.started)
            XCTAssertTrue(socket.cancelled)
        }
    }

    func testNetworkCongestionStopsCaptureRatherThanDroppingAudio() async throws {
        let socket = TestRealtimeSocket(), audio = TestRealtimeAudio()
        let transport = RealtimeSpeechTransport(socketFactory: { socket }, audio: audio)
        let interrupted = expectation(description: "Overflow interrupted capture once")
        transport.onEvent = { _, event in if case .interrupted = event { interrupted.fulfill() } }
        try await transport.start(sessionID: UUID(), configuration: .init(), apiKey: "fixture", languageHints: [.en, .zh])
        audio.pcm?(Data(repeating: 0, count: 64_000))
        for _ in 0..<100 { audio.pcm?(Data([0, 0])) }
        await fulfillment(of: [interrupted], timeout: 2)
        XCTAssertFalse(audio.started)
        XCTAssertTrue(socket.cancelled)
    }
}

@MainActor
final class TestRealtimeAudio: RealtimeAudioCapturing {
    var started = false
    var pcm: (@Sendable (Data) -> Void)?
    var permission: CheckedContinuation<Bool, Never>?
    var authorize: (() async -> Bool)?
    var interruption: (@Sendable (String) -> Void)?
    func requestPermission() async -> Bool { if let authorize { return await authorize() }; return true }
    func start(onPCM: @escaping @Sendable (Data) -> Void, onInterruption: @escaping @Sendable (String) -> Void) throws { started = true; pcm = onPCM; interruption = onInterruption }
    func stop() { started = false; pcm = nil; interruption = nil }
}

@MainActor
final class TestRealtimeSocket: RealtimeSocketConnection {
    var opened = false
    var sent: [URLSessionWebSocketTask.Message] = []
    var holdOpen = false
    var cancelled = false
    var onOpen: (() -> Void)?
    private var opening: CheckedContinuation<Void, Error>?
    private var receiver: CheckedContinuation<URLSessionWebSocketTask.Message, Error>?
    func open(url: URL, maximumMessageBytes: Int) async throws {
        guard !cancelled else { throw CancellationError() }
        opened = true
        if holdOpen {
            try await withCheckedThrowingContinuation {
                opening = $0
                onOpen?()
            }
        } else {
            onOpen?()
        }
    }
    func send(_ message: URLSessionWebSocketTask.Message) async throws { sent.append(message) }
    func receive() async throws -> URLSessionWebSocketTask.Message {
        try await withCheckedThrowingContinuation { receiver = $0 }
    }
    func emit(_ message: URLSessionWebSocketTask.Message) { let value = receiver; receiver = nil; value?.resume(returning: message) }
    func close() { let value = receiver; receiver = nil; value?.resume(throwing: URLError(.networkConnectionLost)) }
    func cancel() {
        cancelled = true
        let value = opening; opening = nil; value?.resume(throwing: CancellationError())
        close()
    }
}
