import Foundation

public struct ProvisionalTranscriptSpan: Equatable, Sendable {
    public let speakerID: String?
    public let languageCode: String?
    public var text: String
}

public struct SonioxTranscriptUpdate: Sendable {
    public let segments: [TranscriptSegment]
    public let currentSpans: [ProvisionalTranscriptSpan]
    public let finished: Bool
}

public struct SonioxTranscriptDecoder: Sendable {
    public enum Failure: Error, Equatable, Sendable {
        case malformed, provider(code: Int?), tooLarge, terminated
    }

    private struct Token: Decodable {
        let text: String
        let isFinal: Bool
        let speaker: String?
        let language: String?
        let startMS: Int?
        let endMS: Int?

        enum CodingKeys: String, CodingKey {
            case text, speaker, language
            case isFinal = "is_final"
            case startMS = "start_ms"
            case endMS = "end_ms"
        }
    }

    private struct Message: Decodable {
        let tokens: [Token]?
        let finished: Bool?
        let errorCode: Int?
        let errorType: String?
        let errorMessage: String?

        enum CodingKeys: String, CodingKey {
            case tokens, finished
            case errorCode = "error_code"
            case errorType = "error_type"
            case errorMessage = "error_message"
        }
    }

    private struct Pending: Sendable {
        let speaker: String?
        let language: String?
        var text: String
        var byteCount: Int
        var startMS: Int?
        var endMS: Int?
    }

    private let sessionID: UUID
    private var sequence = 0
    private var pending: Pending?
    private var terminated = false

    public init(sessionID: UUID) { self.sessionID = sessionID }

    public mutating func consume(message data: Data) throws -> SonioxTranscriptUpdate {
        guard !terminated else { throw Failure.terminated }
        guard data.count <= 262_144 else { throw Failure.tooLarge }
        let message: Message
        do { message = try JSONDecoder().decode(Message.self, from: data) }
        catch { throw Failure.malformed }
        if message.errorCode != nil || message.errorType != nil || message.errorMessage != nil {
            throw Failure.provider(code: message.errorCode)
        }
        guard message.tokens != nil || message.finished == true else { throw Failure.malformed }
        let tokens = message.tokens ?? []
        guard tokens.count <= 2048 else { throw Failure.tooLarge }

        // Publish state only after the entire message passes validation.
        var candidate = self
        let update = try candidate.process(tokens: tokens, finished: message.finished == true)
        self = candidate
        return update
    }

    private mutating func process(tokens: [Token], finished: Bool) throws -> SonioxTranscriptUpdate {
        var segments: [TranscriptSegment] = []
        var provisional: [ProvisionalTranscriptSpan] = []
        var provisionalBytes = 0
        for token in tokens {
            if let start = token.startMS, start < 0 { throw Failure.malformed }
            if let end = token.endMS, end < 0 { throw Failure.malformed }
            if let start = token.startMS, let end = token.endMS, end < start { throw Failure.malformed }
            if token.text == "<end>" {
                if token.isFinal { commit(into: &segments) }
                continue
            }
            guard !token.text.isEmpty else { continue }
            if token.isFinal {
                if let pending, pending.speaker != token.speaker || pending.language != token.language {
                    commit(into: &segments)
                }
                let count = token.text.utf8.count
                guard (pending?.byteCount ?? 0) + count <= 16_384 else { throw Failure.tooLarge }
                if pending == nil {
                    pending = Pending(speaker: token.speaker, language: token.language, text: "", byteCount: 0, startMS: token.startMS, endMS: token.endMS)
                }
                pending?.text += token.text
                pending?.byteCount += count
                if pending?.startMS == nil { pending?.startMS = token.startMS }
                if let end = token.endMS {
                    let previousEnd = pending?.endMS ?? end
                    pending?.endMS = max(previousEnd, end)
                }
            } else {
                provisionalBytes += token.text.utf8.count
                guard provisionalBytes <= 16_384 else { throw Failure.tooLarge }
                appendSpan(ProvisionalTranscriptSpan(speakerID: token.speaker, languageCode: token.language, text: token.text), to: &provisional)
            }
        }
        if finished {
            commit(into: &segments)
            terminated = true
            return SonioxTranscriptUpdate(segments: segments, currentSpans: [], finished: true)
        }
        guard (pending?.byteCount ?? 0) + provisionalBytes <= 16_384 else { throw Failure.tooLarge }
        var current: [ProvisionalTranscriptSpan] = []
        if let pending {
            appendSpan(ProvisionalTranscriptSpan(speakerID: pending.speaker, languageCode: pending.language, text: pending.text), to: &current)
        }
        for span in provisional { appendSpan(span, to: &current) }
        return SonioxTranscriptUpdate(segments: segments, currentSpans: current, finished: false)
    }

    private func appendSpan(_ span: ProvisionalTranscriptSpan, to spans: inout [ProvisionalTranscriptSpan]) {
        if let last = spans.last, last.speakerID == span.speakerID, last.languageCode == span.languageCode {
            spans[spans.count - 1].text += span.text
        } else { spans.append(span) }
    }

    private mutating func commit(into segments: inout [TranscriptSegment]) {
        guard let value = pending else { return }
        pending = nil
        guard !value.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        segments.append(TranscriptSegment(
            id: ConversationSegmentID(sessionID: sessionID, sequence: sequence),
            speakerID: value.speaker, languageCode: value.language, text: value.text,
            startMS: value.startMS, endMS: value.endMS
        ))
        sequence += 1
    }
}
