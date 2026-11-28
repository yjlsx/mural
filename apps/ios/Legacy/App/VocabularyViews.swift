import SwiftUI
import UniformTypeIdentifiers
import MuralCore

// Adapts the original WordsView/WordDetailView without the old conversation service.
struct VocabularyLibraryView: View {
    @State private var store: LearningStore?
    @State private var loadError: String?

    var body: some View {
        Group {
            if let store { WordsView(store: store) }
            else if let loadError {
                ContentUnavailableView { Label("无法读取学习档案", systemImage: "exclamationmark.triangle") } description: {
                    Text(loadError)
                } actions: { Button("重试") { load() } }
            } else { ProgressView("正在读取单词…") }
        }
        .navigationTitle("单词")
        .background(MuralColor.cream)
        .task { if store == nil { load() } }
    }

    private func load() {
        do { store = try LearningStore(); loadError = nil }
        catch { loadError = "原档案未被清空。请保留数据后重试。\n" + error.localizedDescription }
    }
}

struct WordsView: View {
    let store: LearningStore
    @State private var settings = LearningSettingsStore()
    @State private var showingSettings = false
    @State private var showingLearning = false
    @State private var learning: ConversationCoordinator?
    @State private var search = ""
    @State private var selected: WordState?
    @State private var importing = false
    @State private var exporting = false
    @State private var exportDocument: LearningArchiveDocument?
    @State private var importMessage: String?
    private var words: [WordState] {
        store.learner.words.filter { search.isEmpty || $0.lemma.localizedCaseInsensitiveContains(search) || $0.meaning.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                PageHeading(eyebrow: "日积月累", title: "我的单词", subtitle: "熟悉的词，留给下一次对话。")
                Button("开始学习对话", systemImage: "waveform") {
                    learning = ConversationCoordinator(store: store, configuration: settings.configuration, credentialReader: { TranslationKeychain.read(credential: .learning) })
                    showingLearning = true
                }
                Picker("学习语言", selection: Binding(get: { store.language.id }, set: { store.selectLanguage($0) })) {
                    ForEach(LanguageRegistry.all) { language in
                        Text(language.nativeName).tag(language.id)
                    }
                }
                if let error = store.error { Text(error).foregroundStyle(.red) }
                if words.isEmpty {
                    ContentUnavailableView(search.isEmpty ? "还没有学习词汇" : "没有匹配的单词", systemImage: "leaf", description: Text(search.isEmpty ? "点击“开始学习对话”，在真实对话中积累词汇。掌握程度沿用原版评估规则；普通翻译不会记为已经掌握。" : "试试其他单词或释义。"))
                } else {
                    LazyVStack(spacing: 0) {
                        ForEach(words) { word in
                            Button { selected = word } label: {
                                HStack(spacing: 18) {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(word.lemma).font(.system(.title2, design: .rounded, weight: .medium))
                                        Text(word.meaning).font(.subheadline).foregroundStyle(MuralColor.secondary)
                                    }
                                    Spacer(minLength: 10)
                                    VStack(alignment: .trailing, spacing: 8) {
                                        RecallBars(count: word.bars)
                                        Text(word.chineseRecallLabel).font(.caption2)
                                    }
                                }.padding(.vertical, 20)
                            }.buttonStyle(.plain)
                            Divider().overlay(MuralColor.peach)
                        }
                    }
                }
                Text("1 · 初步记起　2 · 逐渐熟悉　3 · 较为稳定").font(.caption)
                Text("强度条估计口语回忆表现，不代表永久掌握。看着释义使用单词只算辅助练习。").font(.footnote).foregroundStyle(MuralColor.secondary)
            }.padding(26)
        }
        .foregroundStyle(MuralColor.ink)
        .searchable(text: $search, prompt: "搜索单词或释义")
        .sheet(item: $selected) { WordDetailView(word: $0, store: store) }
        .sheet(isPresented: $showingSettings) { LearningSettingsView(store: settings) }
        .fullScreenCover(isPresented: $showingLearning, onDismiss: { learning?.stopImmediately() }) {
            if let learning { LearningConversationView(coordinator: learning) }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("学习接口设置", systemImage: "slider.horizontal.3") { showingSettings = true }
                    Button("导入学习档案", systemImage: "square.and.arrow.down") { importing = true }
                    Button("导出学习备份", systemImage: "square.and.arrow.up") {
                        do {
                            exportDocument = LearningArchiveDocument(data: try store.exportData())
                            exporting = true
                        } catch { importMessage = "无法生成备份。" + error.localizedDescription }
                    }
                } label: { Label("学习档案", systemImage: "ellipsis.circle") }
            }
        }
        .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .json, defaultFilename: "Mural-learning-backup") { result in
            switch result {
            case .success: importMessage = "学习备份已导出。备份包含学习会话内容，请妥善保存。"
            case .failure(let error): importMessage = "导出失败。" + error.localizedDescription
            }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
            do {
                let url = try result.get()
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                try store.importData(Archive.readImportData(from: url))
                importMessage = "学习档案已合并，原有记录和语言设置已保留。请选择档案对应的学习语言查看词汇。"
            } catch {
                importMessage = "导入失败，原记录未被替换。" + error.localizedDescription
            }
        }
        .alert("学习档案", isPresented: Binding(get: { importMessage != nil }, set: { if !$0 { importMessage = nil } })) {
            Button("好", role: .cancel) { importMessage = nil }
        } message: { Text(importMessage ?? "") }
    }
}

struct WordDetailView: View {
    let word: WordState
    let store: LearningStore
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingRemoval = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    Text(word.lemma).font(.system(.largeTitle, design: .rounded, weight: .medium))
                    if store.language.id == "zh" { PinyinHelp(text: word.lemma) }
                    Text(word.meaning).font(.title3).foregroundStyle(MuralColor.secondary)
                    HStack { RecallBars(count: word.bars); Text(word.chineseRecallLabel) }
                    Text(word.chineseRecallExplanation)
                    Text(word.example).font(.title3).padding(20).frame(maxWidth: .infinity, alignment: .leading).background(MuralColor.peach, in: RoundedRectangle(cornerRadius: 22))
                    Text("独立使用 \(word.independentCount) 次").font(.footnote)
                    Text("最近出现：\(word.lastSeen.formatted(date: .abbreviated, time: .omitted))").font(.footnote)
                    if let error = store.error { Text(error).foregroundStyle(.red) }
                    Button("从单词列表移除", role: .destructive) { confirmingRemoval = true }
                }.padding(28).frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(MuralColor.cream)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("完成") { dismiss() } } }
            .confirmationDialog("移除这个单词？原始学习记录仍会保留。", isPresented: $confirmingRemoval, titleVisibility: .visible) {
                Button("移除", role: .destructive) { store.hideWord(word.id); if store.error == nil { dismiss() } }
                Button("取消", role: .cancel) {}
            }
        }
    }
}

private extension WordState {
    var chineseRecallLabel: String { ["新词", "初步记起", "逐渐熟悉", "较为稳定"][min(3, max(0, bars))] }
    var chineseRecallExplanation: String {
        if independentCount == 0 { return "听过或在帮助下使用过。试着用自己的话说出来。" }
        if bars == 1 { return "已经独立使用过，适合尽快再练一次。" }
        if bars == 2 { return "在不同日期回忆起过，仍值得复习。" }
        return "在不同日期和语境中回忆起过，熟悉程度仍可能随时间下降。"
    }
}
