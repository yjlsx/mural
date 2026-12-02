import SwiftUI
import UIKit

struct SettingsStatusNotice: Equatable {
    enum Kind: Equatable { case success, failure, neutral }
    let text: String
    var kind = Kind.neutral

    static func success(_ text: String) -> SettingsStatusNotice { SettingsStatusNotice(text: text, kind: .success) }
    static func failure(_ text: String) -> SettingsStatusNotice { SettingsStatusNotice(text: text, kind: .failure) }

    var haptic: UINotificationFeedbackGenerator.FeedbackType? {
        switch kind {
        case .success: return .success
        case .failure: return .error
        case .neutral: return nil
        }
    }

    @MainActor
    func deliver() { StatusFeedback.deliver(announcement: text, haptic: haptic) }
}

enum AppVersionText {
    static func describe(version: String?, build: String?) -> String {
        let version = version?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let build = build?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if version.isEmpty { return build.isEmpty ? "—" : "构建 \(build)" }
        return build.isEmpty ? version : "\(version)（构建 \(build)）"
    }
}

extension ConnectionTestState {
    var notice: SettingsStatusNotice? {
        switch self {
        case .succeeded: return .success("测试成功，接口已返回测试译文。没有发送本段原文。")
        case .failed(let reason): return .failure("连接测试失败：\(reason)")
        case .cancelled: return SettingsStatusNotice(text: "已停止等待测试结果。服务商可能已收到测试短句；未发送会话原文。")
        case .testing, .idle: return nil
        }
    }
}

extension ModelCatalogState {
    func notice(keychainUnavailable: Bool) -> SettingsStatusNotice? {
        switch self {
        case .cancelled: return SettingsStatusNotice(text: "已停止等待模型列表。可以手动填写模型名称，或再次获取。")
        case .failed(let reason): return keychainUnavailable ? nil : .failure("\(reason) 也可以手动填写模型名称。")
        case .idle, .loading, .loaded: return nil
        }
    }

    func announcement(keychainUnavailable: Bool) -> SettingsStatusNotice? {
        switch self {
        case .loaded(let names): return .success("已获取 \(names.count) 个模型，可以在「选择模型」里挑选。")
        case .failed(let reason) where keychainUnavailable: return .failure(reason)
        case .idle, .loading, .cancelled, .failed: return notice(keychainUnavailable: keychainUnavailable)
        }
    }
}

struct SettingsStatus: View {
    let notice: SettingsStatusNotice

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            switch notice.kind {
            case .success: Image(systemName: "checkmark.circle.fill").foregroundStyle(MuralColor.orange).accessibilityHidden(true)
            case .failure: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(MuralColor.alert).accessibilityHidden(true)
            case .neutral: EmptyView()
            }
            Text(verbatim: notice.text)
        }
        .font(.footnote)
    }
}
