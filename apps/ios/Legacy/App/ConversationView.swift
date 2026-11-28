import SwiftUI
import UIKit
import MuralCore

struct ConversationView: View {
    @ObservedObject var model: ConversationViewModel
    @State private var showingSettings = false
    @State private var showingDisclosure = false
    @AppStorage("translation.conversation-disclosure.v1") private var acceptedDisclosure = false

    private var currentRecords: [ConversationRecord] {
        ConversationRecordSelection.currentSession(model.records, sessionID: model.displayedSessionID)
    }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Label(model.state.title, systemImage: model.state == .listening ? "mic.fill" : "waveform")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    if model.state == .connecting || model.state == .requestingPermission || model.state == .finishing {
                        ProgressView().controlSize(.small)
                    }
                }
                HStack(spacing: 8) {
                    Text(model.conversationPreferences.distinctReceiverLanguages.map(\.title).joined(separator: " / "))
                    Spacer()
                    Label(model.conversationPreferences.playbackLanguage?.title ?? "不自动朗读", systemImage: "speaker.wave.2")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                if model.pendingTranslationCount > 0 || model.isSpeakingOrQueued {
                    HStack(spacing: 12) {
                        if model.pendingTranslationCount > 0 {
                            Label("待翻译 \(model.pendingTranslationCount)", systemImage: "text.bubble")
                        }
                        if model.isSpeakingOrQueued {
                            Label("朗读中或排队中", systemImage: "speaker.wave.2")
                            Spacer(minLength: 0)
                            Button { model.stopSpeaking() } label: { Image(systemName: "speaker.slash") }
                                .accessibilityLabel("停止朗读")
                                .help("停止当前和排队的朗读")
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            .padding()
            Divider()

            ScrollViewReader { proxy in
                List {
                    ForEach(currentRecords) { record in
                        ConversationRecordRow(model: model, record: record)
                            .id(record.id)
                    }
                    if !model.currentSpans.isEmpty {
                        Section("识别中") {
                            ForEach(Array(model.currentSpans.enumerated()), id: \.offset) { _, span in
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(span.speakerID.map { "说话人 \($0)" } ?? "未知说话人")
                                        .font(.caption).foregroundStyle(.secondary)
                                    Text(span.text).font(.body).textSelection(.enabled)
                                }
                            }
                        }
                        .id("provisional")
                    }
                }
                .listStyle(.plain)
                .overlay {
                    if currentRecords.isEmpty && model.currentSpans.isEmpty {
                        ContentUnavailableView("暂无对话", systemImage: "person.3.sequence")
                    }
                }
                .onChange(of: model.records) { _, _ in
                    guard model.state.isActive, let id = currentRecords.last?.id else { return }
                    withAnimation { proxy.scrollTo(id, anchor: .bottom) }
                }
            }
            Divider()
            VStack(spacing: 10) {
                if let error = model.errorMessage {
                    Text(error).font(.footnote).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
                }
                if let notice = model.noticeMessage {
                    Text(notice).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                }
                Button {
                    if model.state.isActive { Task { await model.stop() } }
                    else if acceptedDisclosure { Task { await model.start() } }
                    else { showingDisclosure = true }
                } label: {
                    Label(actionTitle, systemImage: model.state.isActive ? "stop.fill" : "mic.fill")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.state == .finishing)
                .accessibilityIdentifier("conversation-start-stop")
            }
            .padding()
        }
        .background(Color(.systemBackground))
        .navigationTitle("多人对话")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showingSettings = true } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("对话设置")
            }
        }
        .sheet(isPresented: $showingSettings) { ConversationSettingsView(model: model) }
        .alert("开始多人对话", isPresented: $showingDisclosure) {
            Button("取消", role: .cancel) {}
            Button("同意并开始") {
                acceptedDisclosure = true
                Task { await model.start() }
            }
        } message: {
            Text("麦克风音频将发送到你配置的实时语音接口，确认的原文将发送到翻译接口，两者可能分别计费。请取得参与者同意。单麦克风不能保证分离同时重叠的发言，外放译文可能再次被识别；耳机通常更适合对话。")
        }
    }

    private var actionTitle: String {
        switch model.state {
        case .requestingPermission, .connecting: "取消启动"
        case .listening: "结束对话"
        case .finishing: "正在结束"
        default: "开始对话"
        }
    }
}

