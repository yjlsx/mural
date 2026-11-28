import Foundation
import XCTest
import MuralCore
@testable import Mural

@MainActor
final class ControlledConversationAPI: TranslationAPIProviding {
    struct Request {
        let text: String
        let configuration: TranslationConfiguration
        let partial: (@MainActor (String) -> Void)?
        let continuation: CheckedContinuation<String, Error>
    }
    private(set) var requests: [Request] = []
    private var finished = Set<Int>()

    func translate(text: String, configuration: TranslationConfiguration, apiKey: String?, onPartial: (@MainActor (String) -> Void)?) async throws -> String {
        try await withCheckedThrowingContinuation {
            requests.append(Request(text: text, configuration: configuration, partial: onPartial, continuation: $0))
        }
    }

    func complete(_ index: Int, text: String = "译文") {
        guard requests.indices.contains(index), finished.insert(index).inserted else { return }
        requests[index].continuation.resume(returning: text)
    }

    func fail(_ index: Int) {
        guard requests.indices.contains(index), finished.insert(index).inserted else { return }
        requests[index].continuation.resume(throwing: URLError(.notConnectedToInternet))
    }

    func cleanup() {
        for index in requests.indices where !finished.contains(index) { fail(index) }
    }
}

@MainActor
final class TestConversationTransport: RealtimeSpeechTransporting {
    var onEvent: ((UUID, RealtimeSpeechEvent) -> Void)?
    private(set) var sessions: [UUID] = []
    private(set) var capturing = false
    var finish: (() async throws -> Void)?
    var testConnectionCount = 0

    func testConnection(configuration: RealtimeSpeechConfiguration, apiKey: String, languageHints: [ConversationLanguage]) async throws {
        testConnectionCount += 1
    }

    func start(sessionID: UUID, configuration: RealtimeSpeechConfiguration, apiKey: String, languageHints: [ConversationLanguage]) async throws {
        sessions.append(sessionID)
        onEvent?(sessionID, .requestingPermission)
        onEvent?(sessionID, .connecting)
        capturing = true
        onEvent?(sessionID, .capturing)
    }

    func finishInput(sessionID: UUID) async throws { capturing = false; try await finish?() }
    func cancel(sessionID: UUID) { capturing = false }

    func emit(_ message: String, sessionID: UUID? = nil) {
        guard let id = sessionID ?? sessions.last else { return }
        onEvent?(id, .message(Data(message.utf8)))
    }

    func commit(text: String = "Hello", speaker: String = "1", language: String = "en") throws {
        let message = try JSONSerialization.data(withJSONObject: ["tokens": [
            ["text": text, "is_final": true, "speaker": speaker, "language": language],
            ["text": "<end>", "is_final": true]
        ]])
        guard let id = sessions.last else { return }
        onEvent?(id, .message(message))
    }
}

@MainActor
final class TestConversationPlayer: ConversationSpeechPlaying {
    var onCompletion: ((ConversationSegmentID, Bool) -> Void)?
    private(set) var played: [ConversationSpeechItem] = []
    private(set) var modes: [ConversationAudioMode] = []
    private(set) var currentItem: ConversationSpeechItem?
    func play(_ item: ConversationSpeechItem, audioMode: ConversationAudioMode) throws {
        played.append(item)
        modes.append(audioMode)
        currentItem = item
    }
    func stop() {
        let cancelled = currentItem
        currentItem = nil
        if let cancelled { onCompletion?(cancelled.segmentID, false) }
    }
    func complete(_ index: Int, success: Bool = true) {
        if currentItem?.segmentID == played[index].segmentID { currentItem = nil }
        onCompletion?(played[index].segmentID, success)
    }
}

@MainActor
func settleConversationTasks() async {
    for _ in 0..<40 { await Task.yield() }
}

func conversationSegment(_ sequence: Int, sessionID: UUID, language: String = "en") -> TranscriptSegment {
    TranscriptSegment(id: ConversationSegmentID(sessionID: sessionID, sequence: sequence), speakerID: "1", languageCode: language, text: "source \(sequence)")
}
