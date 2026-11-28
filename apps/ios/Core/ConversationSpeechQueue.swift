import Foundation

public struct ConversationSpeechItem: Equatable, Sendable {
    public let segmentID: ConversationSegmentID
    public let targetLanguage: ConversationLanguage
    public let text: String
    public let voiceIdentifier: String?
    public let rate: SpeechRate

    public init(segmentID: ConversationSegmentID, targetLanguage: ConversationLanguage, text: String, voiceIdentifier: String? = nil, rate: SpeechRate = .normal) {
        self.segmentID = segmentID
        self.targetLanguage = targetLanguage
        self.text = text
        self.voiceIdentifier = voiceIdentifier
        self.rate = rate
    }
}

public struct ConversationSpeechQueue: Sendable {
    private var waiting: [ConversationSpeechItem] = []
    private var current: ConversationSpeechItem?
    private var characters = 0

    public init() {}

    public mutating func enqueue(_ item: ConversationSpeechItem) -> Bool {
        guard !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              waiting.count + (current == nil ? 0 : 1) < 10,
              item.text.count <= 2000 - characters,
              !waiting.contains(where: { $0.segmentID == item.segmentID && $0.targetLanguage == item.targetLanguage }),
              !(current?.segmentID == item.segmentID && current?.targetLanguage == item.targetLanguage) else { return false }
        waiting.append(item)
        characters += item.text.count
        return true
    }

    public mutating func next() -> ConversationSpeechItem? {
        guard current == nil, !waiting.isEmpty else { return nil }
        current = waiting.removeFirst()
        return current
    }

    public mutating func complete(id: ConversationSegmentID) {
        guard let current, current.segmentID == id else { return }
        characters -= current.text.count
        self.current = nil
    }

    public mutating func retain(segmentIDs: Set<ConversationSegmentID>) {
        waiting.removeAll { !segmentIDs.contains($0.segmentID) }
        if let current, !segmentIDs.contains(current.segmentID) { self.current = nil }
        characters = waiting.reduce(0) { $0 + $1.text.count } + (current?.text.count ?? 0)
    }

    public mutating func cancelAll() { waiting = []; current = nil; characters = 0 }
}
