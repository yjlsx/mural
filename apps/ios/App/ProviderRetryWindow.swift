import Foundation

struct ProviderRetryWindow {
    let deadline: ContinuousClock.Instant
    let retryDate: Date
    let status: Int

    init?(response: HTTPURLResponse, now: ContinuousClock.Instant, wallTime: Date = .now) {
        guard [429, 503].contains(response.statusCode),
              let header = response.value(forHTTPHeaderField: "Retry-After"),
              let seconds = Self.waitSeconds(header, serverDate: response.value(forHTTPHeaderField: "Date"), wallTime: wallTime) else { return nil }
        deadline = now.advanced(by: .seconds(seconds))
        retryDate = wallTime.addingTimeInterval(TimeInterval(seconds))
        status = response.statusCode
    }

    func failure(blockedLocally: Bool) -> TranslationAPIError {
        let reason = status == 429 ? "接口限制请求（HTTP 429）。" : "接口暂时不可用（HTTP 503）。"
        let attempt = blockedLocally ? "此次未再次发送请求。" : ""
        return TranslationAPIError(message: reason + attempt + "本机暂停向此地址发送请求，直到 \(retryDate.formatted(date: .abbreviated, time: .standard))。到时可手动重试，不会自动重发。")
    }

    static func waitSeconds(_ header: String, serverDate: String?, wallTime: Date) -> Int? {
        let maximum = 86_400
        let value = header.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        guard !value.isEmpty, value.utf8.count <= 128 else { return nil }
        if value.utf8.allSatisfy({ (48...57).contains($0) }) {
            let seconds = value.utf8.reduce(0) { min(maximum, $0 * 10 + Int($1 - 48)) }
            return seconds > 0 ? seconds : nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        func httpDate(_ field: String) -> Date? {
            guard field.utf8.count == 29, let date = formatter.date(from: field), formatter.string(from: date) == field else { return nil }
            return date
        }
        guard let target = httpDate(value) else { return nil }
        let delay = target.timeIntervalSince(serverDate.flatMap(httpDate) ?? wallTime)
        return delay > 0 ? Int(min(Double(maximum), ceil(delay))) : nil
    }
}
