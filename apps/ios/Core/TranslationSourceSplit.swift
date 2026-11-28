public enum TranslationSourceSplit {
    public static func boundary(in text: String) -> String.Index? { boundary(for: TranslationInput(text)) }

    public static func boundary(for input: TranslationInput) -> String.Index? {
        let limit = TranslationConfiguration.maximumInputCharacters
        guard input.characterCount >= 2 else { return nil }
        let text = input.content
        let half = (min(input.characterCount, 2 * limit) + 1) / 2
        let target = text.index(text.startIndex, offsetBy: half)
        let radius = max(8, half / 4)
        let minimumFront = input.characterCount > limit ? (input.characterCount - 1) % limit + 1 : 1
        let searchFloor = max(1, half - radius)
        var start = text.index(target, offsetBy: max(minimumFront, searchFloor) - half)
        if minimumFront > searchFloor {
            let floor = text.index(start, offsetBy: searchFloor - minimumFront)
            while start > floor {
                let previous = text.index(before: start)
                guard text[previous].isWhitespace else { break }
                start = previous
            }
        }
        let end = text.index(target, offsetBy: min(radius, min(limit, input.characterCount - 1) - half))
        func nearest(where accepts: (String.Index) -> Bool) -> String.Index? {
            let left = text[start...target].indices.reversed().first(where: accepts)
            let right = text[target...end].indices.first(where: accepts)
            guard let left, let right else { return left ?? right }
            return text.distance(from: left, to: target) <= text.distance(from: target, to: right) ? left : right
        }
        return nearest { endsSentence(in: text, at: $0) }
            ?? nearest { text[$0].isWhitespace || text[text.index(before: $0)].isWhitespace } ?? target
    }

    private static let closingMarks: Set<Character> = Set("\"'”’»›」』）】〕〉》)]}")
    private static let standaloneEndings: Set<Character> = Set("。！？؟।॥")
    private static let spacedEndings: Set<Character> = Set(".!?…")

    private static func endsSentence(in text: Substring, at cut: String.Index) -> Bool {
        var previous = text.index(before: cut)
        if text[previous].isNewline { return true }
        let next = text[cut]
        guard !closingMarks.contains(next), !standaloneEndings.contains(next), !spacedEndings.contains(next) else { return false }
        while closingMarks.contains(text[previous]) {
            guard previous > text.startIndex else { return false }
            previous = text.index(before: previous)
        }
        let ending = text[previous]
        return standaloneEndings.contains(ending) || (spacedEndings.contains(ending) && next.isWhitespace)
    }
}
