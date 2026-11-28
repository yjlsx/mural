import XCTest

final class TranslationSmokeTests: XCTestCase {
    @MainActor
    func testLargestTextKeepsCaptionsVisibleAndLanguageDirectionEditable() throws {
        guard #available(iOS 18, *) else { throw XCTSkip("需要无需配置接口的本机翻译模式") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()

        let direction = app.buttons["language-direction"]
        XCTAssertTrue(direction.waitForExistence(timeout: 6))
        let captions = app.scrollViews["conversation-scroll"]
        let listen = app.buttons["listen-button"]
        XCTAssertTrue(listen.isHittable)
        XCTAssertTrue(captions.isHittable)
        XCTAssertGreaterThanOrEqual(captions.frame.height, 120)
        XCTAssertLessThanOrEqual(captions.frame.maxY, listen.frame.minY)

        direction.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "原文语言：")).firstMatch.tap()
        app.buttons["中文"].tap()
        direction.tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "目标语言：")).firstMatch.tap()
        app.buttons["英语"].tap()
        XCTAssertEqual(direction.value as? String, "中文 → 英语")
        direction.tap()
        app.buttons["交换语言"].tap()
        XCTAssertEqual(direction.value as? String, "英语 → 中文")
        XCTAssertTrue(listen.isHittable)
    }

    @MainActor
    func testLargestTextKeepsKeyboardControlsReachableAndRetainsDraft() throws {
        guard #available(iOS 18, *) else { throw XCTSkip("需要无需配置接口的本机翻译模式") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXXL"]
        app.launch()

        let toggle = app.buttons["toggle-text-input"]
        XCTAssertTrue(toggle.waitForExistence(timeout: 6))
        toggle.tap()
        let source = app.descendants(matching: .any).matching(identifier: "source-text").firstMatch
        XCTAssertTrue(source.waitForExistence(timeout: 3))
        source.tap()
        source.typeText("Hello")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 3))
        let translate = app.buttons["translate-button"]
        XCTAssertTrue(translate.isHittable && translate.isEnabled)
        XCTAssertTrue(toggle.isHittable)
        XCTAssertLessThanOrEqual(source.frame.maxY, translate.frame.minY)
        XCTAssertLessThanOrEqual(translate.frame.maxY, keyboard.frame.minY)
        toggle.tap()
        XCTAssertTrue(app.buttons["listen-button"].waitForExistence(timeout: 3))
        toggle.tap()
        XCTAssertTrue(source.waitForExistence(timeout: 3))
        XCTAssertEqual(source.value as? String, "Hello")
    }

    @MainActor
    func testTypingAndClearingWithoutStartingMicrophoneOrConfiguringProvider() {
        continueAfterFailure = false
        let app = XCUIApplication()
        #if DEBUG && targetEnvironment(simulator)
        app.launchArguments = ["-mural-ui-conversation"]
        #endif
        app.launch()
        let guidance = app.descendants(matching: .any).matching(identifier: "first-turn-guidance").firstMatch
        XCTAssertTrue(guidance.waitForExistence(timeout: 6))
        XCTAssertTrue(guidance.isHittable)
        let swap = app.buttons["swap-languages"]
        XCTAssertTrue(swap.isHittable)
        let source = app.descendants(matching: .any).matching(identifier: "source-text").firstMatch
        let toggleInput = app.buttons["toggle-text-input"]
        XCTAssertTrue(toggleInput.waitForExistence(timeout: 6))
        XCTAssertFalse(source.exists)
        XCTAssertFalse(app.buttons["translate-button"].exists)
        toggleInput.tap()
        XCTAssertTrue(source.waitForExistence(timeout: 6))
        XCTAssertTrue(app.descendants(matching: .any).matching(identifier: "paste-text-button").firstMatch.exists)
        XCTAssertTrue(app.staticTexts["source-count-label"].exists)
        source.tap()
        let keyboardTranslate = app.buttons["keyboard-translate-button"]
        XCTAssertTrue(keyboardTranslate.waitForExistence(timeout: 3))
        XCTAssertFalse(keyboardTranslate.isEnabled)
        source.typeText("Good morning")
        XCTAssertEqual(source.value as? String, "Good morning")
        if #available(iOS 18, *) { XCTAssertTrue(keyboardTranslate.isEnabled) }
        else { XCTAssertFalse(keyboardTranslate.isEnabled) }
        toggleInput.tap()
        if #available(iOS 18, *) { XCTAssertTrue(app.buttons["listen-button"].waitForExistence(timeout: 3)) }
        else { XCTAssertTrue(app.buttons["设置翻译接口"].waitForExistence(timeout: 3)) }
        XCTAssertFalse(source.exists)
        let resume = app.buttons["resume-current-draft"]
        XCTAssertTrue(resume.waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts["Good morning"].exists)
        resume.tap()
        XCTAssertTrue(source.waitForExistence(timeout: 3))
        XCTAssertEqual(source.value as? String, "Good morning")
        source.tap()
        let clear = app.buttons["clear-current-input"]
        XCTAssertTrue(clear.waitForExistence(timeout: 3))
        clear.tap()
        let confirmation = app.alerts["清空当前输入的文字？"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 3))
        confirmation.buttons["继续编辑"].tap()
        XCTAssertEqual(source.value as? String, "Good morning")
        clear.tap()
        confirmation.buttons["清空输入"].tap()
        XCTAssertFalse(clear.exists)
        source.tap()
        XCTAssertTrue(keyboardTranslate.waitForExistence(timeout: 3))
        XCTAssertFalse(keyboardTranslate.isEnabled)
        XCTAssertNotEqual(source.value as? String, "Good morning")
    }

    @MainActor
    func testPrivacyAndHistoryAreReachableWithoutSetup() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let settings = app.buttons["设置"]
        XCTAssertTrue(settings.waitForExistence(timeout: 6))
        settings.tap()
        let autoSpeak = app.switches["auto-speak-toggle"]
        XCTAssertTrue(autoSpeak.waitForExistence(timeout: 3))
        XCTAssertEqual(autoSpeak.value as? String, "0")
        let help = app.buttons["使用帮助"]
        app.reveal(help)
        help.tap()
        XCTAssertTrue(app.navigationBars["使用帮助"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts.matching(identifier: "help-point").firstMatch.waitForExistence(timeout: 3))
        let history = app.buttons["help-topic-history"]
        app.reveal(history)
        XCTAssertEqual(history.value as? String, "已收起")
        history.tap()
        XCTAssertEqual(history.value as? String, "已展开")
        app.navigationBars["使用帮助"].buttons["设置"].tap()
        let license = app.buttons["开源许可"]
        app.reveal(license)
        license.tap()
        XCTAssertTrue(app.navigationBars["开源许可"].waitForExistence(timeout: 3))
        XCTAssertTrue(app.staticTexts.matching(identifier: "license-text").firstMatch.waitForExistence(timeout: 3))
        app.navigationBars["开源许可"].buttons["设置"].tap()
        let privacy = app.buttons["隐私与数据"]
        app.reveal(privacy)
        privacy.tap()
        XCTAssertTrue(app.switches["保存翻译历史"].waitForExistence(timeout: 3))

        app.terminate()
        app.launch()
        app.tabBars.buttons["历史"].tap()
        let favorites = app.buttons["只看收藏"]
        XCTAssertTrue(favorites.waitForExistence(timeout: 3))
        favorites.tap()
        XCTAssertTrue(app.buttons["显示全部记录"].exists)
        XCTAssertTrue(app.navigationBars["收藏的翻译"].waitForExistence(timeout: 3))
        app.tabBars.buttons["翻译"].tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 3))
    }

    @MainActor
    func testMicrophoneLanguageCanChangeWithoutChangingAutomaticTranslationOrStartingAudio() throws {
        guard #available(iOS 18, *) else { throw XCTSkip("需要无需配置接口的本机翻译模式") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let source = app.buttons["source-language"]
        XCTAssertTrue(source.waitForExistence(timeout: 6))
        source.tap()
        app.buttons["自动识别"].tap()
        app.buttons["target-language"].tap()
        app.buttons["中文"].tap()
        source.tap()
        app.buttons["microphone-language"].tap()
        app.buttons["日语"].tap()
        app.buttons["完成"].tap()
        let listen = app.buttons["listen-button"]
        XCTAssertTrue(listen.waitForExistence(timeout: 3))
        XCTAssertEqual(listen.label, "说话 · 日语")
        XCTAssertEqual(source.value as? String, "自动识别")
        app.terminate()
        app.launch()
        XCTAssertTrue(listen.waitForExistence(timeout: 6))
        XCTAssertEqual(listen.label, "说话 · 日语")
        app.buttons["设置"].tap()
        let pack = app.descendants(matching: .any).matching(identifier: "offline-caption-direction").firstMatch
        XCTAssertTrue(pack.waitForExistence(timeout: 3))
        XCTAssertEqual(pack.value as? String, "日语 → 中文")
        app.buttons["完成"].tap()
        source.tap()
        app.buttons["英语"].tap()
        XCTAssertEqual(listen.label, "说话 · 英语")
        source.tap()
        app.buttons["自动识别"].tap()
        XCTAssertEqual(listen.label, "说话 · 日语")
        source.tap()
        app.buttons["microphone-language"].tap()
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "跟随 iPhone")).firstMatch.tap()
        app.buttons["完成"].tap()
    }

    @MainActor
    func testMatchingMicrophoneOffersBothCorrectionsWithoutRecordingOrChangingTypedAutoDetection() throws {
        guard #available(iOS 18, *) else { throw XCTSkip("需要无需配置接口的本机翻译模式") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let source = app.buttons["source-language"]
        let target = app.buttons["target-language"]
        let listen = app.buttons["listen-button"]
        XCTAssertTrue(source.waitForExistence(timeout: 6))
        source.tap()
        app.buttons["自动识别"].tap()
        target.tap()
        app.buttons["中文"].tap()
        source.tap()
        app.buttons["microphone-language"].tap()
        app.buttons["中文"].tap()
        app.buttons["完成"].tap()

        XCTAssertEqual(listen.label, "调整语音方向")
        listen.tap()
        app.buttons["取消"].tap()
        XCTAssertEqual(listen.label, "调整语音方向")
        listen.tap()
        app.buttons["更改目标语言"].tap()
        app.buttons["日语"].tap()
        XCTAssertEqual(listen.label, "说话 · 中文")
        XCTAssertEqual(target.value as? String, "日语")
        target.tap()
        app.buttons["中文"].tap()
        listen.tap()
        app.buttons["更改收音语言"].tap()
        app.buttons["英语"].tap()
        XCTAssertEqual(listen.label, "说话 · 英语")
        XCTAssertEqual(source.value as? String, "自动识别")
        XCTAssertEqual(target.value as? String, "中文")
        XCTAssertFalse(app.alerts.firstMatch.exists)
        XCTAssertFalse(app.descendants(matching: .any).matching(identifier: "speech-listening-status").firstMatch.exists)
    }

    @MainActor
    func testLanguagesAreIndependentlySelectableOnTranslationScreen() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        let source = app.buttons["source-language"]
        let target = app.buttons["target-language"]
        XCTAssertTrue(source.waitForExistence(timeout: 6))
        if #available(iOS 18, *) { XCTAssertTrue(app.buttons["listen-button"].isHittable) }
        source.tap()
        app.buttons["自动识别"].tap()
        target.tap()
        XCTAssertFalse(app.buttons["自动识别"].exists)
        app.buttons["中文"].tap()
        XCTAssertEqual(source.value as? String, "自动识别")
        XCTAssertEqual(target.value as? String, "中文")
        source.tap()
        app.buttons["日语"].tap()
        app.terminate()
        app.launch()
        XCTAssertTrue(source.waitForExistence(timeout: 6))
        XCTAssertEqual(source.value as? String, "日语")
        XCTAssertEqual(target.value as? String, "中文")
    }
}
