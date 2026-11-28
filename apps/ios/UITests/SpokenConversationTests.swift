#if DEBUG && targetEnvironment(simulator)
import XCTest

@MainActor
final class SpokenConversationTests: XCTestCase {
    private func launchConversation(arguments: [String] = []) throws -> XCUIApplication {
        guard #available(iOS 18, *) else { throw XCTSkip("本机翻译会话场景需要 iOS 18 或更新版本") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-mural-ui-conversation"] + arguments
        app.launch()
        return app
    }

    private func assertPreview(in app: XCUIApplication, original: String, translation: String, finishLabel: String = "结束说话") {
        let draft = app.staticTexts["draft-translation"]
        let source = app.staticTexts[original]
        XCTAssertTrue(draft.waitForExistence(timeout: 5))
        XCTAssertEqual(draft.label, translation)
        XCTAssertTrue(source.exists)
        XCTAssertLessThanOrEqual(draft.frame.maxY, source.frame.minY + 1)
        XCTAssertEqual(app.buttons["listen-button"].label, finishLabel)
    }

    private func speaker(in app: XCUIApplication, for summary: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND value == %@", "speak-", summary)).firstMatch
    }

    private func waitForLabel(_ label: String, on element: XCUIElement) {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND label == %@", label), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 5), .completed)
    }

