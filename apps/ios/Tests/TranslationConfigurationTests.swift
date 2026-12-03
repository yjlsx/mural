import XCTest
@testable import MuralCore

final class TranslationConfigurationTests: XCTestCase {
    func testProviderDraftIsCleanUntilAMeaningfulEditAndUnsavedModelUsesOnlyBoundKey() throws {
        var saved = TranslationConfiguration(baseURL: "https://provider.invalid/v1", model: "original", service: .custom)
        saved.approvedEndpoint = try XCTUnwrap(saved.endpointURL).absoluteString
        var draft = ProviderSettingsDraft(saved)
        draft.changeAddress(to: "  \(saved.baseURL)  ")
        draft.modelName = "\(saved.model)\n"
        draft.enteredKey = " \t "
        XCTAssertFalse(draft.hasChanges(from: saved))
        XCTAssertNil(draft.saveAction(from: saved, hasBoundKey: true))
        draft.modelName = "  replacement  "
        XCTAssertTrue(draft.hasChanges(from: saved))
        XCTAssertEqual(draft.saveAction(from: saved, hasBoundKey: true), .update)
        XCTAssertNil(draft.saveAction(from: saved, hasBoundKey: false))
        XCTAssertEqual(saved.model, "original")
        saved.approvedEndpoint = nil
        let endpoint = try XCTUnwrap(saved.endpointURL)
        XCTAssertEqual(draft.saveAction(from: saved, hasBoundKey: true), .reauthorize(endpoint))
        draft.modelName = saved.model
        XCTAssertFalse(draft.hasChanges(from: saved))
        XCTAssertEqual(draft.saveAction(from: saved, hasBoundKey: true), .reauthorize(endpoint))
        XCTAssertFalse(draft.canFetchModels(from: saved, hasBoundKey: true))
        XCTAssertNil(draft.saveAction(from: saved, hasBoundKey: false))
        draft.changeAddress(to: "https://provider.invalid/other")
        XCTAssertNil(draft.saveAction(from: saved, hasBoundKey: true))
    }

    func testProviderDraftDoesNotCarryTypedKeyAcrossDestinationsOrAuthorizeByEditing() throws {
        var saved = TranslationConfiguration(baseURL: "https://first.invalid/v1", service: .custom)
        let original = try XCTUnwrap(saved.endpointURL)
        saved.approvedEndpoint = original.absoluteString
        var draft = ProviderSettingsDraft(saved)
        let temporaryKey = UUID().uuidString
        draft.enteredKey = temporaryKey
        draft.changeAddress(to: original.absoluteString + "/")
        XCTAssertEqual(draft.enteredKey, temporaryKey)
        XCTAssertEqual(draft.saveAction(from: saved, hasBoundKey: true), .authorize(original))
        draft.changeAddress(to: "https://first.invalid/other")
        XCTAssertTrue(draft.enteredKey.isEmpty)
        XCTAssertNil(draft.saveAction(from: saved, hasBoundKey: true))
        XCTAssertFalse(draft.canFetchModels(from: saved, hasBoundKey: true))
        draft.enteredKey = temporaryKey
        draft.changeAddress(to: "https://second.invalid/v1")
        XCTAssertTrue(draft.enteredKey.isEmpty)
        draft.enteredKey = temporaryKey
        let second = try XCTUnwrap(URL(string: "https://second.invalid/v1/chat/completions"))
        XCTAssertEqual(draft.saveAction(from: saved, hasBoundKey: true), .authorize(second))
        XCTAssertTrue(draft.canFetchModels(from: saved, hasBoundKey: false))
        XCTAssertEqual(saved.approvedEndpoint, original.absoluteString)
    }

