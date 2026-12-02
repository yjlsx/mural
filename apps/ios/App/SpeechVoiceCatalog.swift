import AVFoundation
import MuralCore

struct SpeechVoiceOption: Identifiable {
    let id: String
    let name: String
    let language: String
    let quality: AVSpeechSynthesisVoiceQuality

    var regionName: String {
        Locale(identifier: "zh-Hans").localizedString(forIdentifier: language) ?? language
    }

    var qualityBadge: String? {
        switch quality {
        case .premium: "高品质"
        case .enhanced: "增强"
        default: nil
        }
    }

    var title: String {
        let tier = qualityBadge.map { " · \($0)" } ?? ""
        return "\(name) · \(regionName)\(tier)"
    }
}

enum SpeechVoiceCatalog {
    static func options(for language: ConversationLanguage) -> [SpeechVoiceOption] {
        installedVoices(for: language.speechLocaleIdentifier)
            .map { SpeechVoiceOption(id: $0.identifier, name: $0.name, language: $0.language, quality: $0.quality) }
    }

    private static func installedVoices(for locale: String) -> [AVSpeechSynthesisVoice] {
        AVSpeechSynthesisVoice.speechVoices()
            .filter { matchesLanguage($0.language, locale: locale) }
            .sorted { lhs, rhs in
                if lhs.quality != rhs.quality {
                    return lhs.quality.rawValue > rhs.quality.rawValue
                }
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
