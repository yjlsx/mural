@preconcurrency import AVFoundation
import Foundation
import os
import MuralCore

struct SpeechVoiceOption: Identifiable, Sendable {
    let id: String
    let name: String
    let language: String
    let regionName: String
    let quality: AVSpeechSynthesisVoiceQuality
    let gender: AVSpeechSynthesisVoiceGender
    let isPersonal: Bool

    var genderLabel: String? {
        switch gender {
        case .female: "女声"
        case .male: "男声"
        default: nil
        }
    }

    var accentSummary: String {
        genderLabel.map { "\(regionName) · \($0)" } ?? regionName
    }

    var qualityBadge: String? {
        if isPersonal { return "个人声音" }
        switch quality {
        case .premium: return "高品质"
        case .enhanced: return "增强"
        default: return nil
        }
    }

    var title: String {
        let tier = qualityBadge.map { " · \($0)" } ?? ""
        return "\(name) · \(accentSummary)\(tier)"
    }
}

enum SpeechVoiceCatalog {
    private static let displayLocale = Locale(identifier: "zh-Hans")
    private static let cache = OSAllocatedUnfairLock<[ConversationLanguage: [SpeechVoiceOption]]?>(initialState: nil)

    static func invalidateCache() {
        cache.withLock { $0 = nil }
    }

    static func cachedOptions(for language: ConversationLanguage) -> [SpeechVoiceOption]? {
        cache.withLock { $0?[language] }
    }

    static func options(for language: ConversationLanguage) -> [SpeechVoiceOption] {
        if let hit = cachedOptions(for: language) { return hit }
        let built = buildAllOptions()
        cache.withLock { $0 = built }
        return built[language] ?? []
    }

    private static func buildAllOptions() -> [ConversationLanguage: [SpeechVoiceOption]] {
        let allVoices = AVSpeechSynthesisVoice.speechVoices()
        var byCode: [Locale.LanguageCode: [AVSpeechSynthesisVoice]] = [:]
        for voice in allVoices {
            guard let code = Locale.Language(identifier: voice.language).languageCode else { continue }
            byCode[code, default: []].append(voice)
        }
        var regionNames: [String: String] = [:]
        var result: [ConversationLanguage: [SpeechVoiceOption]] = [:]
        for language in ConversationLanguage.allCases {
            let locale = language.speechLocaleIdentifier
            guard let code = Locale.Language(identifier: locale).languageCode else {
                result[language] = []
                continue
            }
            let sorted = sortVoices(byCode[code] ?? [], preferredLocale: locale)
            result[language] = sorted.map { voice in
                let region: String
                if let cachedRegion = regionNames[voice.language] {
                    region = cachedRegion
                } else {
                    let resolved = displayLocale.localizedString(forIdentifier: voice.language) ?? voice.language
                    regionNames[voice.language] = resolved
                    region = resolved
                }
                return SpeechVoiceOption(
                    id: voice.identifier,
                    name: voice.name,
                    language: voice.language,
                    regionName: region,
                    quality: voice.quality,
                    gender: voice.gender,
                    isPersonal: voice.voiceTraits.contains(.isPersonalVoice)
                )
            }
        }
        return result
    }

    private static func installedVoices(for locale: String) -> [AVSpeechSynthesisVoice] {
        let matching = AVSpeechSynthesisVoice.speechVoices().filter { matchesLanguage($0.language, locale: locale) }
        return sortVoices(matching, preferredLocale: locale)
    }

    private static func sortVoices(_ voices: [AVSpeechSynthesisVoice], preferredLocale: String) -> [AVSpeechSynthesisVoice] {
        let preferred = Locale.Language(identifier: preferredLocale).maximalIdentifier
        return voices.sorted { lhs, rhs in
            let lhsPersonal = lhs.voiceTraits.contains(.isPersonalVoice)
            let rhsPersonal = rhs.voiceTraits.contains(.isPersonalVoice)
            if lhsPersonal != rhsPersonal { return lhsPersonal }
            if lhs.quality != rhs.quality {
                return lhs.quality.rawValue > rhs.quality.rawValue
            }
            let lhsExact = Locale.Language(identifier: lhs.language).maximalIdentifier == preferred
            let rhsExact = Locale.Language(identifier: rhs.language).maximalIdentifier == preferred
            if lhsExact != rhsExact { return lhsExact }
            let order = lhs.name.localizedCaseInsensitiveCompare(rhs.name)
            return order == .orderedSame ? lhs.identifier < rhs.identifier : order == .orderedAscending
        }
    }

    static func voice(for language: String, preferences: SpeechPreferences) -> AVSpeechSynthesisVoice? {
        guard let target = ConversationLanguage.allCases.first(where: { $0.title == language }) else { return nil }
        let locale = target.speechLocaleIdentifier
        if let identifier = preferences.preferredVoice(for: target),
           let voice = AVSpeechSynthesisVoice(identifier: identifier),
           matchesLanguage(voice.language, locale: locale) {
            return voice
        }
        if let selected = preferences.preferredVoiceLocale(for: target), matchesLanguage(selected, locale: locale) {
            let wanted = Locale.Language(identifier: selected).maximalIdentifier
            if let replacement = installedVoices(for: locale).first(where: { Locale.Language(identifier: $0.language).maximalIdentifier == wanted }) {
                return replacement
            }
        }
        if let voice = AVSpeechSynthesisVoice(language: locale), matchesLanguage(voice.language, locale: locale) { return voice }
        return installedVoices(for: locale).first
    }

    static func matchesLanguage(_ identifier: String, locale: String) -> Bool {
        guard let candidate = Locale.Language(identifier: identifier).languageCode,
              let requested = Locale.Language(identifier: locale).languageCode else { return false }
        return candidate == requested
    }
}
