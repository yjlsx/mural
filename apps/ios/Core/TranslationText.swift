import Foundation

public enum TranslationText {
    public static func hasVisibleText(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let properties = scalar.properties
            return !properties.isWhitespace && !properties.isDefaultIgnorableCodePoint
                && properties.generalCategory != .control && properties.generalCategory != .format
        }
    }

    public static func mentionsReasoningTag(_ text: String) -> Bool {
        text.range(of: "<think>", options: .caseInsensitive) != nil
    }
}

/// Separates the answer from a leading `<think>` block. Some OpenAI-compatible gateways and local
/// model servers put a reasoning model's scratch work in the message content itself.
public struct ReasoningPreambleFilter: Sendable {
    private enum Phase: Sendable { case undecided, reasoning, answer }
    private static let opening = "<think>"
    private static let closing = "</think>"

    private var phase: Phase
    private var pending = ""
    private var awaitsAnswerStart = false
    public private(set) var answer = ""
    public private(set) var hidReasoning = false

    public init(isEnabled: Bool = true) {
        phase = isEnabled ? .undecided : .answer
    }

    public mutating func append(_ text: String) {
        switch phase {
        case .answer:
            guard awaitsAnswerStart else {
                answer.append(text)
                return
            }
            let rest = text.drop(while: \.isWhitespace)
            guard !rest.isEmpty else { return }
            awaitsAnswerStart = false
            answer.append(contentsOf: rest)
        case .undecided:
            pending.append(text)
            let start = pending.drop(while: \.isWhitespace).lowercased()
            if start.hasPrefix(Self.opening) {
                let raw = pending
                pending = ""
                phase = .reasoning
                hidReasoning = true
                skipReasoning(in: raw)
            } else if !Self.opening.hasPrefix(start) {
                answer = pending
                pending = ""
                phase = .answer
            }
        case .reasoning:
            skipReasoning(in: pending + text)
        }
    }

    /// Releases text that was held back while it could still have been the start of a tag.
    public mutating func finish() {
        guard phase == .undecided else { return }
        answer = pending
        pending = ""
        phase = .answer
    }

    private mutating func skipReasoning(in raw: String) {
        guard let end = raw.range(of: Self.closing, options: .caseInsensitive) else {
            pending = String(raw.suffix(Self.closing.count - 1))
            return
        }
        pending = ""
        phase = .answer
        awaitsAnswerStart = true
        append(String(raw[end.upperBound...]))
    }
}
