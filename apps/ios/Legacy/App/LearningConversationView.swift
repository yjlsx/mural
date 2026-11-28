import SwiftUI
import MuralCore

struct LearningConversationView: View {
    @Bindable var coordinator: ConversationCoordinator
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    PageHeading(eyebrow: coordinator.language.nativeName, title: "学习对话", subtitle: "通过真实对话积累词汇，不进行自评打分。")
                    MuralOrb(listening: coordinator.inputLevel > 0.02, active: coordinator.isRunning)
                        .frame(width: 180, height: 180)
                    Text(status).font(.headline)
                    Text(coordinator.caption).font(.title2).textSelection(.enabled)
                    if coordinator.language.id == "zh" { PinyinHelp(text: coordinator.caption) }
                    Picker("释义语言", selection: Binding(
                        get: { coordinator.store.preferences.meaningLanguage },
                        set: { coordinator.selectMeaningLanguage($0) }
                    )) {
                        ForEach(MeaningLanguages.all, id: \.self) { language in
                            Text(Self.meaningLanguageNames[language] ?? language).tag(language)
                        }
                    }
                    if !coordinator.meaning.isEmpty { Text(coordinator.meaning).textSelection(.enabled) }
                    if let text = coordinator.userPassage?.text { Text(text).foregroundStyle(MuralColor.secondary) }
                    if let error = coordinator.error { Text(error).foregroundStyle(.red) }
                    if let notice = coordinator.notice { Text(notice).foregroundStyle(MuralColor.secondary) }
                    if let seconds = coordinator.inactivitySeconds {
                        Text("持续无发言，预计 " + String(seconds) + " 秒后结束对话。")
                            .font(.footnote).foregroundStyle(MuralColor.secondary)
                    }
                    if let error = coordinator.meaningError {
                        Text(error).foregroundStyle(.red)
                        Button("重试释义") { coordinator.retryMeaning() }
                    }
                    if let error = coordinator.store.error { Text(error).foregroundStyle(.red) }
                    if coordinator.isRunning {
                        HStack {
                            Button(coordinator.isMuted ? "打开麦克风" : "静音") { coordinator.toggleMute() }
                            Button("简单一点") { coordinator.help() }
                            Button("结束", role: .destructive) { coordinator.end(reason: "用户结束学习对话") }
                        }
                    } else {
                        Button("开始对话", systemImage: "mic.fill") { coordinator.start() }
                            .buttonStyle(.borderedProminent)
                    }
                    Button(coordinator.store.preferences.meaningVisible ? "隐藏释义" : "显示释义") { coordinator.toggleMeaning() }
                    Text("显示释义时的使用计为辅助练习。结束后的词汇评估可能需要等待，接口失败时不会生成虚假学习证据。")
                        .font(.footnote).foregroundStyle(MuralColor.secondary)
                }.padding(24)
            }
            .background(MuralColor.cream)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { coordinator.stopImmediately(); dismiss() } } }
            .alert("学习服务数据处理", isPresented: $coordinator.showAIConsent) {
                Button("同意并继续") { coordinator.acceptAIConsent(); coordinator.resumeAfterAIConsent() }
                Button("暂不使用", role: .cancel) { coordinator.declineAIConsent() }
            } message: { Text(AIProcessingConsent.summary) }
            .alert("需要配置学习接口", isPresented: $coordinator.showSettings) {
                Button("返回单词页设置") { coordinator.stopImmediately(); dismiss() }
            } message: { Text("请在单词页菜单中设置学习 API 地址、模型和密钥。") }
        }
        .onDisappear { coordinator.stopImmediately() }
        .onChange(of: scenePhase) { _, phase in
            if Self.shouldStopLearning(for: phase) { coordinator.stopImmediately() }
        }
    }

    // System permission dialogs temporarily deactivate the scene without leaving it.
    static func shouldStopLearning(for phase: ScenePhase) -> Bool { phase == .background }

    private static let meaningLanguageNames = [
        "English": "英语", "French": "法语", "German": "德语",
        "Spanish": "西班牙语", "Norwegian": "挪威语", "Portuguese": "葡萄牙语",
        "Italian": "意大利语", "Chinese (Simplified)": "简体中文",
        "Polish": "波兰语", "Arabic": "阿拉伯语", "Ukrainian": "乌克兰语"
    ]

    private var status: String {
        switch coordinator.state {
        case .idle: "准备开始"
        case .connecting: "正在连接"
        case .active: coordinator.outputLevel > 0.02 ? "Mural 正在说话" : "正在聆听"
        case .closing: "正在保存对话"
        case .ended: "对话已结束"
        case .failed: "连接失败，请重试"
        }
    }
}
