public struct ReplyDirection: Equatable, Sendable {
    public let source: ConversationLanguage
    public let target: ConversationLanguage

    public init?(to turn: TranslationRecord, choosing destination: ConversationLanguage? = nil) {
        let languages = ConversationLanguage.allCases
        let recorded = languages.first(where: { $0.title == turn.effectiveSourceLanguage })
        guard let source = languages.first(where: { $0.title == turn.targetLanguage }),
              let target = turn.sourceLanguage == "自动识别" ? (destination ?? recorded) : recorded,
              source != target else { return nil }
        self.source = source
        self.target = target
    }

    public init?(sourceTitle: String, targetTitle: String) {
        let languages = ConversationLanguage.allCases
        guard let source = languages.first(where: { $0.title == sourceTitle }),
              let target = languages.first(where: { $0.title == targetTitle }),
              source != target else { return nil }
        self.source = source
        self.target = target
    }
}

public struct TurnLanguagePair: Equatable, Sendable {
    public enum Lane: Equatable, Sendable { case forward, reverse, neutral }

    private let source: ConversationLanguage
    private let target: ConversationLanguage

    public init?(source: String, target: String) {
        guard let from = ConversationLanguage.allCases.first(where: { $0.title == source }),
              let to = ConversationLanguage.allCases.first(where: { $0.title == target }), from != to else { return nil }
        self.source = from
        self.target = to
    }

    public init?(turn: TranslationRecord) {
        self.init(source: turn.effectiveSourceLanguage, target: turn.targetLanguage)
    }

    public func lane(relativeTo first: Self?) -> Lane {
        guard let first, first != self else { return .forward }
        return source == first.target && target == first.source ? .reverse : .neutral
    }
}
