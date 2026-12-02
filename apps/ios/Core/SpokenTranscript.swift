import Foundation

/// Keeps the words of one spoken turn when the recognizer silently starts a new
/// segment after a pause. Some iOS versions report only the words after the pause
/// in later partial and final results; without this the start of the turn would
/// vanish from the caption and from the final translation.
///
/// The reset rule is deliberately conservative: a new result only starts a new
/// segment when the previous one was long enough, the new one is clearly shorter
/// and the two do not share their opening characters. Ordinary revisions that
/// keep the beginning, or rewrite it at a similar length, replace the segment.
public struct SpokenTranscript: Equatable, Sendable {
    public private(set) var committed = ""
    private var segment = ""

    public init() {}

    public var text: String { Self.join(committed, segment) }

    /// Applies one recognizer result and returns the full turn text to show and translate.
    @discardableResult
    public mutating func update(_ result: String) -> String {
        let next = result.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !next.isEmpty else { return text }
        if !committed.isEmpty, Self.normalized(next).hasPrefix(Self.normalized(committed)) {
            // The recognizer went back to reporting the whole turn.
            committed = ""
            segment = next
        } else if Self.startsNewSegment(previous: segment, next: next) {
            // If the old segment already ends with the new words (the recognizer
            // re-reported only the tail of a whole-turn result), keep them once.
            committed = Self.join(committed, Self.dropping(next, fromEndOf: segment))
            segment = next
        } else {
            segment = next
        }
        return text
    }

    static let minimumSegmentLength = 6
    static let sharedOpeningLength = 3

    static func startsNewSegment(previous: String, next: String) -> Bool {
        let old = Array(normalized(previous)), new = Array(normalized(next))
        guard old.count >= minimumSegmentLength, new.count * 5 < old.count * 3 else { return false }
        let shared = zip(old, new).prefix(while: { $0.0 == $0.1 }).count
        return shared < min(sharedOpeningLength, new.count)
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    private static func dropping(_ tail: String, fromEndOf head: String) -> String {
        let headCharacters = Array(head), tailCharacters = Array(tail)
        guard tailCharacters.count <= headCharacters.count,
              zip(headCharacters.suffix(tailCharacters.count), tailCharacters).allSatisfy({ normalized(String($0.0)) == normalized(String($0.1)) })
        else { return head }
        return String(headCharacters.dropLast(tailCharacters.count)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func join(_ head: String, _ tail: String) -> String {
        guard let last = head.last else { return tail }
        guard let first = tail.first else { return head }
        return needsSpace(between: last, and: first) ? head + " " + tail : head + tail
    }

    private static func needsSpace(between last: Character, and first: Character) -> Bool {
        if last.isWhitespace || first.isWhitespace { return false }
        return !isUnspacedScript(last) || !isUnspacedScript(first)
    }

    /// Scripts written without spaces between words or sentences.
    private static func isUnspacedScript(_ character: Character) -> Bool {
        guard let scalar = character.unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x3000...0x303F, // CJK punctuation
             0x3040...0x30FF, // Hiragana, Katakana
             0x3400...0x4DBF, 0x4E00...0x9FFF, 0xF900...0xFAFF, // CJK ideographs
             0xFF00...0xFFEF, // Full-width forms
             0x0E00...0x0E7F: // Thai
            return true
        default:
            return false
        }
    }
}
