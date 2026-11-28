import UIKit

@MainActor
enum StatusFeedback {
    static func deliver(announcement: String?, haptic: UINotificationFeedbackGenerator.FeedbackType?) {
        if let haptic { UINotificationFeedbackGenerator().notificationOccurred(haptic) }
        guard let announcement else { return }
        let queued = NSAttributedString(string: announcement, attributes: [.accessibilitySpeechQueueAnnouncement: true])
        UIAccessibility.post(notification: .announcement, argument: queued)
    }
}

enum ConversationStatusEvent: Equatable {
    case failed(String)
    case notice(String)
    case completed(targetLanguage: String, readAloud: Bool)

    var announcement: String? {
        switch self {
        case .failed(let message), .notice(let message): return message
        case .completed(let targetLanguage, let readAloud): return readAloud ? nil : "已译成\(targetLanguage)。"
        }
    }

    var haptic: UINotificationFeedbackGenerator.FeedbackType? {
        switch self {
        case .failed: return .error
        case .notice: return nil
        case .completed: return .success
        }
    }

    @MainActor
    func deliver() { StatusFeedback.deliver(announcement: announcement, haptic: haptic) }
}
