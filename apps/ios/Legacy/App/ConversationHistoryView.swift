import SwiftUI
import MuralCore

struct ConversationHistoryView: View {
    @ObservedObject var model: ConversationViewModel
    @State private var confirmingDeletion = false

    var body: some View {
        List {
            ForEach(model.records) { record in
                ConversationRecordRow(model: model, record: record)
                    .swipeActions {
                        Button(role: .destructive) { model.deleteRecord(id: record.id) } label: { Label("删除", systemImage: "trash") }
                    }
            }
        }
        .listStyle(.plain)
        .overlay {
            if model.records.isEmpty { ContentUnavailableView("暂无对话历史", systemImage: "person.3.sequence") }
        }
        .navigationTitle("对话历史")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if !model.records.isEmpty {
                    Button { confirmingDeletion = true } label: { Image(systemName: "trash") }
                        .accessibilityLabel("清空对话历史")
                }
            }
        }
        .alert("清空对话历史？", isPresented: $confirmingDeletion) {
            Button("取消", role: .cancel) {}
            Button("清空", role: .destructive) { model.deleteAllRecords() }
        } message: { Text("本机保存的原文与译文将被删除。") }
    }
}