    func testIncompleteProviderDraftCanBeDiscardedButNotSavedOrSentWithInvalidKey() {
        let saved = TranslationConfiguration()
        var draft = ProviderSettingsDraft(saved)
        draft.enteredKey = "two\nwords"
        XCTAssertTrue(draft.hasChanges(from: saved))
        XCTAssertTrue(draft.hasInvalidKey)
        XCTAssertNil(draft.saveAction(from: saved, hasBoundKey: true))
        XCTAssertFalse(draft.canFetchModels(from: saved, hasBoundKey: true))
        draft.enteredKey = UUID().uuidString
        draft.modelName = " "
        XCTAssertNil(draft.saveAction(from: saved, hasBoundKey: false))
        XCTAssertTrue(draft.canFetchModels(from: saved, hasBoundKey: false))
        draft.changeAddress(to: "https://")
        XCTAssertFalse(draft.canFetchModels(from: saved, hasBoundKey: true))
        draft = ProviderSettingsDraft(saved)
        XCTAssertFalse(draft.hasChanges(from: saved))
        XCTAssertTrue(draft.enteredKey.isEmpty)
    }

    func testInputLimitIsFiveThousandCharacters() {
        XCTAssertEqual(TranslationConfiguration.maximumInputCharacters, 5_000)
    }

    func testModelDefaultTemperatureIsOptInSurvivesRestartAndNeedsNoReauthorization() throws {
        let legacy = Data(#"{"baseURL":"https://provider.invalid/v1","model":"fixture","sourceLanguage":"英语","targetLanguage":"中文","temperature":0.2,"service":"custom","approvedEndpoint":"https://provider.invalid/v1/chat/completions"}"#.utf8)
        var saved = try JSONDecoder().decode(TranslationConfiguration.self, from: legacy)
        XCTAssertNil(saved.usesModelDefaultTemperature)
        XCTAssertEqual(saved.requestTemperature, 0.2)
        var body = TranslationPrompts.chatCompletionBody(text: "Hello", configuration: saved, stream: true)
        XCTAssertEqual(body["temperature"] as? Double, 0.2)
        XCTAssertEqual(body["stream"] as? Bool, true)
        XCTAssertEqual(body["model"] as? String, "fixture")

        var draft = ProviderSettingsDraft(saved)
        XCTAssertFalse(draft.usesModelDefaultTemperature)
        XCTAssertFalse(draft.hasChanges(from: saved))
        draft.usesModelDefaultTemperature = true
        XCTAssertTrue(draft.hasChanges(from: saved))
        XCTAssertEqual(draft.saveAction(from: saved, hasBoundKey: true), .update)
        XCTAssertNil(draft.saveAction(from: saved, hasBoundKey: false))

        saved.usesModelDefaultTemperature = true
        XCTAssertFalse(draft.hasChanges(from: saved))
        let restored = try JSONDecoder().decode(TranslationConfiguration.self, from: JSONEncoder().encode(saved))
        XCTAssertEqual(restored, saved)
        XCTAssertTrue(restored.hasApprovedEndpoint)
        XCTAssertNil(restored.requestTemperature)
        XCTAssertTrue(ProviderSettingsDraft(restored).usesModelDefaultTemperature)
        body = TranslationPrompts.chatCompletionBody(text: "Hello", configuration: restored, stream: false)
        XCTAssertNil(body["temperature"])
        XCTAssertEqual(body["stream"] as? Bool, false)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(body))
        let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
        XCTAssertEqual(messages.map { $0["role"] }, ["system", "user"])
        XCTAssertEqual(messages.last?["content"], "Hello")

        saved.usesModelDefaultTemperature = nil
        saved.temperature = 9
        XCTAssertEqual(saved.requestTemperature, 2)
        saved.temperature = -1
        XCTAssertEqual(saved.requestTemperature, 0)
    }

    func testOldSettingsMigrateWithoutAuthorizingAnyProvider() throws {
        let common = #""model":"old-model","sourceLanguage":"英语","targetLanguage":"日语","temperature":0.2"#
        for quickFlag in ["", ",\"useQuickMode\":true", ",\"useQuickMode\":false"] {
            for host in ["mural-translation-proxy.workers.dev", "owner.example"] {
                let data = Data("{\"baseURL\":\"https://\(host)/v1\",\(common)\(quickFlag)}".utf8)
                let value = try JSONDecoder().decode(TranslationConfiguration.self, from: data).migratingLegacyProxy
                XCTAssertEqual(value.sourceLanguage, "英语")
                XCTAssertEqual(value.targetLanguage, "日语")
                XCTAssertEqual(value.model, "old-model")
                XCTAssertEqual(value.normalizedBaseURL?.host, host == "owner.example" ? host : "api.openai.com")
                XCTAssertNil(value.service)
                XCTAssertFalse(value.hasApprovedEndpoint)
            }
        }
    }

