import SwiftUI
import UniformTypeIdentifiers
import MuralCore

struct PrivacyView: View {
    @ObservedObject var store: TranslationStore
    @State private var document: ExportDocument?
    @State private var exporting = false
    @State private var textPreview: HistoryTextCopy?
    @State private var confirmingLegacyDeletion = false
    @State private var confirmingCleanup = false
    @State private var cleanupIDs: Set<UUID> = []
    @State private var historyNotice: SettingsStatusNotice?
    @State private var legacyNotice: SettingsStatusNotice?

    var body: some View {
        Form {
            Group {
            Section {
                Toggle("保存翻译历史", isOn: $store.keepsHistory).tint(MuralColor.orange)
                if store.needsHistoryPreferenceReview {
                    Label(TranslationStore.historyPreferenceReviewMessage, systemImage: "exclamationmark.triangle")
                        .font(.footnote)
                    Button("保持关闭") { store.keepsHistory = false }
                }
                if let issue = store.historyIssue {
                    Text(issue.message).font(.footnote)
                    Button("重新读取历史", action: store.reloadHistory)
                    if issue.offersRecovery {
                        Button("预览可恢复的翻译历史") {
                            clearNotices()
                            do { textPreview = try store.recoveredHistoryCopy() }
                            catch { report(history: .failure("未能取出可读取的翻译记录，没有生成文件。原历史未被修改。")) }
                        }
                    }
                } else if !store.records.isEmpty {
                    LabeledContent("已保存记录", value: "\(store.records.count) 条，其中 \(store.records.filter(\.isFavorite).count) 条收藏")
                        .accessibilityIdentifier("history-record-count")
                    if !store.exportableFavorites.isEmpty {
                        Button("仅导出收藏短语（文本）") {
                            clearNotices()
                            do { textPreview = try store.favoritePhrasebookCopy() }
                            catch { report(history: .failure("没有可导出的收藏短语，未生成文件。")) }
                        }
                    }
                    if !store.failedHistoryEdits.isEmpty {
                        Text("部分记录有未完成的收藏或删除操作，不会导出到短语文件；请到历史页核对。").font(.footnote)
                    }
                    Button("导出全部翻译历史（文本）") {
                        clearNotices()
                        do { textPreview = try store.readableHistoryCopy() }
                        catch { report(history: .failure("历史暂时无法导出，请到历史页重新读取。")) }
                    }
                    if !store.removableUnstarredIDs.isEmpty {
                        Button("清理未收藏记录") {
                            cleanupIDs = store.removableUnstarredIDs
                            clearNotices()
                            confirmingCleanup = true
                        }
                        .muralDestructiveAction()
                        .alert("清理未收藏记录？", isPresented: $confirmingCleanup) {
                            Button("取消", role: .cancel) {}
                            Button("删除未收藏记录", role: .destructive) {
                                if let count = store.deleteUnstarred(confirmedIDs: cleanupIDs) {
                                    report(history: count == 0 ? SettingsStatusNotice(text: "没有符合条件的记录，历史未更改。") : .success("已删除 \(count) 条未收藏记录。"))
                                } else { report(history: .failure("清理未完成。请重新读取历史，再确认要清理的记录。")) }
                            }
                        } message: {
                            Text("将从本机历史删除最多 \(cleanupIDs.count) 条未收藏记录，无法撤销。收藏、当前会话和已导出的文件不会改变。")
                        }
                    }
                }
                if let historyNotice { SettingsStatus(notice: historyNotice) }
            } header: { Text("翻译历史") } footer: { Text("历史最多保存 \(TranslationHistoryFile.limit) 条。满额时替换最早的未收藏记录；全部收藏时不再自动保存新记录。关闭保存后停止新增。历史文件不随系统备份。收藏短语文件仅含已收藏的原文、译文和语言方向；清理历史不会删除已导出的副本。") }
            DisclosureGroup("旧版数据") {
                if let warning = store.legacyConversationWarning {
                    Label(warning, systemImage: "exclamationmark.triangle")
                    Button("重新读取旧版对话", action: store.reloadLegacyConversations)
                }
                if !store.conversationRecords.isEmpty || !store.twoPersonTurns.isEmpty {
                    let partial = !store.unreadableLegacyArchives.isEmpty
                    Button(partial ? "预览并导出可读取的旧版对话" : "预览并导出旧版对话") {
                        clearNotices()
                        do { textPreview = try store.readableLegacyConversationCopy() }
                        catch { report(legacy: .failure("未找到可导出的旧版对话，未生成文件。")) }
                    }
                }
                Button("导出旧版学习备份") {
                    clearNotices()
                    do {
                        guard let data = try LegacyLearningArchive.local.exportData() else {
                            report(legacy: SettingsStatusNotice(text: "没有找到可导出的旧版学习主档案。"))
                            return
                        }
                        document = ExportDocument(data: data)
                        exporting = true
                    } catch { report(legacy: .failure("未能读取旧版学习档案，未生成备份。原档案未被修改。")) }
                }
                Button("删除旧版对话、学习内容及其配置") { confirmingLegacyDeletion = true }.muralDestructiveAction()
                if let legacyNotice { SettingsStatus(notice: legacyNotice) }
                Text("更新不会主动删除旧档案。导出文件可能包含原文；删除旧版数据不会影响当前翻译设置、Key 和历史。")
                    .font(.footnote).foregroundStyle(MuralColor.secondary)
            }
            Section("数据如何使用") {
                privacyPoint(symbol: "keyboard", text: "文字输入不需要麦克风权限。本机模式使用 Apple 本机翻译和本机语音识别，不支持的语音语言请改用打字。下载语言包需要联网。")
                privacyPoint(symbol: "doc.on.doc", text: "「复制原文」和「复制本段译文」只写入本机剪贴板，10 分钟后过期。已粘贴到其他应用的文字不会被撤回；选中文字后使用的系统复制菜单和分享操作不受此限制。")
                privacyPoint(symbol: "network", text: "自选接口模式会将原文发送给你授权的地址。选择「边说边译」时，临时字幕也会分次发送，服务商可能逐次计费；选择「仅翻译定稿」则不发送临时字幕。系统语音识别可能将音频发送给 Apple。Mural 不保存录音，也不会将临时译文写入历史。")
                if let url = publishedURL("MuralPrivacyURL") { Link("完整隐私政策", destination: url) }
                if let url = publishedURL("MuralSupportURL") { Link("联系支持", destination: url) }
            }
            }
            .muralListRows()
        }
        .muralListSurface()
        .navigationTitle("隐私与数据")
        .sheet(item: $textPreview) { snapshot in
            HistoryTextPreview(snapshot: snapshot) {
                switch snapshot.kind {
                case .history: report(history: .success("已导出核对过的翻译历史，共 \(snapshot.entries.count) 条。"))
                case .favorites: report(history: .success("已导出 \(snapshot.entries.count) 条收藏短语，未包含其他历史。"))
                case .recoveredHistory: report(history: .success("已导出核对过的翻译记录；这不是完整备份，原历史未被修改。"))
                case .legacyConversations(let partial): report(legacy: .success(partial ? "已导出可读取的旧版对话；此文件不是完整备份。" : "已导出核对过的旧版对话文本。"))
                }
                textPreview = nil
            }
        }
        .fileExporter(isPresented: $exporting, document: document, contentTypes: [.json], defaultFilename: "Mural-learning-backup.json") { result in
            document = nil
            switch result {
            case .success: report(legacy: .success("旧版学习备份已导出。"))
            case .failure: report(legacy: .failure("未能保存旧版学习备份。请检查所选位置的可用空间或更换位置后重试。原档案未被修改。"))
            }
        } onCancellation: {
            document = nil
        }
        .alert("永久删除旧版数据？", isPresented: $confirmingLegacyDeletion) {
            Button("取消", role: .cancel) {}
            Button("删除", role: .destructive, action: deleteLegacyData)
        } message: {
            if store.unreadableLegacyArchives.isEmpty {
                Text("将删除旧版对话、学习内容、接口配置和独立密钥。当前翻译接口及其 Key、翻译历史不会删除。")
            } else {
                Text("无法读取的旧版对话也会永久删除，部分导出的文件不包含这些记录。旧学习内容、旧配置及独立密钥一并删除。当前翻译接口、Key 和历史保留。")
            }
        }
    }

