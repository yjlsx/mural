import Foundation
import CoreFoundation

/// Decodes the data events emitted by an OpenAI-compatible Chat Completions stream.
public struct TranslationStreamDecoder: Sendable {
    public enum Failure: Error, Equatable, Sendable {
        case malformed
        case provider
        case tooLarge
        case empty
        case incomplete
        case outputLimit
        case notTranslation
        case mixedResponses
        case refused
        case reasoningOnly
    }

    private enum End: Equatable, Sendable { case stop, done, failed(Failure) }

    private var line = Data()
    private var dataLines: [String] = []
    private let stripsReasoningPreamble: Bool
    private var filter: ReasoningPreambleFilter
    private var sawReasoningField = false
    private var publishedLength = 0
    private var snapshot: String?
    private var hasVisibleResult = false
    private var completionID: String?
    private var end: End?
    private var eventIsError = false
    private var totalBytes = 0
    private var isFirstLine = true
    private var skipsLineFeed = false

    public init(stripsReasoningPreamble: Bool = true) {
        self.stripsReasoningPreamble = stripsReasoningPreamble
        filter = ReasoningPreambleFilter(isEnabled: stripsReasoningPreamble)
    }

    public var isComplete: Bool { end == .stop && hasVisibleResult }
    public var isTerminal: Bool { end != nil }

    public static func completedText(from data: Data, stripsReasoningPreamble: Bool = true) throws -> String {
        guard let choice = try primaryChoice(in: responseObject(from: data)) else { throw Failure.empty }
        guard try hasSuccessfulStop(in: choice) else { throw Failure.incomplete }
        return try finalMessageText(in: choice, stripsReasoningPreamble: stripsReasoningPreamble)
    }

    private static func hasSuccessfulStop(in choice: [String: Any]) throws -> Bool {
        guard let raw = choice["finish_reason"], !(raw is NSNull) else { return false }
        guard let reason = raw as? String else { throw Failure.malformed }
        if reason.isEmpty { return false }
        switch reason.lowercased() {
        case "stop", "end_turn", "stop_sequence": return true
        case "length", "max_tokens": throw Failure.outputLimit
        case "content_filter": throw Failure.refused
        case "tool_calls", "function_call": throw Failure.notTranslation
        default: throw Failure.incomplete
        }
    }

