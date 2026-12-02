import AVFoundation
import MuralCore

struct SpeechVoiceOption: Identifiable {
    let id: String
    let name: String
    let language: String
    let quality: AVSpeechSynthesisVoiceQuality
    let gender: AVSpeechSynthesisVoiceGender
    let isPersonal: Bool

    var regionName: String {
        Locale(identifier: "zh-Hans").localizedString(forIdentifier: language) ?? language
    }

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
    static func options(for language: ConversationLanguage) -> [SpeechVoiceOption] {
        installedVoices(for: language.speechLocaleIdentifier)
            .map {
                SpeechVoiceOption(
                    id: $0.identifier,
                    name: $0.name,
                    language: $0.language,
                    quality: $0.quality,
                    gender: $0.gender,
                    isPersonal: $0.voiceTraits.contains(.isPersonalVoice)
                )
            }
    }

    private static func installedVoices(for locale: String) -> [AVSpeechSynthesisVoice] {
        let preferred = Locale.Language(identifier: locale).maximalIdentifier
        return AVSpeechSynthesisVoice.speechVoices()
            .filter { matchesLanguage($0.language, locale: locale) }
            .sorted { lhs, rhs in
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
