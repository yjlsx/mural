import SwiftUI
import UIKit
import XCTest
@testable import Mural

@MainActor
final class CaptionTimelineTests: XCTestCase {
    func testShortDraftFitsAndLongSourceCannotPushTranslationOutOfViewport() async throws {
        let state = TimelineFixtureState()
        let window = try host(state)
        defer { window.isHidden = true }
        await waitForLayout("短段的原文和译文都可见") {
            state.translationFrame.height > 0 && state.translationFrame.minY >= 0 && state.sourceFrame.height > 0 &&
                state.sourceFrame.maxY <= state.viewportHeight && state.sourceFrame.maxY > state.viewportHeight - 32
        }

        state.source = String(repeating: "Another line of source text.\n", count: 45)
        await waitForLayout("长原文不挤走短译文") {
            state.sourceFrame.height > state.viewportHeight && state.translationFrame.minY >= 0 &&
                state.translationFrame.maxY < state.viewportHeight && state.sourceFrame.minY < state.viewportHeight
        }
        state.translation = String(repeating: "译文还在继续。\n", count: 35)
        await waitForLayout("超长译文的最新一行和原文开头可见") {
            state.translationFrame.height > state.viewportHeight && state.translationFrame.maxY > 0 && state.sourceFrame.minY < state.viewportHeight
                && state.translationFrame.maxY < state.viewportHeight
        }
        state.viewportHeight = 120
        await waitForLayout("屏幕可用高度缩小时仍跟随译文") {
            state.translationFrame.maxY > 0 && state.translationFrame.maxY < state.viewportHeight
        }

        state.translation = ""
        await waitForLayout("撤下不匹配的译文后改为跟随最新原文") {
            state.sourceFrame.maxY <= state.viewportHeight && state.sourceFrame.maxY > state.viewportHeight - 32
        }
    }

    func testPauseAllowsReadingOlderLinesAndResumeFindsCurrentTranslation() async throws {
        let state = TimelineFixtureState()
        state.source = String(repeating: "Original.\n", count: 40)
        let window = try host(state)
        defer { window.isHidden = true }
        await waitForLayout("已定位到临时译文") {
            state.sourceFrame.height > state.viewportHeight && state.translationFrame.minY >= 0 && state.translationFrame.maxY > 0 && state.translationFrame.maxY < state.viewportHeight
        }
        state.followsNewest = false
        let originalTop = state.translationFrame.minY
        state.translation += String(repeating: "新增一行译文。\n", count: 45)
        await waitForLayout("暂停时增长的译文不抢占阅读位置") {
            state.translationFrame.maxY > state.viewportHeight * 2 && abs(state.translationFrame.minY - originalTop) < 2
        }
        state.followsNewest = true
        await waitForLayout("恢复跟随后换到译文末行，而不是长原文末尾") {
            state.translationFrame.maxY > 0 && state.translationFrame.maxY < state.viewportHeight && state.sourceFrame.maxY > state.viewportHeight
        }
    }

    private func host(_ state: TimelineFixtureState) throws -> UIWindow {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: TimelineFixture(state: state))
        window.isHidden = false
        window.layoutIfNeeded()
        return window
    }

    private func waitForLayout(_ message: String, file: StaticString = #filePath, line: UInt = #line, until ready: () -> Bool) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while !ready() && clock.now < deadline { try? await Task.sleep(for: .milliseconds(16)) }
        XCTAssertTrue(ready(), message, file: file, line: line)
    }
}

@MainActor
private final class TimelineFixtureState: ObservableObject {
    @Published var followsNewest = true
    @Published var viewportHeight: CGFloat = 220
    @Published var translation = "明晚五点见。"
    @Published var source = "See you at five tomorrow."
    var translationFrame: CGRect = .zero
    var sourceFrame: CGRect = .zero
}

private struct TimelineFixture: View {
    @ObservedObject var state: TimelineFixtureState

    var body: some View {
        CaptionTimeline(followsNewest: $state.followsNewest, hasActivity: true) { _ in
            Color.clear.frame(height: 600)
            if !state.translation.isEmpty {
                TimelineTranslation { Text(verbatim: state.translation).font(.title3) }
                    .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("viewport")) } action: { state.translationFrame = $0 }
            }
            Text(verbatim: state.source)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named("viewport")) } action: { state.sourceFrame = $0 }
        }
        .frame(width: 260, height: state.viewportHeight)
        .coordinateSpace(name: "viewport")
    }
}