    private static func responseObject(from data: Data) throws -> [String: Any] {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw Failure.malformed }
        if let error = object["error"], !(error is NSNull) { throw Failure.provider }
        return object
    }

    private static func primaryChoice(in object: [String: Any]) throws -> [String: Any]? {
        guard let field = object["choices"] else { return nil }
        guard let choices = field as? [[String: Any]] else { throw Failure.malformed }
        var primary: [String: Any]?
        for choice in choices {
            if let raw = choice["index"] {
                guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      let index = raw as? Int, index >= 0 else { throw Failure.malformed }
                if index != 0 { continue }
            } else if choices.count != 1 { throw Failure.malformed }
            guard primary == nil else { throw Failure.malformed }
            primary = choice
        }
        return primary
    }

    private static func hasReasoningField(in message: [String: Any]) -> Bool {
        for key in ["reasoning_content", "reasoning"] {
            if let text = message[key] as? String, TranslationText.hasVisibleText(text) { return true }
        }
        if let parts = message["content"] as? [[String: Any]] {
            for part in parts {
                if let type = (part["type"] as? String)?.lowercased(), type == "thinking" || type == "reasoning" {
                    return true
                }
            }
        }
        return false
    }

    private static func finalMessageText(in choice: [String: Any], stripsReasoningPreamble: Bool) throws -> String {
        guard let message = choice["message"] as? [String: Any] else { throw Failure.malformed }
        let sawReasoning = hasReasoningField(in: message)
        guard let text = try visibleText(in: message) else {
            throw sawReasoning ? Failure.reasoningOnly : Failure.empty
        }
        var filter = ReasoningPreambleFilter(isEnabled: stripsReasoningPreamble)
        filter.append(text)
        filter.finish()
        guard TranslationText.hasVisibleText(filter.answer) else {
            throw (filter.hidReasoning || sawReasoning) ? Failure.reasoningOnly : Failure.empty
        }
        return filter.answer
    }

    private static func visibleText(in message: [String: Any]) throws -> String? {
        if let role = message["role"], !(role is NSNull) {
            guard let roleName = role as? String, roleName.isEmpty || roleName == "assistant" else {
                throw Failure.notTranslation
            }
        }
        if let call = message["function_call"], !(call is NSNull) { throw Failure.notTranslation }
        if let calls = message["tool_calls"], !(calls is NSNull) {
            guard let list = calls as? [Any], list.isEmpty else { throw Failure.notTranslation }
        }
        if let refusal = message["refusal"], !(refusal is NSNull) {
            guard let value = refusal as? String else { throw Failure.malformed }
            if !value.isEmpty { throw Failure.refused }
        }
        guard let content = message["content"], !(content is NSNull) else { return nil }
        if let text = content as? String { return text }
        guard let parts = content as? [[String: Any]] else { throw Failure.malformed }
        var text = ""
        for part in parts {
            if let type = part["type"] {
                let kind = (type as? String)?.lowercased()
                if kind == "refusal" { throw Failure.refused }
                if kind == "thinking" || kind == "reasoning" { continue }
                guard kind == "text" || kind == "output_text" else { throw Failure.malformed }
            }
            guard let value = part["text"] as? String else { throw Failure.malformed }
            text += value
        }
        return text
    }

    /// Returns the cumulative translation whenever a content delta arrives.
    public mutating func consume(byte: UInt8) throws -> String? {
        guard !isTerminal else { return nil }
        totalBytes += 1
        guard totalBytes <= 2_097_152 else { throw Failure.tooLarge }
        if skipsLineFeed {
            skipsLineFeed = false
            if byte == 10 { return nil }
        }
        if byte == 13 {
            skipsLineFeed = true
            return try consumeCurrentLine()
        }
        if byte == 10 {
            return try consumeCurrentLine()
        }
        line.append(byte)
        guard line.count <= 65_536 else { throw Failure.tooLarge }
        return nil
    }

    public mutating func finish() throws -> String {
        if !line.isEmpty {
            _ = try consumeCurrentLine()
        }
        if !dataLines.isEmpty || eventIsError { _ = try consume(line: "") }
        if case .failed(let failure) = end { throw failure }
        if snapshot == nil {
            filter.finish()
            hasVisibleResult = hasVisibleResult || TranslationText.hasVisibleText(filter.answer)
        }
        guard hasVisibleResult else {
            guard filter.hidReasoning || sawReasoningField else { throw Failure.empty }
            throw end == .stop ? Failure.reasoningOnly : Failure.incomplete
        }
        guard isComplete else { throw Failure.incomplete }
        return snapshot ?? filter.answer
    }

    private mutating func consumeCurrentLine() throws -> String? {
        if isFirstLine {
            isFirstLine = false
            if line.starts(with: [0xEF, 0xBB, 0xBF]) { line.removeFirst(3) }
        }
        let value = String(data: line, encoding: .utf8)
        line.removeAll(keepingCapacity: true)
        guard let value else { throw Failure.malformed }
        return try consume(line: value)
    }

    private mutating func consume(line: String) throws -> String? {
        guard !isTerminal else { return nil }
        if !line.isEmpty {
            if line.hasPrefix("data:") {
                dataLines.append(String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces))
                guard dataLines.count <= 64 else { throw Failure.tooLarge }
            } else if line.hasPrefix("event:") || line == "event" {
                eventIsError = String(line.dropFirst(6)).trimmingCharacters(in: .whitespaces) == "error"
            }
            return nil
        }

        if eventIsError {
            end = .failed(.provider)
            throw Failure.provider
        }
        let payload = dataLines.joined(separator: "\n")
        dataLines.removeAll(keepingCapacity: true)
        guard !payload.isEmpty else { return nil }
        if payload == "[DONE]" {
            end = .done
            return nil
        }
        do { return try apply(payload) }
        catch let failure as Failure {
            end = .failed(failure)
            throw failure
        }
    }

    private mutating func apply(_ payload: String) throws -> String? {
        let object = try Self.responseObject(from: Data(payload.utf8))
        guard let choice = try Self.primaryChoice(in: object) else { return nil }
        if let field = object["id"], !(field is NSNull) {
            guard let id = field as? String else { throw Failure.malformed }
            if !id.isEmpty {
                if let completionID, !completionID.utf8.elementsEqual(id.utf8) { throw Failure.mixedResponses }
                completionID = id
            }
        }
        let stopped = try Self.hasSuccessfulStop(in: choice)
        var text: String?
        if let delta = choice["delta"], !(delta is NSNull) {
            guard let message = delta as? [String: Any] else { throw Failure.malformed }
            if Self.hasReasoningField(in: message) { sawReasoningField = true }
            text = try Self.visibleText(in: message)
        }
        if let message = choice["message"] {
            if message is NSNull {
                guard choice["delta"] is [String: Any] else { throw Failure.malformed }
            } else {
                guard stopped else { throw Failure.incomplete }
                let final = try Self.finalMessageText(in: choice, stripsReasoningPreamble: stripsReasoningPreamble)
                snapshot = final
                hasVisibleResult = true
                end = .stop
                return final
            }
        }
        if let text, !text.isEmpty { filter.append(text) }
        if stopped {
            end = .stop
            filter.finish()
        }
        let length = filter.answer.utf8.count
        guard length != publishedLength else { return nil }
        publishedLength = length
        hasVisibleResult = hasVisibleResult || TranslationText.hasVisibleText(filter.answer)
        return hasVisibleResult ? filter.answer : nil
    }
}