    func testHTTPHostCannotContainExtraNonNumericLabels() {
        XCTAssertFalse(TranslationConfiguration(baseURL: "http://192.168.1.1.example/v1").isValid)
        XCTAssertFalse(TranslationConfiguration(baseURL: "http://192.168..1.1/v1").isValid)
    }
    func testProviderURLBecomesTheChatCompletionsEndpoint() throws {
        let configuration = TranslationConfiguration(
            baseURL: "https://api.example.com/v1/",
            model: "translator-1",
            sourceLanguage: "英语",
            targetLanguage: "中文"
        )

        XCTAssertEqual(configuration.normalizedBaseURL?.absoluteString, "https://api.example.com/v1")
        XCTAssertEqual(configuration.endpointURL?.absoluteString, "https://api.example.com/v1/chat/completions")
        XCTAssertTrue(configuration.isValid)
    }

    func testPastedEndpointDoesNotDuplicateChatCompletions() {
        let configuration = TranslationConfiguration(
            baseURL: "https://api.example.com/v1/chat/completions/",
            model: "translator-1",
            sourceLanguage: "自动识别",
            targetLanguage: "中文"
        )

        XCTAssertEqual(configuration.endpointURL?.absoluteString, "https://api.example.com/v1/chat/completions")
        XCTAssertEqual(configuration.modelsURL?.absoluteString, "https://api.example.com/v1/models")
    }

    func testSelectingEitherSideOfAutoToChineseKeepsAValidPair() {
        var pair = TranslationConfiguration(sourceLanguage: "自动识别", targetLanguage: "中文")
        pair.selectTargetLanguage("日语")
        XCTAssertEqual(pair.sourceLanguage, "自动识别")
        pair.selectSourceLanguage("日语")
        XCTAssertEqual(pair.targetLanguage, "中文")
        pair.selectTargetLanguage("日语")
        XCTAssertEqual(pair.sourceLanguage, "中文")
        pair.selectTargetLanguage("自动识别")
        XCTAssertEqual(pair.targetLanguage, "日语")
    }

    func testProviderURLRejectsEmbeddedCredentialsAndQueryParameters() {
        XCTAssertFalse(TranslationConfiguration(baseURL: "https://user:secret@example.com/v1").isValid)
        XCTAssertFalse(TranslationConfiguration(baseURL: "https://api.example.com/v1?token=secret").isValid)
    }

    func testAddressGuidanceBlocksBothRequestsUntilTheUserFixesTheDraft() throws {
        var saved = TranslationConfiguration(baseURL: "https://provider.invalid/v1", service: .custom)
        let originalEndpoint = try XCTUnwrap(saved.endpointURL)
        saved.approvedEndpoint = originalEndpoint.absoluteString
        var draft = ProviderSettingsDraft(saved)
        let invalid: [(String, TranslationConfiguration.AddressIssue)] = [
            (" \n ", .missing), ("provider.invalid/v1", .invalidURL),
            ("https://provider.invalid/v 1", .invalidURL), ("https://provider.invalid/v\n1", .invalidURL),
            ("https://provider.invalid\\v1", .invalidURL), ("http://provider.invalid/v1", .insecureHTTP),
            ("https://private-marker@provider.invalid/v1", .credentialsOrParameters),
            ("https://provider.invalid/v1/chat/completions?token=private-marker", .credentialsOrParameters),
            ("https://provider.invalid/v1#private-marker", .credentialsOrParameters),
        ]
        for (address, issue) in invalid {
            draft.changeAddress(to: address)
            draft.enteredKey = "temporary-fixture"
            XCTAssertEqual(draft.addressIssue, issue)
            XCTAssertFalse(issue.guidance.contains("private-marker"))
            XCTAssertNil(draft.modelsURL)
            XCTAssertNil(TranslationConfiguration(baseURL: address).endpointURL)
            XCTAssertFalse(draft.canFetchModels(from: saved, hasBoundKey: true))
            XCTAssertNil(draft.saveAction(from: saved, hasBoundKey: true))
        }
        draft.changeAddress(to: "  http://192.168.1.8:8000/v1/chat/completions/  ")
        XCTAssertNil(draft.addressIssue)
        XCTAssertTrue(draft.enteredKey.isEmpty)
        XCTAssertFalse(draft.canFetchModels(from: saved, hasBoundKey: true))
        draft.enteredKey = "replacement-fixture"
        XCTAssertEqual(draft.modelsURL?.absoluteString, "http://192.168.1.8:8000/v1/models")
        let destination = try XCTUnwrap(URL(string: "http://192.168.1.8:8000/v1/chat/completions"))
        XCTAssertEqual(draft.saveAction(from: saved, hasBoundKey: true), .authorize(destination))
        XCTAssertEqual(saved.approvedEndpoint, originalEndpoint.absoluteString)
    }

