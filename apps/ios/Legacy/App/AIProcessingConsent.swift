import Foundation

enum AIProcessingConsent {
    static let version = 2
    static let summary = "开始学习对话后，音频和相关文本将发送到你配置的学习 API 服务，用于对话、词义提示和词汇评估。学习记录保存在本机，服务端的数据保留规则由该服务提供方决定。"
    enum ConsentError: LocalizedError {
        case required
        var errorDescription: String? { "请先查看并确认学习服务的数据处理说明。" }
    }
}
