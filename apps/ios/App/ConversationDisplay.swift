import SwiftUI
import UIKit

@MainActor
protocol ConversationIdleTimer: AnyObject {
    var isIdleTimerDisabled: Bool { get set }
}

extension UIApplication: ConversationIdleTimer {}

@MainActor
final class ConversationDisplay: ObservableObject {
    enum Surface: Hashable { case captions, presentedTurn }

    private let timer: any ConversationIdleTimer
    private var surfaces: Set<Surface> = []
    private var disabledByConversation = false

    convenience init() { self.init(timer: UIApplication.shared) }
    init(timer: any ConversationIdleTimer) { self.timer = timer }

    func set(_ surface: Surface, active: Bool) {
        if active {
            let wasEmpty = surfaces.isEmpty
            surfaces.insert(surface)
            if wasEmpty && !timer.isIdleTimerDisabled {
                timer.isIdleTimerDisabled = true
                disabledByConversation = true
            }
        } else {
            surfaces.remove(surface)
            if surfaces.isEmpty && disabledByConversation {
                timer.isIdleTimerDisabled = false
                disabledByConversation = false
            }
        }
    }
}

extension SpeechInputPhase {
    var keepsMicrophoneOpen: Bool {
        switch self {
        case .starting, .awaitingAudio, .listening: true
        case .idle, .requestingPermission, .finishing: false
        }
    }

    var needsCaptionDisplay: Bool {
        switch self {
        case .listening, .finishing: true
        case .idle, .requestingPermission, .starting, .awaitingAudio: false
        }
    }
}

struct ConversationDisplayScope: ViewModifier {
    let display: ConversationDisplay
    let surface: ConversationDisplay.Surface
    let enabled: Bool
    @Environment(\.scenePhase) private var scenePhase
    @State private var visible = false

    func body(content: Content) -> some View {
        let active = enabled && scenePhase == .active
        content
            .onAppear { visible = true; display.set(surface, active: active) }
            .onChange(of: active) { _, active in if visible { display.set(surface, active: active) } }
            .onDisappear { visible = false; display.set(surface, active: false) }
    }
}