    private func privacyPoint(symbol: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(MuralColor.orange)
                .frame(width: 24, height: 24)
                .background(MuralColor.butter, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                .accessibilityHidden(true)
            Text(text)
                .font(.subheadline)
                .foregroundStyle(MuralColor.ink)
        }
        .padding(.vertical, 2)
    }

    private func clearNotices() {
        historyNotice = nil
        legacyNotice = nil
    }

    private func report(history notice: SettingsStatusNotice) {
        historyNotice = notice
        notice.deliver()
    }

    private func report(legacy notice: SettingsStatusNotice) {
        legacyNotice = notice
        notice.deliver()
    }

    private func deleteLegacyData() {
        var failures: [String] = []
        do { try LegacyLearningArchive.local.erase() }
        catch { failures.append("学习档案或其本机旧备份（可解锁设备后重试）") }
        UserDefaults.standard.removeObject(forKey: LearningStore.legacySettingsKey)

        store.deleteLegacyData()

        for (credential, title) in [
            (TranslationKeychain.Credential.learning, "学习接口密钥"),
            (.realtimeSpeech, "实时语音密钥")
        ] {
            do { try TranslationKeychain.remove(credential: credential) }
            catch { failures.append("\(title)：\(error.localizedDescription)") }
        }

        if failures.isEmpty {
            report(legacy: .success("旧版对话、学习内容、接口配置及密钥已删除。当前翻译历史和接口 Key 保留。"))
        } else {
            report(legacy: .failure("其他旧版数据已尝试删除；以下项目未能确认删除，请重试：\n" + failures.joined(separator: "\n")))
        }
    }