    func testCompletionsSuffixCannotConsumeTheHostname() {
        let config = TranslationConfiguration(baseURL: "https://chat/completions/")
        XCTAssertEqual(config.modelsURL?.absoluteString, "https://chat/completions/models")
        XCTAssertEqual(config.endpointURL?.absoluteString, "https://chat/completions/chat/completions")
    }

    func testBareRelayURLsAppendV1AndStripPastedEndpointSuffixes() {
        let bare = TranslationConfiguration(baseURL: "https://relay.example.com")
        XCTAssertEqual(bare.normalizedBaseURL?.absoluteString, "https://relay.example.com/v1")
        XCTAssertEqual(bare.modelsURL?.absoluteString, "https://relay.example.com/v1/models")
        XCTAssertEqual(bare.endpointURL?.absoluteString, "https://relay.example.com/v1/chat/completions")

        let trailingSlash = TranslationConfiguration(baseURL: "https://relay.example.com/")
        XCTAssertEqual(trailingSlash.modelsURL?.absoluteString, "https://relay.example.com/v1/models")

        let localBare = TranslationConfiguration(baseURL: "http://192.168.1.100:3000")
        XCTAssertEqual(localBare.modelsURL?.absoluteString, "http://192.168.1.100:3000/v1/models")

        let pastedModels = TranslationConfiguration(baseURL: "https://relay.example.com/v1/models/")
        XCTAssertEqual(pastedModels.modelsURL?.absoluteString, "https://relay.example.com/v1/models")
        XCTAssertEqual(pastedModels.endpointURL?.absoluteString, "https://relay.example.com/v1/chat/completions")

        let pastedResponses = TranslationConfiguration(baseURL: "https://relay.example.com/v1/responses")
        XCTAssertEqual(pastedResponses.modelsURL?.absoluteString, "https://relay.example.com/v1/models")

        let explicitRootEndpoint = TranslationConfiguration(baseURL: "https://proxy.example.com/chat/completions")
        XCTAssertEqual(explicitRootEndpoint.endpointURL?.absoluteString, "https://proxy.example.com/chat/completions")
        XCTAssertEqual(explicitRootEndpoint.modelsURL?.absoluteString, "https://proxy.example.com/models")

        let modelsHost = TranslationConfiguration(baseURL: "https://models/")
        XCTAssertEqual(modelsHost.modelsURL?.absoluteString, "https://models/v1/models")
    }

    func testSwappingExplicitLanguagesPreservesProviderConfiguration() {
        let configuration = TranslationConfiguration(
            baseURL: "https://api.example.com/v1",
            model: "translator-1",
            sourceLanguage: "英语",
            targetLanguage: "中文"
        )

        let swapped = configuration.swappedLanguages

        XCTAssertEqual(swapped.sourceLanguage, "中文")
        XCTAssertEqual(swapped.targetLanguage, "英语")
        XCTAssertEqual(swapped.endpointURL, configuration.endpointURL)
        XCTAssertEqual(swapped.model, configuration.model)
    }