    private func text(in app: XCUIApplication, identifier: String, content: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "identifier == %@ AND (label == %@ OR value == %@)", identifier, content, content)).firstMatch
    }

    private func attach(_ app: XCUIApplication, name: String) {
        let evidence = XCTAttachment(screenshot: app.screenshot())
        evidence.name = name
        evidence.lifetime = .keepAlways
        add(evidence)
    }

    func testIOS17KeepsDraftUntilProviderConsentAndRestoresTranslatedHistory() throws {
        guard ProcessInfo.processInfo.operatingSystemVersion.majorVersion == 17 else { throw XCTSkip("必须在 iOS 17.x 验证自选接口首启，不用较新系统代替") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-mural-ui-conversation", "-mural-ui-provider-setup"]
        app.launch()
        let setup = app.buttons["设置翻译接口"]
        XCTAssertTrue(setup.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "iOS 17 需要使用你自己的翻译接口")).firstMatch.exists)
        XCTAssertFalse(app.buttons["listen-button"].exists)
        app.buttons["toggle-text-input"].tap()
        let input = app.descendants(matching: .any).matching(identifier: "source-text").firstMatch
        input.tap()
        input.typeText("Two tickets, please.")
        XCTAssertFalse(app.buttons["keyboard-translate-button"].isEnabled)
        app.buttons["收起键盘"].tap()
        setup.tap()
        XCTAssertFalse(app.buttons["translation-service"].exists)
        let key = app.secureTextFields["api-key"]
        key.tap()
        key.typeText(UUID().uuidString)
        let save = app.navigationBars.buttons["保存并完成"]
        let consent = app.alerts["允许发送给这个服务？"]
        save.tap()
        XCTAssertTrue(consent.waitForExistence(timeout: 5))
        XCTAssertTrue(consent.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "https://setup.invalid/v1/chat/completions")).firstMatch.exists)
        consent.buttons["取消"].tap()
        XCTAssertTrue(save.isEnabled)
        save.tap()
        consent.buttons["同意并保存"].tap()
        let submit = app.buttons["translate-button"]
        XCTAssertTrue(submit.waitForExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, "Two tickets, please.")
        XCTAssertFalse(app.staticTexts["translated-text"].exists)
        submit.tap()
        XCTAssertTrue(text(in: app, identifier: "translated-text", content: "请给我两张票。").waitForExistence(timeout: 5))
        app.terminate()
        app.launchArguments += ["-mural-ui-reopen"]
        app.launch()
        XCTAssertTrue(app.buttons["listen-button"].waitForExistence(timeout: 5))
        XCTAssertFalse(setup.exists)
        app.tabBars.buttons["历史"].tap()
        XCTAssertTrue(text(in: app, identifier: "history-translation", content: "请给我两张票。").waitForExistence(timeout: 5))
        XCTAssertTrue(text(in: app, identifier: "history-day", content: "今天").exists)
        XCTAssertEqual(app.staticTexts.matching(identifier: "history-translation").count, 1)
    }

    func testUnavailableKeychainOffersLocalRecheckAndKeepsTypedDraftForSystemTranslation() throws {
        let app = try launchConversation(arguments: ["-mural-ui-keychain-unavailable"])
        let retry = app.buttons["重新检查钥匙串"]
        XCTAssertTrue(retry.waitForExistence(timeout: 5))
        retry.tap()
        XCTAssertTrue(app.staticTexts["仍无法读取，请稍后再试。"].exists)
        XCTAssertFalse(app.buttons["设置翻译接口"].exists)
        app.buttons["toggle-text-input"].tap()
        let input = app.descendants(matching: .any).matching(identifier: "source-text").firstMatch
        input.tap()
        input.typeText("Two tickets, please.")
        XCTAssertFalse(app.buttons["keyboard-translate-button"].isEnabled)
        app.buttons["收起键盘"].tap()
        app.buttons["设置"].tap()
        XCTAssertTrue(app.navigationBars["设置"].waitForExistence(timeout: 5))
        XCTAssertTrue(retry.exists)
        XCTAssertFalse(app.buttons["删除已保存的 Key"].exists)
        let fetch = app.buttons["fetch-models"]
        app.locate(fetch)
        XCTAssertFalse(fetch.isEnabled)
        let service = app.buttons["translation-service"]
        app.reveal(service)
        service.tap()
        app.buttons["本机翻译"].tap()
        app.navigationBars.buttons["完成"].tap()
        XCTAssertEqual(input.value as? String, "Two tickets, please.")
        XCTAssertFalse(app.staticTexts["translated-text"].exists)
        app.buttons["translate-button"].tap()
        XCTAssertTrue(text(in: app, identifier: "translated-text", content: "请给我两张票。").waitForExistence(timeout: 5))
    }

    func testUnsavedModelCannotBeSwipedAwayAndOnlyExplicitSaveChangesTheProvider() throws {
        let app = try launchConversation(arguments: ["-mural-ui-provider-recovery"])
        let settings = app.buttons["设置"]
        settings.tap()
        let field = app.textFields["model-name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        app.reveal(field)
        let original = try XCTUnwrap(field.value as? String)
        field.tap()
        field.typeText("-changed")
        let edited = try XCTUnwrap(field.value as? String)
        XCTAssertNotEqual(edited, original)
        let bar = app.navigationBars["设置"]
        bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 0.1, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        XCTAssertTrue(bar.buttons["保存并完成"].isHittable)
        bar.buttons["取消"].tap()
        app.alerts.buttons["继续编辑"].tap()
        XCTAssertEqual(field.value as? String, edited)
        bar.buttons["取消"].tap()
        app.alerts.buttons["放弃并关闭"].tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertEqual(field.value as? String, original)
        field.tap()
        field.typeText("-saved")
        let saved = try XCTUnwrap(field.value as? String)
        bar.buttons["保存并完成"].tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        XCTAssertEqual(field.value as? String, saved)
        XCTAssertTrue(bar.buttons["完成"].exists)
    }

    func testPendingKeyNeedsConsentAndSwitchingModesCannotSilentlyDiscardIt() throws {
        let app = try launchConversation(arguments: ["-mural-ui-provider-recovery"])
        app.buttons["设置"].tap()
        let bar = app.navigationBars["设置"]
        let key = app.secureTextFields["api-key"]
        key.tap()
        key.typeText(UUID().uuidString)
        bar.buttons["保存并完成"].tap()
        let consent = app.alerts["允许发送给这个服务？"]
        XCTAssertTrue(consent.waitForExistence(timeout: 5))
        consent.buttons["取消"].tap()
        XCTAssertTrue(bar.buttons["保存并完成"].isEnabled)
        let service = app.buttons["translation-service"]
        app.reveal(service)
        service.tap()
        app.buttons["本机翻译"].tap()
        let discard = app.alerts["放弃未保存的接口修改？"]
        discard.buttons["继续编辑"].tap()
        XCTAssertTrue(key.exists && bar.buttons["保存并完成"].isEnabled)
        service.tap()
        app.buttons["本机翻译"].tap()
        discard.buttons["放弃并切换"].tap()
        XCTAssertTrue(bar.buttons["完成"].waitForExistence(timeout: 5))
        XCTAssertFalse(key.exists)
        service.tap()
        app.buttons["自选接口"].tap()
        XCTAssertTrue(key.waitForExistence(timeout: 5))
        XCTAssertTrue(bar.buttons["完成"].exists)
        let fetch = app.buttons["fetch-models"]
        let reauthorize = app.buttons["重新授权已保存的 Key"]
        app.locate(fetch)
        XCTAssertFalse(fetch.isEnabled)
        app.reveal(reauthorize)
        XCTAssertTrue(reauthorize.isEnabled)
        XCTAssertFalse(app.buttons["发送测试请求"].exists)
        reauthorize.tap()
        XCTAssertTrue(consent.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "https://recovery.invalid/v1/chat/completions")).firstMatch.waitForExistence(timeout: 5))
        consent.buttons["取消"].tap()
        app.locate(fetch)
        XCTAssertFalse(fetch.isEnabled)
        app.reveal(reauthorize)
        reauthorize.tap()
        consent.buttons["同意并保存"].tap()
        app.locate(app.staticTexts["已重新授权原接口，未发送草稿。"])
        app.locate(fetch)
        XCTAssertTrue(fetch.isEnabled)
    }

    func testFailedDeviceDetectionOffersSourcePickerAndWaitsForManualSubmit() throws {
        let app = try launchConversation()
        app.buttons["source-language"].tap()
        app.buttons["自动识别"].tap()
        app.buttons["toggle-text-input"].tap()
        let input = app.descendants(matching: .any).matching(identifier: "source-text").firstMatch
        input.tap()
        input.typeText("OK")
        app.buttons["keyboard-translate-button"].tap()
        let choose = app.buttons["recover-source-language"]
        XCTAssertTrue(choose.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["recover-target-language"].exists)
        choose.tap()
        app.navigationBars["原文语言"].buttons["完成"].tap()
        XCTAssertTrue(choose.waitForExistence(timeout: 5))
        choose.tap()
        app.buttons["英语"].tap()
        XCTAssertEqual(input.value as? String, "OK")
        let translated = speaker(in: app, for: "中文，好")
        XCTAssertFalse(translated.exists)
        app.buttons["translate-button"].tap()
        XCTAssertTrue(translated.waitForExistence(timeout: 5))
    }

    func testCheckingProviderFromFailedDraftOnlyResendsAfterManualRetry() throws {
        let app = try launchConversation(arguments: ["-mural-ui-provider-recovery", "-mural-ui-delay-first-probe"])
        app.buttons["toggle-text-input"].tap()
        let input = app.descendants(matching: .any).matching(identifier: "source-text").firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("Two tickets, please.")
        let keyboardTranslate = app.buttons["keyboard-translate-button"]
        XCTAssertTrue(keyboardTranslate.waitForExistence(timeout: 5))
        keyboardTranslate.tap()
        let settings = app.buttons["检查翻译接口设置"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.tap()
        let probe = app.buttons["发送测试请求"]
        app.reveal(probe)
        probe.tap()
        let stop = app.buttons["停止连接测试"]
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        stop.tap()
        app.locate(app.staticTexts["已停止等待测试结果。服务商可能已收到测试短句；未发送会话原文。"])
        app.reveal(probe)
        probe.tap()
        let success = "测试成功，接口已返回测试译文。没有发送本段原文。"
        app.locate(app.staticTexts[success])
        app.navigationBars.buttons["完成"].tap()
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, "Two tickets, please.")
        XCTAssertFalse(app.staticTexts[success].exists)
        XCTAssertFalse(app.staticTexts["translated-text"].exists)
        app.buttons["toggle-text-input"].tap()
        app.buttons["已核对，重试本段"].tap()
        XCTAssertTrue(text(in: app, identifier: "translated-text", content: "请给我两张票。").waitForExistence(timeout: 5))
        app.tabBars.buttons["历史"].tap()
        XCTAssertTrue(text(in: app, identifier: "history-translation", content: "请给我两张票。").waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts.matching(identifier: "history-translation").count, 1)
    }

    func testLiveCaptionFinalSpeakerReverseReplyAndReopenedHistory() throws {
        let app = try launchConversation(arguments: ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryL"])
        let listen = app.buttons["listen-button"]
        XCTAssertTrue(listen.waitForExistence(timeout: 5))
        listen.tap()
        assertPreview(in: app, original: "Two tickets", translation: "两张票")
        let listening = app.descendants(matching: .any).matching(identifier: "speech-listening-status").firstMatch
        XCTAssertTrue(listening.label.contains("iPhone 麦克风收音中"))
        let speakers = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "speak-"))
        XCTAssertEqual(speakers.count, 0)
        attach(app, name: "01-合成录音中的双语字幕")

        listen.tap()
        let first = speaker(in: app, for: "中文，请给我两张票。")
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        XCTAssertFalse(listening.exists)
        let firstID = first.identifier
        let translation = text(in: app, identifier: "translated-text", content: "请给我两张票。")
        let original = text(in: app, identifier: "original-text", content: "Two tickets, please.")
        let reply = app.buttons["用中文回复"]
        XCTAssertTrue(translation.exists && original.exists)
        let forwardHeading = app.staticTexts["英语译成中文"]
        XCTAssertTrue(forwardHeading.exists)
        let forwardX = forwardHeading.frame.minX
        XCTAssertFalse(app.buttons["toggle-original"].exists)
        XCTAssertLessThanOrEqual(translation.frame.maxY, original.frame.minY + 1)
        XCTAssertFalse(app.staticTexts["draft-translation"].exists)
        XCTAssertTrue(first.isHittable && reply.isHittable)
        XCTAssertGreaterThan(first.frame.midX, reply.frame.midX)
        XCTAssertGreaterThanOrEqual(first.frame.minY, translation.frame.maxY - 1)
        first.tap()
        XCTAssertEqual(first.label, "停止朗读")
        attach(app, name: "02-合成定稿卡片与本段点播状态")
        first.tap()
        XCTAssertEqual(first.label, "朗读本段译文")

        let follow = app.buttons["follow-captions"]
        follow.tap()
        waitForLabel("回到最新并继续跟随字幕", on: follow)
        reply.tap()
        assertPreview(in: app, original: "明天下午", translation: "Tomorrow afternoon")
        let reverseHeading = app.staticTexts["中文译成英语"]
        XCTAssertTrue(reverseHeading.exists)
        let reverseX = reverseHeading.frame.minX
        if app.scrollViews["conversation-scroll"].frame.width >= 320 {
            XCTAssertGreaterThan(reverseX, forwardX + 10)
        } else {
            XCTAssertEqual(reverseX, forwardX, accuracy: 1)
        }
        waitForLabel("暂停跟随最新字幕", on: follow)
        listen.tap()
        let second = speaker(in: app, for: "英语，Tomorrow at three in the afternoon.")
        XCTAssertTrue(second.waitForExistence(timeout: 5))
        XCTAssertTrue(reverseHeading.exists)
        XCTAssertEqual(reverseHeading.frame.minX, reverseX, accuracy: 1)
        let secondID = second.identifier
        XCTAssertNotEqual(secondID, firstID)
        second.tap()
        XCTAssertEqual(second.label, "停止朗读")

        app.terminate()
        app.launchArguments = ["-mural-ui-conversation", "-mural-ui-reopen"]
        app.launch()
        XCTAssertTrue(listen.waitForExistence(timeout: 5))
        XCTAssertEqual(speakers.count, 0)
        app.tabBars.buttons["历史"].tap()
        let restored = app.buttons[firstID]
        XCTAssertTrue(restored.waitForExistence(timeout: 5))
        XCTAssertEqual(speakers.count, 2)
        XCTAssertEqual(app.buttons[secondID].label, "朗读本段译文")
        XCTAssertEqual(restored.value as? String, "中文，请给我两张票。")
        let historyTranslation = text(in: app, identifier: "history-translation", content: "请给我两张票。")
        let historyOriginal = text(in: app, identifier: "history-original", content: "Two tickets, please.")
        XCTAssertTrue(historyTranslation.exists && historyOriginal.exists)
        XCTAssertLessThanOrEqual(historyTranslation.frame.maxY, historyOriginal.frame.minY + 1)
        XCTAssertFalse(app.buttons["toggle-history-text"].exists)
        restored.tap()
        XCTAssertEqual(restored.label, "停止朗读")
        let pinnedStop = app.buttons["stop-current-playback"]
        XCTAssertEqual(pinnedStop.value as? String, restored.value as? String)
        XCTAssertEqual(app.buttons[secondID].label, "朗读本段译文")
        app.buttons[secondID].tap()
        XCTAssertEqual(app.buttons[secondID].label, "停止朗读")
        XCTAssertEqual(restored.label, "朗读本段译文")
        XCTAssertEqual(pinnedStop.value as? String, app.buttons[secondID].value as? String)
        pinnedStop.tap()
        waitForLabel("朗读本段译文", on: app.buttons[secondID])
        XCTAssertFalse(pinnedStop.exists)
        app.buttons[secondID].tap()
        waitForLabel("停止朗读", on: app.buttons[secondID])

        let issueID = "playback-issue-\(secondID.dropFirst("speak-".count))"
        let issue = app.descendants(matching: .any).matching(identifier: issueID).firstMatch
        XCTAssertFalse(issue.exists)
        XCUIDevice.shared.press(.home)
        app.activate()
        XCTAssertTrue(issue.waitForExistence(timeout: 5))
        XCTAssertTrue(issue.label.contains("中断"))
        waitForLabel("朗读本段译文", on: app.buttons[secondID])
        XCTAssertEqual(restored.label, "朗读本段译文")
        XCTAssertEqual(speakers.count, 2)
        app.buttons[secondID].tap()
        waitForLabel("停止朗读", on: app.buttons[secondID])
        XCTAssertFalse(issue.exists)
    }

    func testPresentedReaderGetsAnEnglishOutputWarningBeforeAllowingSpeakerPlayback() throws {
        let app = try launchConversation(arguments: ["-mural-ui-headphones-disconnect-on-play"])
        app.buttons["交换语言"].tap()
        let listen = app.buttons["listen-button"]
        waitForLabel("说话 · 中文", on: listen)
        listen.tap()
        assertPreview(in: app, original: "明天下午", translation: "Tomorrow afternoon")
        listen.tap()
        let turn = speaker(in: app, for: "英语，Tomorrow at three in the afternoon.")
        XCTAssertTrue(turn.waitForExistence(timeout: 5))
        let issueID = "playback-issue-\(turn.identifier.dropFirst("speak-".count))"
        app.buttons["给对方看本段译文"].tap()
        let play = app.buttons["presented-playback"]
        waitForLabel("Listen", on: play)
        play.tap()
        let notice = app.descendants(matching: .any).matching(identifier: issueID).firstMatch
        XCTAssertTrue(notice.waitForExistence(timeout: 5))
        XCTAssertTrue(notice.label.contains("others may hear the translation"))
        XCTAssertEqual(play.label, "Listen")
        play.tap()
        waitForLabel("Stop reading", on: play)
        XCTAssertFalse(notice.exists)
    }

    func testPresentedTurnOnlyStartsAReplyOnRequestInTheReadersLanguage() throws {
        let app = try launchConversation()
        app.buttons["交换语言"].tap()
        let listen = app.buttons["listen-button"]
        waitForLabel("说话 · 中文", on: listen)
        listen.tap()
        assertPreview(in: app, original: "明天下午", translation: "Tomorrow afternoon")
        listen.tap()
        let first = speaker(in: app, for: "英语，Tomorrow at three in the afternoon.")
        XCTAssertTrue(first.waitForExistence(timeout: 5))
        let present = app.buttons["给对方看本段译文"]
        first.tap()
        present.tap()
        let shown = app.staticTexts["presented-translation"]
        waitForLabel("Tomorrow at three in the afternoon.", on: shown)
        let hiddenOriginal = app.staticTexts["original-text"]
        XCTAssertFalse(hiddenOriginal.exists && hiddenOriginal.isHittable)
        let playback = app.buttons["presented-playback"]
        let reply = app.buttons["presented-reply"]
        waitForLabel("Listen", on: playback)
        waitForLabel("Reply in English", on: reply)
        let slow = app.buttons["presented-slow-playback"]
        waitForLabel("Listen slowly", on: slow)
        slow.tap()
        waitForLabel("Stop reading", on: playback)
        let close = app.buttons["presented-close"]
        waitForLabel("Close", on: close)
        close.tap()
        waitForLabel("说话 · 中文", on: listen)
        waitForLabel("朗读本段译文", on: first)
        XCTAssertFalse(app.staticTexts["draft-translation"].exists)

        present.tap()
        playback.tap()
        waitForLabel("Stop reading", on: playback)
        reply.tap()
        assertPreview(in: app, original: "Two tickets", translation: "两张票", finishLabel: "Finish speaking")
        XCTAssertFalse(shown.exists)
        XCTAssertFalse(app.buttons["stop-current-playback"].exists)
        listen.tap()
        XCTAssertTrue(speaker(in: app, for: "中文，请给我两张票。").waitForExistence(timeout: 5))
        waitForLabel("说话 · 英语", on: listen)
    }

    func testFinishingSpokenReplyClosesMicAndSeparatesCancellationFromStop() throws {
        let app = try launchConversation(arguments: ["-mural-ui-wait-english-final"])
        app.buttons["交换语言"].tap()
        let listen = app.buttons["listen-button"]
        listen.tap()
        assertPreview(in: app, original: "明天下午", translation: "Tomorrow afternoon")
        listen.tap()
        app.buttons["给对方看本段译文"].tap()
        app.buttons["presented-reply"].tap()
        assertPreview(in: app, original: "Two tickets", translation: "两张票", finishLabel: "Finish speaking")
        let bottom = listen.frame
        listen.tap()
        let status = app.descendants(matching: .any).matching(identifier: "speech-finishing").firstMatch
        waitForLabel("Microphone off · Finishing transcript…", on: status)
        XCTAssertFalse(listen.exists)
        let cancel = app.buttons["cancel-final-wait"]
        XCTAssertEqual(cancel.label, "Cancel wait")
        XCTAssertFalse(bottom.intersects(cancel.frame))
        cancel.tap()
        waitForLabel("说话 · 英语", on: listen)
        XCTAssertTrue(app.buttons["resume-current-draft"].exists)
        XCTAssertFalse(speaker(in: app, for: "中文，请给我两张票。").exists)
    }

    func testMicrophoneReadyCueUsesSpokenLanguageBeforeAnyTranscript() throws {
        let app = try launchConversation(arguments: ["-mural-ui-no-partial"])
        let listen = app.buttons["listen-button"]
        listen.tap()
        let ready = app.staticTexts["microphone-ready"]
        waitForLabel("Speak now", on: ready)
        XCTAssertTrue(ready.isHittable)
        XCTAssertFalse(app.staticTexts["draft-translation"].exists)
        listen.tap()
        XCTAssertTrue(speaker(in: app, for: "中文，请给我两张票。").waitForExistence(timeout: 5))
        XCTAssertFalse(ready.exists)
        app.buttons["给对方看本段译文"].tap()
        app.buttons["presented-reply"].tap()
        waitForLabel("现在可以说话了", on: ready)
        listen.tap()
        XCTAssertTrue(speaker(in: app, for: "英语，Tomorrow at three in the afternoon.").waitForExistence(timeout: 5))
    }

    func testPresentedReplyWithUnknownSourceNeedsAnExplicitDestination() throws {
        let app = try launchConversation()
        app.buttons["source-language"].tap()
        app.buttons["自动识别"].tap()
        app.buttons["toggle-text-input"].tap()
        let input = app.descendants(matching: .any).matching(identifier: "source-text").firstMatch
        input.tap()
        input.typeText("Two tickets, please.")
        app.buttons["keyboard-translate-button"].tap()
        let present = app.buttons["给对方看本段译文"]
        XCTAssertTrue(present.waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["source-language"].value as? String, "自动识别")
        present.tap()
        app.buttons["presented-reply"].tap()
        let english = try XCTUnwrap(Locale(identifier: "zh-Hans").localizedString(forLanguageCode: "en"))
        let destination = app.buttons[english]
        XCTAssertTrue(destination.waitForExistence(timeout: 5))
        destination.tap()
        assertPreview(in: app, original: "明天下午", translation: "Tomorrow afternoon")
        app.buttons["listen-button"].tap()
        XCTAssertTrue(speaker(in: app, for: "英语，Tomorrow at three in the afternoon.").waitForExistence(timeout: 5))
        XCTAssertEqual(app.buttons["target-language"].value as? String, "英语")
    }

    func testWideningFavoriteSearchKeepsWordsAndOnlyRevealsMatchingHistoryOnRequest() throws {
        let app = try launchConversation()
        let listen = app.buttons["listen-button"]
        listen.tap()
        assertPreview(in: app, original: "Two tickets", translation: "两张票")
        listen.tap()
        XCTAssertTrue(speaker(in: app, for: "中文，请给我两张票。").waitForExistence(timeout: 5))
        app.buttons["用中文回复"].tap()
        assertPreview(in: app, original: "明天下午", translation: "Tomorrow afternoon")
        listen.tap()
        XCTAssertTrue(speaker(in: app, for: "英语，Tomorrow at three in the afternoon.").waitForExistence(timeout: 5))
        app.tabBars.buttons["历史"].tap()
        app.buttons["只看收藏"].tap()
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("please tickets\n")
        let widen = app.buttons["在全部历史中搜索"]
        XCTAssertTrue(widen.waitForExistence(timeout: 5))
        let row = text(in: app, identifier: "history-translation", content: "请给我两张票。")
        XCTAssertFalse(row.exists)
        widen.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertEqual(search.value as? String, "please tickets")
        XCTAssertEqual(app.staticTexts.matching(identifier: "history-translation").count, 1)
        XCTAssertFalse(app.buttons["erase-all-history"].exists)
    }

    func testDiscardingParkedDraftRequiresConfirmationAndLeavesReopenedOriginalAndHistory() throws {
        let app = try launchConversation()
        let listen = app.buttons["listen-button"]
        listen.tap()
        assertPreview(in: app, original: "Two tickets", translation: "两张票")
        listen.tap()
        XCTAssertTrue(speaker(in: app, for: "中文，请给我两张票。").waitForExistence(timeout: 5))
        let toggleInput = app.buttons["toggle-text-input"]
        let input = app.descendants(matching: .any).matching(identifier: "source-text").firstMatch
        toggleInput.tap()
        input.tap()
        input.typeText("Private travel note")
        toggleInput.tap()
        app.tabBars.buttons["历史"].tap()
        app.buttons["放回翻译框"].tap()
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertEqual(input.value as? String, "Two tickets, please.")
        toggleInput.tap()
        let drafts = app.buttons["暂存草稿（1）"]
        drafts.tap()
        let discard = app.buttons["丢弃这份暂存草稿"]
        let alert = app.alerts["丢弃这份暂存草稿？"]
        for action in ["取消", "丢弃本份"] {
            discard.tap()
            XCTAssertTrue(alert.waitForExistence(timeout: 5))
            XCTAssertTrue(alert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Private travel note")).firstMatch.exists)
            alert.buttons[action].tap()
        }
        XCTAssertFalse(drafts.exists)
        toggleInput.tap()
        XCTAssertEqual(input.value as? String, "Two tickets, please.")
        toggleInput.tap()
        app.tabBars.buttons["历史"].tap()
        XCTAssertTrue(text(in: app, identifier: "history-translation", content: "请给我两张票。").waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts.matching(identifier: "history-translation").count, 1)
    }

    func testDeletingFilteredHistoryRequiresConfirmationAndLeavesConversationIntact() throws {
        let app = try launchConversation()
        let listen = app.buttons["listen-button"]
        listen.tap()
        assertPreview(in: app, original: "Two tickets", translation: "两张票")
        listen.tap()
        let first = "请给我两张票。"
        XCTAssertTrue(speaker(in: app, for: "中文，\(first)").waitForExistence(timeout: 5))
        let firstStar = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND value == %@", "favorite-", "中文，\(first)")).firstMatch
        app.tabBars.buttons["历史"].tap()
        firstStar.tap()
        app.tabBars.buttons["翻译"].tap()
        waitForLabel("取消收藏", on: firstStar)
        app.buttons["用中文回复"].tap()
        assertPreview(in: app, original: "明天下午", translation: "Tomorrow afternoon")
        listen.tap()
        let other = "Tomorrow at three in the afternoon."
        XCTAssertTrue(speaker(in: app, for: "英语，\(other)").waitForExistence(timeout: 5))
        app.tabBars.buttons["历史"].tap()
        let historyText = text(in: app, identifier: "history-translation", content: first)
        let erase = app.buttons["erase-all-history"]
        erase.tap()
        let eraseAlert = app.alerts["清空全部翻译历史？"]
        XCTAssertTrue(eraseAlert.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "2 条记录，其中 1 条已收藏")).firstMatch.waitForExistence(timeout: 5))
        eraseAlert.buttons["取消"].tap()
        app.buttons["只看收藏"].tap()
        XCTAssertTrue(historyText.waitForExistence(timeout: 5))
        XCTAssertFalse(erase.exists)
        XCTAssertEqual(app.staticTexts.matching(identifier: "history-translation").count, 1)
        let confirm = app.alerts["从历史删除这条记录？"]
        for action in ["取消", "删除本条"] {
            let remove = app.buttons["删除"]
            if !remove.isHittable { app.cells.containing(.staticText, identifier: "history-translation").firstMatch.swipeLeft() }
            remove.tap()
            XCTAssertTrue(confirm.waitForExistence(timeout: 5))
            XCTAssertTrue(confirm.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", first)).firstMatch.exists)
            confirm.buttons[action].tap()
            if action == "取消" { XCTAssertTrue(historyText.exists) }
        }
        XCTAssertTrue(app.staticTexts["还没有收藏"].waitForExistence(timeout: 5))
        app.tabBars.buttons["翻译"].tap()
        XCTAssertTrue(speaker(in: app, for: "中文，\(first)").exists)
        XCTAssertFalse(firstStar.exists)
        XCTAssertEqual(app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "session-only-")).count, 1)
        app.terminate()
        app.launchArguments = ["-mural-ui-conversation", "-mural-ui-reopen"]
        app.launch()
        app.tabBars.buttons["历史"].tap()
        XCTAssertTrue(text(in: app, identifier: "history-translation", content: other).waitForExistence(timeout: 5))
        XCTAssertFalse(historyText.exists)
        XCTAssertEqual(app.staticTexts.matching(identifier: "history-translation").count, 1)
    }

    func testPreviewingLegacyHistoryPreservesBothConflictingTranslationsAcrossRelaunch() throws {
        let app = try launchConversation(arguments: ["-mural-ui-history-recovery"])
        func openPreview() {
            app.tabBars.buttons["历史"].tap()
            let recovery = app.buttons["前往隐私与数据，尝试导出记录"]
            XCTAssertTrue(recovery.waitForExistence(timeout: 5))
            recovery.tap()
            let preview = app.buttons["预览可恢复的翻译历史"]
            app.reveal(preview)
            preview.tap()
            let first = app.staticTexts["recovery-entry-0"]
            let second = app.staticTexts["recovery-entry-1"]
            XCTAssertTrue(first.waitForExistence(timeout: 5))
            XCTAssertTrue(first.label.contains("原文：Platform two\n译文：二号站台"))
            XCTAssertFalse(first.label.contains("已收藏"))
            XCTAssertTrue(second.label.contains("已收藏"))
            XCTAssertTrue(second.label.contains("原文：Last train\n译文：末班车"))
            XCTAssertTrue(app.navigationBars.buttons["另存文本"].isEnabled)
        }
        openPreview()
        app.navigationBars.buttons["关闭"].tap()
        XCTAssertTrue(app.navigationBars["隐私与数据"].waitForExistence(timeout: 5))
        app.terminate()
        app.launchArguments += ["-mural-ui-reopen"]
        app.launch()
        openPreview()
    }

    func testCleaningUnstarredHistoryRequiresConfirmationAndRetainsPhrasebook() throws {
        let app = try launchConversation()
        let listen = app.buttons["listen-button"]
        listen.tap()
        assertPreview(in: app, original: "Two tickets", translation: "两张票")
        listen.tap()
        let star = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "favorite-")).firstMatch
        XCTAssertTrue(star.waitForExistence(timeout: 5))
        star.tap()
        waitForLabel("取消收藏", on: star)
        app.buttons["用中文回复"].tap()
        assertPreview(in: app, original: "明天下午", translation: "Tomorrow afternoon")
        listen.tap()
        XCTAssertTrue(speaker(in: app, for: "英语，Tomorrow at three in the afternoon.").waitForExistence(timeout: 5))
        app.buttons["设置"].tap()
        let privacy = app.buttons["隐私与数据"]
        app.reveal(privacy)
        privacy.tap()
        let cleanup = app.buttons["清理未收藏记录"]
        for (button, title, count) in [("仅导出收藏短语（文本）", "核对收藏短语", 1), ("导出全部翻译历史（文本）", "核对全部翻译历史", 2)] {
            let open = app.buttons[button]
            app.reveal(open)
            open.tap()
            XCTAssertTrue(app.navigationBars[title].waitForExistence(timeout: 5))
            let entries = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "recovery-entry-"))
            XCTAssertEqual(entries.count, count)
            if count == 1 { XCTAssertTrue(entries.firstMatch.label.contains("请给我两张票。")) }
            XCTAssertTrue(app.navigationBars.buttons["另存文本"].isEnabled)
            app.navigationBars.buttons["关闭"].tap()
            XCTAssertTrue(app.navigationBars["隐私与数据"].waitForExistence(timeout: 5))
        }
        let confirm = app.alerts["清理未收藏记录？"]
        for action in ["取消", "删除未收藏记录"] {
            app.reveal(cleanup)
            cleanup.tap()
            XCTAssertTrue(confirm.waitForExistence(timeout: 5))
            XCTAssertTrue(confirm.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "1 条未收藏记录")).firstMatch.exists)
            confirm.buttons[action].tap()
        }
        app.locate(app.staticTexts["已删除 1 条未收藏记录。"])
        app.locate(app.buttons["仅导出收藏短语（文本）"])
        app.terminate()
        app.launchArguments = ["-mural-ui-conversation", "-mural-ui-reopen"]
        app.launch()
        app.tabBars.buttons["历史"].tap()
        XCTAssertTrue(text(in: app, identifier: "history-translation", content: "请给我两张票。").waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts.matching(identifier: "history-translation").count, 1)
    }

    func testInspectingOfflineReplyDirectionDoesNotChangeConversationOrSendDraft() throws {
        let app = try launchConversation()
        app.buttons["toggle-text-input"].tap()
        let input = app.descendants(matching: .any).matching(identifier: "source-text").firstMatch
        input.tap()
        input.typeText("Unsent travel note")
        app.buttons["toggle-text-input"].tap()
        app.buttons["设置"].tap()
        let direction = app.descendants(matching: .any).matching(identifier: "offline-caption-direction").firstMatch
        XCTAssertTrue(direction.waitForExistence(timeout: 5))
        XCTAssertEqual(direction.value as? String, "英语 → 中文")
        let check = app.buttons["offline-speech-check"]
        let result = app.staticTexts["offline-speech-result"]
        waitForLabel("检查离线收音 · 英语", on: check)
        XCTAssertFalse(result.exists)
        check.tap()
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        let replySettings = app.buttons["offline-reply-settings"]
        app.reveal(replySettings)
        replySettings.tap()
        let page = app.navigationBars["对方回复"]
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        XCTAssertEqual(direction.value as? String, "中文 → 英语")
        waitForLabel("检查离线收音 · 中文", on: check)
        XCTAssertFalse(result.exists)
        check.tap()
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        page.buttons.firstMatch.tap()
        XCTAssertTrue(app.buttons["offline-reply-settings"].waitForExistence(timeout: 5))
        XCTAssertEqual(direction.value as? String, "英语 → 中文")
        app.buttons["完成"].tap()
        XCTAssertEqual(app.buttons["source-language"].value as? String, "英语")
        XCTAssertEqual(app.buttons["target-language"].value as? String, "中文")
        app.buttons["resume-current-draft"].tap()
        XCTAssertEqual(input.value as? String, "Unsent travel note")
        app.buttons["toggle-text-input"].tap()
        XCTAssertTrue(app.buttons["listen-button"].waitForExistence(timeout: 5))
        app.tabBars.buttons["历史"].tap()
        XCTAssertTrue(app.staticTexts["还没有翻译记录"].waitForExistence(timeout: 5))
    }

    func testUnreadableHistoryPreferenceIsExplainedOnTheHistoryPageUntilAChoiceIsMade() throws {
        let app = try launchConversation(arguments: ["-mural-ui-history-preference-review"])
        let listen = app.buttons["listen-button"]
        listen.tap()
        assertPreview(in: app, original: "Two tickets", translation: "两张票")
        listen.tap()
        let first = "请给我两张票。"
        XCTAssertTrue(speaker(in: app, for: "中文，\(first)").waitForExistence(timeout: 5))
        let sessionOnly = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "session-only-"))
        XCTAssertTrue(sessionOnly.firstMatch.waitForExistence(timeout: 5))

        app.tabBars.buttons["历史"].tap()
        let review = app.descendants(matching: .any).matching(identifier: "history-preference-review").firstMatch
        XCTAssertTrue(review.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["还没有翻译记录"].exists)
        XCTAssertTrue(app.buttons["保持关闭"].exists)
        app.buttons["重新开启保存"].tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: review)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 5), .completed)
        XCTAssertTrue(app.staticTexts["还没有翻译记录"].exists)

        app.tabBars.buttons["翻译"].tap()
        XCTAssertEqual(sessionOnly.count, 1)
        app.buttons["用中文回复"].tap()
        assertPreview(in: app, original: "明天下午", translation: "Tomorrow afternoon")
        listen.tap()
        let later = "Tomorrow at three in the afternoon."
        XCTAssertTrue(speaker(in: app, for: "英语，\(later)").waitForExistence(timeout: 5))
        XCTAssertEqual(sessionOnly.count, 1)

        app.terminate()
        app.launchArguments = ["-mural-ui-conversation", "-mural-ui-reopen"]
        app.launch()
        app.tabBars.buttons["历史"].tap()
        XCTAssertTrue(text(in: app, identifier: "history-translation", content: later).waitForExistence(timeout: 5))
        XCTAssertFalse(text(in: app, identifier: "history-translation", content: first).exists)
        XCTAssertEqual(app.staticTexts.matching(identifier: "history-translation").count, 1)
        XCTAssertFalse(review.exists)
    }

    func testFavoriteFromPlayingTurnReopensWithoutProviderOrReplacingDraft() throws {
        let app = try launchConversation()
        app.buttons["交换语言"].tap()
        let listen = app.buttons["listen-button"]
        listen.tap()
        assertPreview(in: app, original: "明天下午", translation: "Tomorrow afternoon")
        listen.tap()
        let summary = "英语，Tomorrow at three in the afternoon."
        let spoken = speaker(in: app, for: summary)
        XCTAssertTrue(spoken.waitForExistence(timeout: 5))
        spoken.tap()
        let favorite = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND value == %@", "favorite-", summary)).firstMatch
        waitForLabel("收藏", on: favorite)
        favorite.tap()
        waitForLabel("取消收藏", on: favorite)
        waitForLabel("停止朗读", on: spoken)

        app.terminate()
        app.launchArguments = ["-mural-ui-conversation", "-mural-ui-reopen"]
        app.launch()
        app.buttons["设置"].tap()
        app.buttons["translation-service"].tap()
        app.buttons["自选接口"].tap()
        app.buttons["完成"].tap()
        XCTAssertTrue(app.buttons["设置翻译接口"].waitForExistence(timeout: 5))
        app.buttons["toggle-text-input"].tap()
        let input = app.descendants(matching: .any).matching(identifier: "source-text").firstMatch
        input.tap()
        input.typeText("Unsent draft")
        app.buttons["toggle-text-input"].tap()

        app.tabBars.buttons["历史"].tap()
        app.buttons["只看收藏"].tap()
        let saved = speaker(in: app, for: summary)
        saved.tap()
        waitForLabel("停止朗读", on: saved)
        app.buttons["给对方看本段译文"].tap()
        waitForLabel("Tomorrow at three in the afternoon.", on: app.staticTexts["presented-translation"])
        let original = app.staticTexts["history-original"]
        XCTAssertFalse(original.exists && original.isHittable)
        XCTAssertFalse(app.buttons["presented-reply"].exists)
        XCTAssertFalse(app.buttons["presented-typed-reply"].exists)
        let playback = app.buttons["presented-playback"]
        waitForLabel("Listen", on: playback)
        playback.tap()
        waitForLabel("Stop reading", on: playback)
        let close = app.buttons["presented-close"]
        waitForLabel("Close", on: close)
        close.tap()
        waitForLabel("朗读本段译文", on: saved)
        XCTAssertTrue(app.buttons["显示全部记录"].exists)
        app.buttons["显示全部记录"].tap()
        XCTAssertEqual(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "speak-")).count, 1)
        app.tabBars.buttons["翻译"].tap()
        app.buttons["resume-current-draft"].tap()
        XCTAssertEqual(input.value as? String, "Unsent draft")
        XCTAssertFalse(app.staticTexts["translated-text"].exists)
    }

    func testEnablingHistoryDoesNotExposeAFavoriteActionForAPrivateTurn() throws {
        let app = try launchConversation()
        func setHistory(_ enabled: Bool) {
            app.buttons["设置"].tap()
            let privacy = app.buttons["隐私与数据"]
            app.reveal(privacy)
            privacy.tap()
            let toggle = app.switches["保存翻译历史"]
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            XCTAssertEqual(toggle.value as? String, enabled ? "0" : "1")
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            XCTAssertEqual(toggle.value as? String, enabled ? "1" : "0")
            app.navigationBars["隐私与数据"].buttons.firstMatch.tap()
            app.buttons["完成"].tap()
        }
        setHistory(false)
        let listen = app.buttons["listen-button"]
        listen.tap()
        assertPreview(in: app, original: "Two tickets", translation: "两张票")
        listen.tap()
        let spoken = speaker(in: app, for: "中文，请给我两张票。")
        XCTAssertTrue(spoken.waitForExistence(timeout: 5))
        let favorites = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "favorite-"))
        XCTAssertEqual(favorites.count, 0)
        let sessionOnly = app.staticTexts["session-only-\(spoken.identifier.dropFirst("speak-".count))"]
        XCTAssertTrue(sessionOnly.waitForExistence(timeout: 5))
        app.tabBars.buttons["历史"].tap()
        let reopen = app.buttons["history-empty-privacy"]
        XCTAssertTrue(reopen.waitForExistence(timeout: 5))
        let startWithoutHistory = app.buttons["history-empty-start"]
        XCTAssertTrue(startWithoutHistory.exists)
        XCTAssertTrue(startWithoutHistory.isHittable)
        reopen.tap()
        XCTAssertTrue(app.switches["保存翻译历史"].waitForExistence(timeout: 5))
        app.navigationBars["隐私与数据"].buttons.firstMatch.tap()
        app.tabBars.buttons["翻译"].tap()
        XCTAssertTrue(sessionOnly.waitForExistence(timeout: 5))
        setHistory(true)
        XCTAssertTrue(spoken.waitForExistence(timeout: 5))
        XCTAssertTrue(sessionOnly.exists)
        XCTAssertEqual(favorites.count, 0)
        app.tabBars.buttons["历史"].tap()
        XCTAssertTrue(app.staticTexts["还没有翻译记录"].waitForExistence(timeout: 5))
        let start = app.buttons["history-empty-start"]
        XCTAssertTrue(start.exists)
        XCTAssertFalse(app.buttons["history-empty-privacy"].exists)
        start.tap()
        XCTAssertTrue(spoken.waitForExistence(timeout: 5))
        XCTAssertTrue(sessionOnly.exists)
        XCTAssertTrue(listen.isHittable)
    }

    func testHeadphonesLostOnHistoryPlaybackRequiresAnotherTapOnThatTurn() throws {
        let app = try launchConversation(arguments: ["-mural-ui-headphones-disconnect-on-play"])
        let listen = app.buttons["listen-button"]
        listen.tap()
        assertPreview(in: app, original: "Two tickets", translation: "两张票")
        listen.tap()
        let playback = speaker(in: app, for: "中文，请给我两张票。")
        XCTAssertTrue(playback.waitForExistence(timeout: 5))
        let identifier = playback.identifier
        app.tabBars.buttons["历史"].tap()
        let saved = app.buttons[identifier]
        XCTAssertTrue(saved.waitForExistence(timeout: 5))
        saved.tap()
        let issue = app.descendants(matching: .any).matching(identifier: "playback-issue-\(identifier.dropFirst("speak-".count))").firstMatch
        XCTAssertTrue(issue.waitForExistence(timeout: 5))
        XCTAssertTrue(issue.label.contains("iPhone 扬声器"))
        XCTAssertEqual(saved.label, "朗读本段译文")
        XCTAssertFalse(app.buttons["stop-current-playback"].exists)
        saved.tap()
        waitForLabel("停止朗读", on: saved)
        XCTAssertFalse(issue.exists)
        XCTAssertEqual(app.buttons["stop-current-playback"].value as? String, "中文，请给我两张票。")
        saved.tap()
        waitForLabel("朗读本段译文", on: saved)
        saved.press(forDuration: 1.0)
        app.buttons["慢速朗读本段"].tap()
        waitForLabel("停止朗读", on: saved)
        XCTAssertEqual(app.buttons["stop-current-playback"].value as? String, "慢速，中文，请给我两张票。")
    }

    func testLongFinalOriginalExpandsWithoutMovingFollowOrInterruptingPlayback() throws {
        let app = try launchConversation(arguments: ["-mural-ui-long-original"])
        let listen = app.buttons["listen-button"]
        listen.tap()
        assertPreview(in: app, original: "Two tickets", translation: "两张票")
        listen.tap()

        let disclosure = app.buttons["toggle-original"]
        waitForLabel("展开原文", on: disclosure)
        let translated = "请给我一大一小两张明天的单程票，不带行李。"
        let translation = text(in: app, identifier: "translated-text", content: translated)
        let playback = speaker(in: app, for: "中文，\(translated)")
        XCTAssertTrue(translation.isHittable && playback.isHittable)
        let original = app.staticTexts["original-text"]
        let compactHeight = original.frame.height
        XCTAssertGreaterThan(compactHeight, 0)
        playback.tap()
        waitForLabel("停止朗读", on: playback)
        disclosure.tap()
        waitForLabel("收起原文", on: disclosure)
        waitForLabel("回到最新并继续跟随字幕", on: app.buttons["follow-captions"])
        XCTAssertTrue(original.label.hasSuffix("No bags."))
        XCTAssertGreaterThan(original.frame.height, compactHeight + 10)
        XCTAssertEqual(playback.label, "停止朗读")
        disclosure.tap()
        waitForLabel("展开原文", on: disclosure)
        XCTAssertEqual(original.frame.height, compactHeight, accuracy: 1)
        XCTAssertEqual(playback.label, "停止朗读")
        XCTAssertEqual(app.buttons["follow-captions"].label, "回到最新并继续跟随字幕")
    }

    func testLongHistoryRecordStaysCompactUntilExpandedOnRequest() throws {
        let app = try launchConversation(arguments: ["-mural-ui-long-original"])
        let listen = app.buttons["listen-button"]
        listen.tap()
        assertPreview(in: app, original: "Two tickets", translation: "两张票")
        listen.tap()
        let translated = "请给我一大一小两张明天的单程票，不带行李。"
        XCTAssertTrue(speaker(in: app, for: "中文，\(translated)").waitForExistence(timeout: 5))

        app.tabBars.buttons["历史"].tap()
        XCTAssertTrue(text(in: app, identifier: "history-translation", content: translated).waitForExistence(timeout: 5))
        let disclosure = app.buttons["toggle-history-text"]
        waitForLabel("展开全文", on: disclosure)
        let original = app.staticTexts["history-original"]
        let compactHeight = original.frame.height
        XCTAssertGreaterThan(compactHeight, 0)
        disclosure.tap()
        waitForLabel("收起全文", on: disclosure)
        XCTAssertTrue(original.label.hasSuffix("No bags."))
        XCTAssertGreaterThan(original.frame.height, compactHeight + 10)
        XCTAssertEqual(app.staticTexts.matching(identifier: "history-translation").count, 1)
        XCTAssertEqual(app.staticTexts.matching(identifier: "history-original").count, 1)
        disclosure.tap()
        waitForLabel("展开全文", on: disclosure)
        XCTAssertEqual(original.frame.height, compactHeight, accuracy: 1)
    }

    func testHistoryRowMenuCopiesWithConfirmationAndDeletesOnlyAfterAsking() throws {
        let app = try launchConversation()
        let listen = app.buttons["listen-button"]
        listen.tap()
        assertPreview(in: app, original: "Two tickets", translation: "两张票")
        listen.tap()
        let translated = "请给我两张票。"
        XCTAssertTrue(speaker(in: app, for: "中文，\(translated)").waitForExistence(timeout: 5))

        app.tabBars.buttons["历史"].tap()
        let row = text(in: app, identifier: "history-translation", content: translated)
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        let more = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@ AND value == %@", "history-more-", "中文，\(translated)")).firstMatch
        let copied = app.descendants(matching: .any).matching(identifier: "history-copied").firstMatch
        XCTAssertEqual(more.label, "更多本条操作")
        XCTAssertFalse(copied.exists)
        more.tap()
        XCTAssertTrue(app.buttons["分享本段译文"].waitForExistence(timeout: 5))
        app.buttons["复制本段译文"].tap()
        waitForLabel("已复制到本机剪贴板，请在 10 分钟内粘贴。", on: copied)
        XCTAssertTrue(row.exists)

        app.tabBars.buttons["翻译"].tap()
        XCTAssertTrue(speaker(in: app, for: "中文，\(translated)").waitForExistence(timeout: 5))
        XCTAssertFalse(app.staticTexts["已复制到本机剪贴板，请在 10 分钟内粘贴。"].exists)
        app.tabBars.buttons["历史"].tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertFalse(copied.exists)

        let confirm = app.alerts["从历史删除这条记录？"]
        for action in ["取消", "删除本条"] {
            more.tap()
            let remove = app.buttons["删除本条"]
            XCTAssertTrue(remove.waitForExistence(timeout: 5))
            remove.tap()
            XCTAssertTrue(confirm.waitForExistence(timeout: 5))
            confirm.buttons[action].tap()
            if action == "取消" { XCTAssertTrue(row.exists) }
        }
        XCTAssertTrue(app.staticTexts["还没有翻译记录"].waitForExistence(timeout: 5))
        XCTAssertFalse(copied.exists)
    }

    func testStartingANewTurnRevealsLiveCaptionsWithoutInterruptingReviewOnStopOrReplay() throws {
        let app = try launchConversation()
        let listen = app.buttons["listen-button"]
        let follow = app.buttons["follow-captions"]
        let timeline = app.scrollViews["conversation-scroll"]
        let draft = app.staticTexts["draft-translation"]
        var firstSpeakerID = ""
        for index in 0..<7 {
            waitForLabel("说话 · 英语", on: listen)
            listen.tap()
            XCTAssertTrue(draft.waitForExistence(timeout: 5))
            listen.tap()
            waitForLabel("说话 · 英语", on: listen)
            if index == 0 { firstSpeakerID = speaker(in: app, for: "中文，请给我两张票。").identifier }
        }

        let oldest = app.buttons[firstSpeakerID]
        for _ in 0..<7 {
            timeline.swipeDown()
            if oldest.exists && oldest.isHittable { break }
        }
        waitForLabel("回到最新并继续跟随字幕", on: follow)
        XCTAssertTrue(oldest.isHittable)
        oldest.tap()
        waitForLabel("停止朗读", on: oldest)
        XCTAssertEqual(follow.label, "回到最新并继续跟随字幕")

        let pinnedStop = app.buttons["stop-current-playback"]
        for _ in 0..<7 {
            timeline.swipeUp()
            if !oldest.exists || !oldest.isHittable { break }
        }
        XCTAssertFalse(oldest.exists && oldest.isHittable)
        XCTAssertTrue(pinnedStop.isHittable)
        XCTAssertEqual(pinnedStop.value as? String, "中文，请给我两张票。")
        pinnedStop.tap()
        XCTAssertFalse(pinnedStop.exists)
        XCTAssertEqual(follow.label, "回到最新并继续跟随字幕")
        for _ in 0..<7 {
            timeline.swipeDown()
            if oldest.exists && oldest.isHittable { break }
        }
        waitForLabel("朗读本段译文", on: oldest)
        oldest.tap()

        listen.tap()
        assertPreview(in: app, original: "Two tickets", translation: "两张票")
        waitForLabel("暂停跟随最新字幕", on: follow)
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: draft)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 5), .completed)
        XCTAssertGreaterThanOrEqual(draft.frame.minY, timeline.frame.minY - 1)
        XCTAssertLessThanOrEqual(draft.frame.maxY, timeline.frame.maxY + 1)

        follow.tap()
        listen.tap()
        waitForLabel("说话 · 英语", on: listen)
        XCTAssertEqual(follow.label, "回到最新并继续跟随字幕")

        app.buttons["toggle-text-input"].tap()
        let input = app.descendants(matching: .any).matching(identifier: "source-text").firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        input.tap()
        input.typeText("Two tickets, please.")
        app.buttons["keyboard-translate-button"].tap()
        waitForLabel("说话 · 英语", on: listen)
        waitForLabel("暂停跟随最新字幕", on: follow)
    }

    func testPresentedKeyboardReplyUsesReadersLanguageAndOnlyTranslatesOnSubmit() throws {
        let app = try launchConversation(arguments: ["-mural-ui-unavailable-english-mic"])
        app.buttons["交换语言"].tap()
        let listen = app.buttons["listen-button"]
        listen.tap()
        assertPreview(in: app, original: "明天下午", translation: "Tomorrow afternoon")
        listen.tap()
        let original = speaker(in: app, for: "英语，Tomorrow at three in the afternoon.")
        XCTAssertTrue(original.waitForExistence(timeout: 5))
        app.buttons["给对方看本段译文"].tap()
        let type = app.buttons["presented-typed-reply"]
        waitForLabel("Type a reply", on: type)
        app.buttons["presented-playback"].tap()
        type.tap()
        let input = app.descendants(matching: .any).matching(identifier: "source-text").firstMatch
        let translate = app.buttons["translate-button"]
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        waitForLabel("Translate", on: translate)
        XCTAssertFalse(translate.isEnabled)
        XCTAssertFalse(app.buttons["stop-current-playback"].exists)
        XCTAssertFalse(app.buttons["再用英语说一次"].exists)
        input.tap()
        input.typeText("Two tickets, please.")
        let reply = speaker(in: app, for: "中文，请给我两张票。")
        XCTAssertFalse(reply.exists)
        let submit = app.buttons["keyboard-translate-button"]
        waitForLabel("Translate", on: submit)
        submit.tap()
        XCTAssertTrue(reply.waitForExistence(timeout: 5))
        XCTAssertFalse(input.exists)
        reply.tap()
        waitForLabel("停止朗读", on: reply)
        app.buttons["toggle-text-input"].tap()
        waitForLabel("翻译", on: translate)
    }

    func testTypingAReverseReplyKeepsPlayingOriginalAndAddsASeparatePlayableTurn() throws {
        let app = try launchConversation()
        app.buttons["交换语言"].tap()
        let listen = app.buttons["listen-button"]
        waitForLabel("说话 · 中文", on: listen)
        listen.tap()
        assertPreview(in: app, original: "明天下午", translation: "Tomorrow afternoon")
        listen.tap()
        let original = speaker(in: app, for: "英语，Tomorrow at three in the afternoon.")
        XCTAssertTrue(original.waitForExistence(timeout: 5))
        original.tap()
        app.buttons["更多本段操作"].tap()
        app.buttons["慢速朗读本段"].tap()
        let pinnedStop = app.buttons["stop-current-playback"]
        XCTAssertEqual(pinnedStop.value as? String, "慢速，英语，Tomorrow at three in the afternoon.")
        app.buttons["更多本段操作"].tap()
        app.buttons["用英语打字回复"].tap()
        let input = app.descendants(matching: .any).matching(identifier: "source-text").firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["translate-button"].isEnabled)
        input.tap()
        let paste = app.descendants(matching: .any).matching(identifier: "paste-text-button").firstMatch
        waitForLabel("Paste text", on: paste)
        input.typeText("First try")
        waitForLabel("Copy entered text", on: app.buttons["copy-current-input"])
        let clear = app.buttons["clear-current-input"]
        waitForLabel("Clear text", on: clear)
        clear.tap()
        let confirmation = app.alerts["Clear the text you entered?"]
        confirmation.buttons["Keep editing"].tap()
        XCTAssertEqual(input.value as? String, "First try")
        clear.tap()
        confirmation.buttons["Clear text"].tap()
        XCTAssertFalse(app.buttons["translate-button"].isEnabled)
        XCTAssertEqual(pinnedStop.value as? String, "慢速，英语，Tomorrow at three in the afternoon.")
        input.tap()
        input.typeText("Two tickets, please.")
        app.buttons["keyboard-translate-button"].tap()
        let reply = speaker(in: app, for: "中文，请给我两张票。")
        XCTAssertTrue(reply.waitForExistence(timeout: 5))
        waitForLabel("停止朗读", on: original)
        reply.tap()
        waitForLabel("停止朗读", on: reply)
        waitForLabel("朗读本段译文", on: original)
        XCTAssertEqual(pinnedStop.value as? String, "中文，请给我两张票。")
    }

    func testUnavailableReplyMicrophoneOffersTypingInTheCardsDirectionWithoutSettings() throws {
        let app = try launchConversation(arguments: ["-mural-ui-unavailable-english-mic"])
        app.buttons["交换语言"].tap()
        let listen = app.buttons["listen-button"]
        waitForLabel("说话 · 中文", on: listen)
        listen.tap()
        assertPreview(in: app, original: "明天下午", translation: "Tomorrow afternoon")
        listen.tap()
        let reply = app.buttons["用英语回复"]
        XCTAssertTrue(reply.waitForExistence(timeout: 5))
        reply.tap()
        let fallback = app.buttons["用英语打字回复"]
        XCTAssertTrue(fallback.waitForExistence(timeout: 5))
        XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "打开系统设置")).firstMatch.exists)
        XCTAssertEqual(listen.label, "说话 · 中文")
        let retry = app.buttons["再用英语说一次"]
        XCTAssertTrue(retry.exists)
        retry.tap()
        XCTAssertTrue(fallback.waitForExistence(timeout: 5))
        XCTAssertEqual(listen.label, "说话 · 中文")
        let speakers = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "speak-"))
        XCTAssertEqual(speakers.count, 1)
        fallback.tap()
        let input = app.descendants(matching: .any).matching(identifier: "source-text").firstMatch
        XCTAssertTrue(input.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["translate-button"].isEnabled)
        input.tap()
        input.typeText("Two tickets, please.")
        app.buttons["keyboard-translate-button"].tap()
        let translatedReply = speaker(in: app, for: "中文，请给我两张票。")
        XCTAssertTrue(translatedReply.waitForExistence(timeout: 5))
        XCTAssertEqual(speakers.count, 2)
        translatedReply.tap()
        waitForLabel("停止朗读", on: translatedReply)
    }

    func testLeavingWhileListeningNeverSavesOrSpeaksThePreview() throws {
        let app = try launchConversation()
        let listen = app.buttons["listen-button"]
        XCTAssertTrue(listen.waitForExistence(timeout: 5))
        listen.tap()
        assertPreview(in: app, original: "Two tickets", translation: "两张票")
        app.tabBars.buttons["历史"].tap()
        XCTAssertTrue(app.buttons["只看收藏"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["erase-all-history"].exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "speak-")).firstMatch.exists)
        app.tabBars.buttons["翻译"].tap()
        XCTAssertTrue(app.buttons["resume-current-draft"].waitForExistence(timeout: 5))
        XCTAssertEqual(listen.label, "说话 · 英语")
        XCTAssertTrue(app.staticTexts["Two tickets"].exists)
        XCTAssertFalse(app.staticTexts["draft-translation"].exists)
        XCTAssertFalse(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "speak-")).firstMatch.exists)
    }
}
#endif