    private func publishedURL(_ key: String) -> URL? {
        guard let value = Bundle.main.object(forInfoDictionaryKey: key) as? String, let url = URL(string: value),
              url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else { return nil }
        return url
    }
}

private struct HistoryTextPreview: View {
    let snapshot: HistoryTextCopy
    let didExport: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var exporting = false
    @State private var document: ExportDocument?
    @State private var exportError: String?

    private var title: String {
        switch snapshot.kind {
        case .history: "核对全部翻译历史"
        case .favorites: "核对收藏短语"
        case .recoveredHistory: "核对恢复副本"
        case .legacyConversations: "核对旧版对话"
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Group {
                    Text(snapshot.summary)
                    Text("还没有保存文件。请先核对下列内容；保存到云盘或共享文件夹后，其他人可能可以读取。关闭预览不会修改原历史。")
                        .foregroundStyle(MuralColor.secondary)
                    ForEach(snapshot.entries.indices, id: \.self) { index in
                        Text(verbatim: snapshot.entries[index]).textSelection(.enabled).privacySensitive()
                            .accessibilityIdentifier("recovery-entry-\(index)")
                    }
                }
                .muralListRows()
            }
            .muralListSurface()
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("另存文本") {
                        document = ExportDocument(data: snapshot.data)
                        exporting = true
                    }
                }
            }
            .fileExporter(isPresented: $exporting, document: document, contentTypes: [.plainText], defaultFilename: snapshot.filename) { result in
                document = nil
                switch result {
                case .success: didExport()
                case .failure: exportError = "请检查所选位置的可用空间或更换位置，再点「另存文本」。原历史未被修改。"
                }
            } onCancellation: {
                document = nil
            }
            .alert("未能保存文本副本", isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })) {
                Button("好") { exportError = nil }
            } message: { Text(exportError ?? "") }
        }
    }
}
