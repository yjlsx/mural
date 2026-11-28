import SwiftUI

@main
@MainActor
struct MuralApp: App {
    @StateObject private var model: TranslationViewModel
    private let appSwitcherPrivacy = AppSwitcherPrivacy()

    init() {
        #if DEBUG && targetEnvironment(simulator)
        if SimulatorConversation.enabled {
            _model = StateObject(wrappedValue: SimulatorConversation.makeModel())
            return
        }
        #endif
        let store = TranslationStore()
        _model = StateObject(wrappedValue: TranslationViewModel(store: store))
    }

    var body: some Scene {
        WindowGroup {
            RootView(model: model) { request in
                #if DEBUG && targetEnvironment(simulator)
                if SimulatorConversation.enabled {
                    Color.clear.task { model.finishDeviceRequest(request, result: SimulatorConversation.translation(for: request)) }
                } else { systemJob(request) }
                #else
                systemJob(request)
                #endif
            }
        }
    }

    @ViewBuilder private func systemJob(_ request: DeviceTranslationRequest) -> some View {
        if #available(iOS 18.0, *) { DeviceTranslationJob(request: request, finish: model.finishDeviceRequest) }
    }
}