struct ConversationRecordRow: View {
    @ObservedObject var model: ConversationViewModel
    let record: ConversationRecord
    @State private var renaming = false
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Button {
                    name = record.speakerName ?? ""
                    renaming = true
                } label: {
                    Label(speakerTitle, systemImage: "person.crop.circle")
                        .font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.plain)
                .disabled(record.segment.speakerID == nil)
                Spacer(minLength: 8)
                Text(record.segment.languageCode.flatMap { ConversationLanguage(serviceCode: $0)?.title } ?? "未知语言")
                    .font(.caption).foregroundStyle(.secondary)
                Menu {
                    Button { UIPasteboard.general.string = record.segment.text } label: { Label("复制原文", systemImage: "doc.on.doc") }
                    Button(role: .destructive) { model.deleteRecord(id: record.id) } label: { Label("删除片段", systemImage: "trash") }
                } label: { Image(systemName: "ellipsis").frame(width: 32, height: 32) }
                .accessibilityLabel("片段操作")
            }
            Text(record.segment.text).font(.body).textSelection(.enabled)
            ForEach(record.translations, id: \.targetLanguage) { translation in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(translation.targetLanguage.title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        Spacer()
                        if translation.status == .pending || translation.status == .translating {
                            ProgressView().controlSize(.mini)
                        }
                        if translation.status == .completed, let text = translation.text {
                            Button { UIPasteboard.general.string = text } label: { Image(systemName: "doc.on.doc") }
                                .accessibilityLabel("复制\(translation.targetLanguage.title)译文")
                            Button { model.speak(id: record.id, target: translation.targetLanguage) } label: { Image(systemName: "speaker.wave.2") }
                                .disabled(!model.canPerformHistoryActions)
                                .accessibilityLabel("朗读\(translation.targetLanguage.title)译文")
                        } else if [.failed, .cancelled, .manualRequired].contains(translation.status) {
                            Button { model.retry(id: record.id, target: translation.targetLanguage) } label: { Image(systemName: "arrow.clockwise") }
                                .disabled(!model.canPerformHistoryActions)
                                .accessibilityLabel("重试\(translation.targetLanguage.title)翻译")
                        }
                    }
                    if let text = translation.text {
                        Text(text).textSelection(.enabled)
                    } else if let partial = model.partialTranslations[ConversationTranslationRequestID(segmentID: record.id, target: translation.targetLanguage)] {
                        Text(partial).foregroundStyle(.secondary).textSelection(.enabled)
                    } else {
                        Text(translation.errorMessage ?? statusTitle(translation.status)).font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            HStack {
                Text(record.createdAt.formatted(date: .omitted, time: .standard))
                Spacer()
                Text(playbackTitle)
            }
            .font(.caption2).foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
        .buttonStyle(.borderless)
        .alert("说话人名称", isPresented: $renaming) {
            TextField("名称", text: $name)
            Button("取消", role: .cancel) {}
            Button("保存") { model.renameSpeaker(id: record.id, name: name) }
        }
    }

    private var speakerTitle: String {
        record.speakerName ?? record.segment.speakerID.map { "说话人 \($0)" } ?? "未知说话人"
    }

    private func statusTitle(_ status: ConversationTranslationStatus) -> String {
        switch status {
        case .pending: "等待翻译"
        case .translating: "翻译中"
        case .completed: "已完成"
        case .failed: "翻译失败"
        case .cancelled: "翻译已取消"
        case .manualRequired: "待手动翻译"
        }
    }

    private var playbackTitle: String {
        switch record.playbackStatus {
        case .notSpoken: "未朗读"
        case .queued: "等待朗读"
        case .speaking: "朗读中"
        case .spoken: "已朗读"
        case .cancelled: "朗读已取消"
        }
    }
}
