import Foundation
import MuralCore

struct ConversationTranslationRequestID: Hashable {
    let segmentID: ConversationSegmentID
    let target: ConversationLanguage
}

@MainActor
final class ConversationTranslationScheduler {
    var onUpdate: ((ConversationSegmentID, ConversationTranslationUpdate) -> Void)?
    private let api: any TranslationAPIProviding
    private struct Job {
        let id: ConversationTranslationRequestID
        let text: String
        let configuration: TranslationConfiguration
        let apiKey: String
    }
    private struct Active {
        let token: UUID
        let task: Task<Void, Never>
    }
    private var waiting: [Job] = []
    private var active: [ConversationTranslationRequestID: Active] = [:]

    init(api: any TranslationAPIProviding) { self.api = api }

    @discardableResult
    func enqueue(segment: TranscriptSegment, targets: [ConversationLanguage], configuration: TranslationConfiguration, apiKey: String) -> Bool {
        guard let code = segment.languageCode, let source = ConversationLanguage(serviceCode: code) else { return false }
        var seen = Set<ConversationLanguage>()
        let targets = targets.filter { $0 != source && seen.insert($0).inserted }
        let jobs = targets.compactMap { target -> Job? in
            let id = ConversationTranslationRequestID(segmentID: segment.id, target: target)
            guard active[id] == nil, !waiting.contains(where: { $0.id == id }) else { return nil }
            var direction = configuration
            direction.sourceLanguage = source.title
            direction.targetLanguage = target.title
            return Job(id: id, text: segment.text, configuration: direction, apiKey: apiKey)
        }
        guard !jobs.isEmpty else { return false }
        let activeSegments = Set(active.keys.map(\.segmentID))
        let waitingSegments = Set(waiting.map { $0.id.segmentID }).subtracting(activeSegments)
        let alreadyTracked = activeSegments.contains(segment.id) || waitingSegments.contains(segment.id)
        let needsWaitingSlot = !alreadyTracked && active.count >= 2
        guard !needsWaitingSlot || waitingSegments.count < 30 else { return false }
        waiting.append(contentsOf: jobs)
        for job in jobs { publish(job.id, status: .pending) }
        pump()
        return true
    }

    @discardableResult
    func retry(segment: TranscriptSegment, target: ConversationLanguage, configuration: TranslationConfiguration, apiKey: String) -> Bool {
        enqueue(segment: segment, targets: [target], configuration: configuration, apiKey: apiKey)
    }

    func cancelAll() {
        let ids = Array(active.keys) + waiting.map(\.id)
        let tasks = active.values.map(\.task)
        active.removeAll()
        waiting.removeAll()
        tasks.forEach { $0.cancel() }
        ids.forEach { publish($0, status: .cancelled) }
    }

    private func pump() {
        while active.count < 2, !waiting.isEmpty {
            let job = waiting.removeFirst()
            let token = UUID()
            let task = Task { [weak self, api] in
                do {
                    try Task.checkCancellation()
                    let text = try await api.translate(text: job.text, configuration: job.configuration, apiKey: job.apiKey, onPartial: { [weak self] partial in
                        guard let self, self.active[job.id]?.token == token else { return }
                        self.onUpdate?(job.id.segmentID, ConversationTranslationUpdate(targetLanguage: job.id.target, status: .translating, partialText: String(partial.prefix(16_384))))
                    })
                    try Task.checkCancellation()
                    self?.finish(job.id, token: token, status: .completed, text: text)
                } catch is CancellationError {
                    self?.finish(job.id, token: token, status: .cancelled)
                } catch {
                    // Do not persist provider errors that may echo credentials or request text.
                    self?.finish(job.id, token: token, status: .failed, errorMessage: "翻译失败，请检查接口、模型、额度和网络后重试。")
                }
            }
            active[job.id] = Active(token: token, task: task)
            publish(job.id, status: .translating)
        }
    }

    private func finish(_ id: ConversationTranslationRequestID, token: UUID, status: ConversationTranslationStatus, text: String? = nil, errorMessage: String? = nil) {
        guard active[id]?.token == token else { return }
        active.removeValue(forKey: id)
        onUpdate?(id.segmentID, ConversationTranslationUpdate(targetLanguage: id.target, status: status, text: text, errorMessage: errorMessage))
        pump()
    }

    private func publish(_ id: ConversationTranslationRequestID, status: ConversationTranslationStatus) {
        onUpdate?(id.segmentID, ConversationTranslationUpdate(targetLanguage: id.target, status: status))
    }
}
