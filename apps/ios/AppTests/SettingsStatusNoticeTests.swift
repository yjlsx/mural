import UIKit
import XCTest
import MuralCore
@testable import Mural

final class SettingsStatusNoticeTests: XCTestCase {
    func testConnectionTestResultsCarryTheTextShownInSettingsAndAMatchingHaptic() {
        XCTAssertNil(ConnectionTestState.idle.notice)
        XCTAssertNil(ConnectionTestState.testing.notice)

        let passed = ConnectionTestState.succeeded.notice
        XCTAssertEqual(passed, SettingsStatusNotice.success("测试成功，接口已返回测试译文。没有发送本段原文。"))
        XCTAssertEqual(passed?.haptic, .success)

        let failed = ConnectionTestState.failed("请检查 API Key。").notice
        XCTAssertEqual(failed, SettingsStatusNotice.failure("连接测试失败：请检查 API Key。"))
        XCTAssertEqual(failed?.haptic, .error)

        let stopped = ConnectionTestState.cancelled.notice
        XCTAssertEqual(stopped, SettingsStatusNotice(text: "已停止等待测试结果。服务商可能已收到测试短句；未发送会话原文。"))
        XCTAssertEqual(stopped?.kind, .neutral)
        XCTAssertNil(stopped?.haptic)
    }

    func testModelListAnnouncementMatchesWhatSettingsShowsIncludingBehindTheKeychainWarning() {
        for state in [ModelCatalogState.idle, .loading] {
            XCTAssertNil(state.notice(keychainUnavailable: false))
            XCTAssertNil(state.announcement(keychainUnavailable: false))
        }

        let loaded = ModelCatalogState.loaded(["alpha", "beta"])
        XCTAssertNil(loaded.notice(keychainUnavailable: false))
        XCTAssertEqual(loaded.announcement(keychainUnavailable: false), SettingsStatusNotice.success("已获取 2 个模型，可以在「选择模型」里挑选。"))

        let stopped = SettingsStatusNotice(text: "已停止等待模型列表。可以手动填写模型名称，或再次获取。")
        XCTAssertEqual(ModelCatalogState.cancelled.notice(keychainUnavailable: false), stopped)
        XCTAssertEqual(ModelCatalogState.cancelled.announcement(keychainUnavailable: false), stopped)

        let failed = ModelCatalogState.failed("该接口没有列出可用模型。")
        let shown = SettingsStatusNotice.failure("该接口没有列出可用模型。 也可以手动填写模型名称。")
        XCTAssertEqual(failed.notice(keychainUnavailable: false), shown)
        XCTAssertEqual(failed.announcement(keychainUnavailable: false), shown)

        let keychain = TranslationKeychain.KeychainError.unavailable.localizedDescription
        let locked = ModelCatalogState.failed(keychain)
        XCTAssertNil(locked.notice(keychainUnavailable: true))
        XCTAssertEqual(locked.announcement(keychainUnavailable: true), SettingsStatusNotice.failure(keychain))
    }

    func testVersionRowIncludesTheBuildNumberTestersAreAskedToRecord() {
        XCTAssertEqual(AppVersionText.describe(version: "1.2.0", build: "2"), "1.2.0（构建 2）")
        XCTAssertEqual(AppVersionText.describe(version: " 1.2.0 ", build: " 2.10 \n"), "1.2.0（构建 2.10）")
        XCTAssertEqual(AppVersionText.describe(version: "1.2.0", build: nil), "1.2.0")
        XCTAssertEqual(AppVersionText.describe(version: "1.2.0", build: " "), "1.2.0")
        XCTAssertEqual(AppVersionText.describe(version: nil, build: "2"), "构建 2")
        XCTAssertEqual(AppVersionText.describe(version: nil, build: nil), "—")
    }

    func testBundledHelpTopicsAreDistinctAndQuoteTheLimitsTheAppEnforces() {
        let topics = HelpTopic.all
        XCTAssertGreaterThanOrEqual(topics.count, 6)
        XCTAssertEqual(Set(topics.map(\.id)).count, topics.count)
        XCTAssertEqual(Set(topics.map(\.title)).count, topics.count)
        for topic in topics {
            XCTAssertGreaterThanOrEqual(topic.points.count, 2, topic.id)
            XCTAssertEqual(Set(topic.points).count, topic.points.count, topic.id)
            XCTAssertNotNil(UIImage(systemName: topic.symbol), topic.symbol)
        }
        let text = topics.flatMap(\.points).joined(separator: "\n")
        XCTAssertTrue(text.contains("最多 \(TranslationHistoryFile.limit) 条"))
        XCTAssertTrue(text.contains("超过 \(TranslationConfiguration.maximumInputCharacters.formatted()) 字"))
        XCTAssertFalse(text.contains("\\("))
    }
}