    func testAutoDetectDirectionDoesNotCreateAnInvalidTargetLanguage() {
        let configuration = TranslationConfiguration(sourceLanguage: "自动识别", targetLanguage: "中文")

        XCTAssertEqual(configuration.swappedLanguages, configuration)
    }

    func testOnlyLocalHTTPIsAllowed() {
        let local = TranslationConfiguration(baseURL: "http://127.0.0.1:8000/v1")
        let privateNetwork = TranslationConfiguration(baseURL: "http://192.168.1.50:8000/v1")
        let remote = TranslationConfiguration(baseURL: "http://example.com/v1")

        XCTAssertTrue(local.isValid)
        XCTAssertTrue(privateNetwork.isValid)
        XCTAssertFalse(remote.isValid)
        XCTAssertNil(remote.endpointURL)
    }

    func testMissingModelAndURLAreInvalid() {
        let configuration = TranslationConfiguration(baseURL: " ", model: " ")

        XCTAssertFalse(configuration.isValid)
        XCTAssertNil(configuration.endpointURL)
    }

    func testStreamingDecoderAccumulatesChatCompletionDeltas() throws {
        var decoder = TranslationStreamDecoder()
        let payload = "data: {\"choices\":[{\"delta\":{\"content\":\"你\"}}]}\n\n" +
            "data: {\"choices\":[{\"delta\":{\"content\":\"好\"},\"finish_reason\":\"stop\"}]}\n\n" +
            "data: [DONE]\n\n"

        var updates: [String] = []
        for byte in payload.utf8 {
            if let update = try decoder.consume(byte: byte) { updates.append(update) }
        }

        XCTAssertEqual(updates, ["你", "你好"])
        XCTAssertEqual(try decoder.finish(), "你好")
    }

    func testStreamingDecoderReportsProviderError() {
        var decoder = TranslationStreamDecoder()
        let payload = "data: {\"error\":{\"message\":\"拒绝请求\"}}\n\n"

        var thrown: Error?
        do {
            for byte in payload.utf8 { _ = try decoder.consume(byte: byte) }
        } catch {
            thrown = error
        }
        XCTAssertEqual(thrown as? TranslationStreamDecoder.Failure, .provider)
    }

    func testStreamingDecoderFlushesAFrameWithoutTrailingBlankLine() throws {
        var decoder = TranslationStreamDecoder()
        let payload = "data: {\"choices\":[{\"delta\":{\"content\":\"完成\"},\"finish_reason\":\"stop\"}]}"

        for byte in payload.utf8 { _ = try decoder.consume(byte: byte) }

        XCTAssertEqual(try decoder.finish(), "完成")
    }

    func testSpeechPreferencesDefaultToManualNormalReading() {
        let preferences = SpeechPreferences()

        XCTAssertFalse(preferences.autoSpeak)
        XCTAssertNil(preferences.voiceIdentifier)
        XCTAssertEqual(preferences.rate, .normal)
        XCTAssertNil(preferences.automaticMicrophoneLanguage)
    }

    func testSpeechPreferencesRoundTripKeepsVoiceAndRate() throws {
        let original = SpeechPreferences(autoSpeak: false, voiceIdentifier: "com.apple.voice.enhanced.zh-CN.Ting-Ting", rate: .slow, automaticMicrophoneLanguage: .ja)

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(SpeechPreferences.self, from: data)

        XCTAssertEqual(decoded, original)
    }

