import Foundation

public struct LiveCaption: Equatable, Sendable {
    private static let wordBoundary = try? NSRegularExpression(pattern: #"\b"#, options: .useUnicodeWordBoundaries)
    public let repeated: String
    public let tentative: String

    public static func canCarryPreview(from source: String, into transcript: String) -> Bool {
        compatiblePrefixEnd(from: source, into: transcript) != nil
    }

    public static func pendingSourceExcerpt(after source: String, in transcript: String) -> String? {
        guard let boundary = compatiblePrefixEnd(from: source, into: transcript), boundary != transcript.endIndex else { return nil }
        let remaining = transcript[boundary...].drop(while: \.isWhitespace)
        guard !remaining.isEmpty else { return nil }
        let excerpt = remaining.prefix(24)
        return String(excerpt) + (excerpt.endIndex == remaining.endIndex ? "" : "…")
    }

    private static func compatiblePrefixEnd(from source: String, into transcript: String) -> String.Index? {
        guard !source.isEmpty else { return nil }
        if transcript == source { return transcript.endIndex }
        guard transcript.starts(with: source) else { return nil }
        let boundary = transcript.index(transcript.startIndex, offsetBy: source.count)
        guard !splitsNumericExpression(at: boundary, in: transcript) else { return nil }
        if transcript[boundary].isWhitespace { return boundary }
        let rest = NSRange(boundary..<transcript.endIndex, in: transcript)
        guard wordBoundary?.firstMatch(in: transcript, options: [.anchored, .withTransparentBounds], range: rest) != nil else { return nil }
        return boundary
    }

    private static func splitsNumericExpression(at boundary: String.Index, in text: String) -> Bool {
        func numeral(_ character: Character) -> Bool {
            let category = character.unicodeScalars.first?.properties.generalCategory
            return category == .decimalNumber || category == .otherNumber
        }
        func horizontalSpace(_ character: Character) -> Bool { character.isWhitespace && !character.isNewline }
        func separator(_ character: Character) -> Bool { ".,٫٬:：/／⁄-–'’，．".contains(character) }
        let left = text[..<boundary].reversed().drop(while: horizontalSpace)
        let right = text[boundary...].drop(while: horizontalSpace)
        guard let previous = left.first, let next = right.first else { return false }
        if numeral(previous) {
            if numeral(next) || "%％﹪٪‰‱؉؊".contains(next) { return true }
            return separator(next) && right.dropFirst().drop(while: horizontalSpace).first.map(numeral) == true
        }
        return separator(previous) && numeral(next) && left.dropFirst().drop(while: horizontalSpace).first.map(numeral) == true
    }

    public init(previous: String = "", current: String = "") {
        var boundary = current.startIndex
        for character in previous {
            guard boundary != current.endIndex, character == current[boundary] else { break }
            current.formIndex(after: &boundary)
        }
        repeated = String(current[..<boundary])
        tentative = String(current[boundary...])
    }
}
