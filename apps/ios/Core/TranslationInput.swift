public struct TranslationInput: Sendable {
    public let content: Substring
    public let characterCount: Int

    public init(_ source: String) {
        if let first = source.firstIndex(where: { !$0.isWhitespace }),
           let last = source.lastIndex(where: { !$0.isWhitespace }), TranslationText.hasVisibleText(source) {
            content = source[first...last]
        } else {
            content = source[source.endIndex...]
        }
        characterCount = content.count
    }

    public var exceedsLimit: Bool { characterCount > TranslationConfiguration.maximumInputCharacters }
    public var canSubmit: Bool { !content.isEmpty && !exceedsLimit }
}