    func testLegacySpeechPreferencesFollowDeviceWithoutResettingPlayback() throws {
        let data = Data(#"{"autoSpeak":true,"voiceIdentifier":"saved-voice","rate":"fast"}"#.utf8)
        let preferences = try JSONDecoder().decode(SpeechPreferences.self, from: data)
        XCTAssertEqual(preferences, SpeechPreferences(autoSpeak: true, voiceIdentifier: "saved-voice", rate: .fast))
        let device = Locale(identifier: "en-GB")
        XCTAssertEqual(preferences.recognitionLocale(for: "自动识别", deviceLocale: device), device)
    }

    func testLanguageVoiceChoicesSurviveRestartAndResetOnlyTheSelectedLanguage() throws {
        let legacy = Data(#"{"autoSpeak":true,"voiceIdentifier":"legacy-en","rate":"slow","automaticMicrophoneLanguage":"ja"}"#.utf8)
        var preferences = try JSONDecoder().decode(SpeechPreferences.self, from: legacy)
        preferences.selectVoice("voice-ja", for: .ja)
        XCTAssertEqual(preferences.preferredVoice(for: .en), "legacy-en")
        XCTAssertFalse(preferences.hasChosenVoice(for: .en))
        preferences.selectVoice("voice-en", for: .en, locale: "en-GB")
        var restored = try JSONDecoder().decode(SpeechPreferences.self, from: JSONEncoder().encode(preferences))
        XCTAssertEqual(restored.preferredVoice(for: .en), "voice-en")
        XCTAssertEqual(restored.preferredVoiceLocale(for: .en), "en-GB")
        XCTAssertEqual(restored.preferredVoice(for: .ja), "voice-ja")
        restored.selectVoice(nil, for: .en)
        let reset = try JSONDecoder().decode(SpeechPreferences.self, from: JSONEncoder().encode(restored))
        XCTAssertNil(reset.preferredVoice(for: .en))
        XCTAssertNil(reset.preferredVoiceLocale(for: .en))
        XCTAssertFalse(reset.hasChosenVoice(for: .en))
        XCTAssertTrue(reset.hasChosenVoice(for: .ja))
        XCTAssertEqual(reset.preferredVoice(for: .ja), "voice-ja")
        XCTAssertEqual(reset.rate, .slow)
        XCTAssertEqual(reset.automaticMicrophoneLanguage, .ja)
        XCTAssertTrue(reset.autoSpeak)
    }

    func testVoiceChoicesWrittenBeforeRegionalFallbackKeepTheirIdentifiers() throws {
        let stored = Data(#"{"autoSpeak":true,"rate":"fast","languageVoices":{"en":{"installed":{"_0":"legacy-choice"}},"ja":{"system":{}}}}"#.utf8)
        let preferences = try JSONDecoder().decode(SpeechPreferences.self, from: stored)
        XCTAssertEqual(preferences.preferredVoice(for: .en), "legacy-choice")
        XCTAssertNil(preferences.preferredVoiceLocale(for: .en))
        XCTAssertFalse(preferences.hasChosenVoice(for: .ja))
        XCTAssertEqual(preferences.rate, .fast)
        XCTAssertTrue(preferences.autoSpeak)
    }

    func testMicrophoneOverrideAffectsOnlyAutomaticSource() {
        let preferences = SpeechPreferences(automaticMicrophoneLanguage: .ja)
        XCTAssertEqual(preferences.recognitionLocale(for: "自动识别", deviceLocale: Locale(identifier: "en-GB")), Locale(identifier: "ja-JP"))
        for language in ConversationLanguage.allCases {
            XCTAssertEqual(preferences.recognitionLocale(for: language.title), Locale(identifier: language.speechLocaleIdentifier))
        }
        XCTAssertNil(preferences.recognitionLocale(for: "未列出的语言"))
    }

    func testSpeechDirectionMatchesLanguageAndScriptNotRegionOrDisplayName() {
        for language in ConversationLanguage.allCases {
            XCTAssertTrue(ConversationLanguage.microphoneMatchesTarget(Locale(identifier: language.speechLocaleIdentifier), target: language.title))
        }
        for (identifier, target, matches) in [("en-GB", "英语", true), ("pt-PT", "葡萄牙语", true), ("zh-SG", "中文", true),
                                              ("zh-TW", "中文", false), ("zh-Hant-HK", "中文", false), ("ja-JP", "中文", false),
                                              ("nl-NL", "英语", false), ("en-US", "旧语言", false)] {
            XCTAssertEqual(ConversationLanguage.microphoneMatchesTarget(Locale(identifier: identifier), target: target), matches, identifier)
        }
    }

    func testTwoPersonPreferencesExposeTheSelectedSpeakerDirection() {
        let preferences = TwoPersonPreferences(speakerALanguage: "英语", speakerBLanguage: "中文")

        XCTAssertEqual(preferences.language(for: .a), "英语")
        XCTAssertEqual(preferences.language(for: .b), "中文")
        XCTAssertTrue(preferences.autoAdvance)
    }

    func testOnlyConnectedModesAreShownInTheCurrentApp() {
        XCTAssertEqual(TranslationMode.userSelectable, [.live, .text])
    }

    func testTranslationTurnRoundTripsBothSidesOfTheConversation() throws {
        let original = TranslationTurn(
            speaker: .a,
            sourceLanguage: "英语",
            targetLanguage: "中文",
            sourceText: "Hello",
            translatedText: "你好"
        )

        let decoded = try JSONDecoder().decode(TranslationTurn.self, from: JSONEncoder().encode(original))

        XCTAssertEqual(decoded, original)
    }

    func testAutoFinishOnPauseDefaultsOffAndRoundTripsWithoutBreakingLegacyDefaults() throws {
        var preferences = SpeechPreferences()
        XCTAssertFalse(preferences.autoFinishOnPause)
        preferences.autoFinishOnPause = true
        let encoded = try JSONEncoder().encode(preferences)
        var decoded = try JSONDecoder().decode(SpeechPreferences.self, from: encoded)
        XCTAssertTrue(decoded.autoFinishOnPause)
        decoded.autoFinishOnPause = false
        XCTAssertEqual(decoded, SpeechPreferences())
    }

    func testConversationContextIncludesOnlyLatestThreeNonEmptyTurnsAndDraftTracksToggle() throws {
        let turns = [
            TranslationContextTurn(sourceText: "First question", translatedText: "第一个问题"),
            TranslationContextTurn(sourceText: "Second question", translatedText: "第二个问题"),
            TranslationContextTurn(sourceText: "Third question", translatedText: "第三个问题"),
            TranslationContextTurn(sourceText: "Fourth question", translatedText: "第四个问题")
        ]
        var config = TranslationConfiguration(sourceLanguage: "英语", targetLanguage: "中文", service: .custom)
        config.approvedEndpoint = config.endpointURL?.absoluteString
        let body = TranslationPrompts.chatCompletionBody(text: "Two of them", configuration: config, stream: false, context: turns)
        let messages = try XCTUnwrap(body["messages"] as? [[String: String]])
        let systemPrompt = try XCTUnwrap(messages.first?["content"])
        XCTAssertFalse(systemPrompt.contains("First question"))
        XCTAssertTrue(systemPrompt.contains("Second question"))
        XCTAssertTrue(systemPrompt.contains("第四个问题"))

        var draft = ProviderSettingsDraft(config)
        XCTAssertFalse(draft.usesConversationContext)
        XCTAssertFalse(draft.hasChanges(from: config))
        draft.usesConversationContext = true
        XCTAssertTrue(draft.hasChanges(from: config))
        XCTAssertEqual(draft.saveAction(from: config, hasBoundKey: true), .update)
    }

    func testProviderSpeechModeRoundTripsAndClearsOnLegacyProxyMigration() throws {
        var config = TranslationConfiguration(baseURL: "https://api.example.com/v1", model: "fixture", service: .custom)
        config.approvedEndpoint = config.endpointURL?.absoluteString
        config.providerSpeechMode = .live
        let decoded = try JSONDecoder().decode(TranslationConfiguration.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(decoded.providerSpeechMode, .live)

        var legacy = TranslationConfiguration(baseURL: "https://mural-translation-proxy.workers.dev/v1", service: .custom)
        legacy.providerSpeechMode = .finalOnly
        let migrated = legacy.migratingLegacyProxy
        XCTAssertNil(migrated.providerSpeechMode)
        XCTAssertNil(migrated.approvedEndpoint)
    }

    func testSpeechURLFollowsNormalizedBaseURL() {
        XCTAssertEqual(
            TranslationConfiguration(baseURL: "https://api.example.com/v1/").speechURL?.absoluteString,
            "https://api.example.com/v1/audio/speech"
        )
        XCTAssertEqual(
            TranslationConfiguration(baseURL: "https://relay.example.com").speechURL?.absoluteString,
            "https://relay.example.com/v1/audio/speech"
        )
        XCTAssertEqual(
            TranslationConfiguration(baseURL: "https://relay.example.com/v1/chat/completions/").speechURL?.absoluteString,
            "https://relay.example.com/v1/audio/speech"
        )
        XCTAssertNil(TranslationConfiguration(baseURL: "http://example.com/v1").speechURL)
    }

    func testSpeechEnginePitchAndProviderVoiceRoundTripWithoutBreakingLegacyDefaults() throws {
        var preferences = SpeechPreferences()
        XCTAssertEqual(preferences.engine, .system)
        XCTAssertEqual(preferences.pitch, .natural)
        XCTAssertEqual(preferences.providerVoice, ProviderSpeechVoice.defaultID)
        XCTAssertEqual(preferences.providerSpeechModel, ProviderSpeechVoice.defaultModel)
        XCTAssertEqual(ProviderSpeechVoice.presets.count, 11)
        XCTAssertEqual(ProviderSpeechVoice.displayName(for: "NOVA"), "Nova")
        XCTAssertEqual(ProviderSpeechVoice.displayName(for: "zh-CN-XiaoxiaoNeural"), "zh-CN-XiaoxiaoNeural")
        XCTAssertLessThan(SpeechRate.slow.providerSpeed, SpeechRate.normal.providerSpeed)
        XCTAssertLessThan(SpeechRate.normal.providerSpeed, SpeechRate.fast.providerSpeed)

        preferences.engine = .provider
        preferences.pitch = .bright
        preferences.providerVoice = "  zh-CN-XiaoxiaoNeural  "
        preferences.providerSpeechModel = "  gpt-4o-mini-tts  "
        var restored = try JSONDecoder().decode(SpeechPreferences.self, from: JSONEncoder().encode(preferences))
        XCTAssertEqual(restored.engine, .provider)
        XCTAssertEqual(restored.pitch, .bright)
        XCTAssertEqual(restored.providerVoice, "zh-CN-XiaoxiaoNeural")
        XCTAssertEqual(restored.providerSpeechModel, "gpt-4o-mini-tts")

        restored.engine = .system
        restored.pitch = .natural
        restored.providerVoice = " "
        restored.providerSpeechModel = ""
        XCTAssertEqual(restored, SpeechPreferences())
    }

    func testStreamingDecoderAcceptsEmptyRelayDeltaRoleFinishReasonStopSequenceAndThinkingParts() throws {
        var decoder = TranslationStreamDecoder()
        let payload =
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\",\"content\":\"你\"},\"finish_reason\":\"\"}]}\n\n" +
            "data: {\"choices\":[{\"index\":0,\"delta\":{\"role\":\"\",\"content\":[{\"type\":\"thinking\",\"thinking\":\"internal\"},{\"type\":\"text\",\"text\":\"好\"}]},\"finish_reason\":\"stop_sequence\"}]}\n\n" +
            "data: [DONE]\n\n"

        var updates: [String] = []
        for byte in payload.utf8 {
            if let update = try decoder.consume(byte: byte) { updates.append(update) }
        }

        XCTAssertEqual(updates, ["你", "你好"])
        XCTAssertEqual(try decoder.finish(), "你好")

        let thinkingOnly = Data(#"{"choices":[{"index":0,"message":{"role":"assistant","content":[{"type":"thinking","thinking":"plan"}]},"finish_reason":"stop"}]}"#.utf8)
        XCTAssertThrowsError(try TranslationStreamDecoder.completedText(from: thinkingOnly)) { error in
            XCTAssertEqual(error as? TranslationStreamDecoder.Failure, .reasoningOnly)
        }
    }
}
