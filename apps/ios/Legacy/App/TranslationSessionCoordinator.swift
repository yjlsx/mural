import Foundation

enum TranslationAppTab: Int { case single, conversation, history, words }

@MainActor
struct TranslationSessionCoordinator {
    let single: TranslationViewModel
    let conversation: ConversationViewModel

    func select(_ tab: TranslationAppTab) {
        switch tab {
        case .single: conversation.interrupt(reason: "已切换到单人翻译。")
        case .conversation: single.suspend()
        case .history, .words:
            single.suspend()
            conversation.interrupt(reason: "已离开多人对话。")
        }
    }

    func suspend() {
        single.suspend()
        conversation.interrupt(reason: "应用离开前台，会话已停止。")
    }
}
