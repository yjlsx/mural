import Foundation

public enum TranslationPrompts {
    public static func system(source: String, target: String) -> String {
        let sourceRule = source == "自动识别" ? "自动识别输入语言" : "输入语言是\(source)"
        return "你是一个实时翻译助手。\(sourceRule)，目标语言是\(target)。只输出自然、准确的译文，不要解释、不要加引号、不要添加前缀。保留专有名词、数字和原文语气。"
    }

    public static func chatCompletionBody(text: String, configuration: TranslationConfiguration, stream: Bool) -> [String: Any] {
        var body: [String: Any] = [
            "model": configuration.model,
            "stream": stream,
            "messages": [
                ["role": "system", "content": system(source: configuration.sourceLanguage, target: configuration.targetLanguage)],
                ["role": "user", "content": text]
            ]
        ]
        if let temperature = configuration.requestTemperature { body["temperature"] = temperature }
        return body
    }
}
