import SwiftUI
import UIKit
import XCTest
import MuralCore
@testable import Mural

@MainActor
final class ConversationDisplayTests: XCTestCase {
    func testPresentedPlaybackMessagesKeepDeviceDetailsOnTheOperatorScreen() {
        let reasons: [TurnPlaybackIssue.Reason] = [.checkOutput, .interrupted, .missingVoice, .unavailable]
        let issues = reasons.map { TurnPlaybackIssue(turnID: UUID(), reason: $0, message: "设备详情：iPhone 扬声器") }
        for issue in issues {
            XCTAssertEqual(issue.message(for: nil), issue.message)
            XCTAssertEqual(issue.message(for: .zh), issue.message)
        }
        for language in ConversationLanguage.allCases where language != .zh {
            let messages = issues.map { $0.message(for: language) }
            XCTAssertEqual(Set(messages).count, reasons.count, language.title)
            XCTAssertTrue(messages.allSatisfy { !$0.isEmpty && !$0.contains("设备详情") }, language.title)
        }
    }

    func testPresentedArabicTranslationExposesOneMultilineLabelInItsOwnLanguage() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let phrase = "٣ تذاكر من فضلك.\nهل يغادر القطار الساعة العاشرة؟"
        let reader = UIHostingController(rootView: ScrollView {
            PresentedTranslationText(text: phrase, language: .ar, fontSize: 54).frame(width: 180)
        })
        let window = UIWindow(windowScene: scene)
        window.rootViewController = reader
        window.isHidden = false
        defer { window.isHidden = true }
        window.layoutIfNeeded()
        reader.view.layoutIfNeeded()

        func labels(in view: UIView) -> [UILabel] {
            if let label = view as? UILabel, label.accessibilityIdentifier == "presented-translation" { return [label] }
            return view.subviews.flatMap { labels(in: $0) }
        }
        let found = labels(in: reader.view)
        XCTAssertEqual(found.count, 1)
        let label = try XCTUnwrap(found.first)
        XCTAssertTrue(label.isAccessibilityElement)
        XCTAssertEqual(label.accessibilityLabel, phrase)
        XCTAssertEqual(label.accessibilityLanguage, "ar-SA")
        XCTAssertEqual(label.textAlignment, .right)
        XCTAssertEqual(label.bounds.width, 180, accuracy: 1)
        XCTAssertGreaterThan(label.bounds.height, label.font.lineHeight * 2)
        XCTAssertGreaterThanOrEqual(label.bounds.height + 1, label.sizeThatFits(CGSize(width: 180, height: CGFloat.greatestFiniteMagnitude)).height)
    }

    func testOnlyLiveSpeechNeedsTheCaptionDisplay() {
        for phase in [SpeechInputPhase.idle, .requestingPermission, .starting, .awaitingAudio] {
            XCTAssertFalse(phase.needsCaptionDisplay)
        }
        XCTAssertTrue(SpeechInputPhase.listening.needsCaptionDisplay)
        XCTAssertTrue(SpeechInputPhase.finishing.needsCaptionDisplay)
    }

    func testOverlappingSurfacesAndRepeatedCallbacksOnlyWriteAtTheBoundaries() {
        let timer = TestIdleTimer()
        let display = ConversationDisplay(timer: timer)
        display.set(.captions, active: true)
        display.set(.captions, active: true)
        display.set(.presentedTurn, active: true)
        display.set(.captions, active: false)
        display.set(.captions, active: false)
        XCTAssertEqual(timer.writes, [true])
        display.set(.presentedTurn, active: false)
        display.set(.presentedTurn, active: false)
        XCTAssertEqual(timer.writes, [true, false])
    }

    func testDoesNotUndoAnAlreadyDisabledTimer() {
        let timer = TestIdleTimer(disabled: true)
        let display = ConversationDisplay(timer: timer)
        display.set(.presentedTurn, active: true)
        display.set(.presentedTurn, active: false)
        XCTAssertTrue(timer.isIdleTimerDisabled)
        XCTAssertEqual(timer.writes, [])
    }

    func testFullScreenPresentationFollowsSceneAndDismissal() async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let timer = TestIdleTimer()
        let state = DisplayFixtureState()
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: DisplayFixture(state: state, display: ConversationDisplay(timer: timer)))
        window.isHidden = false
        window.layoutIfNeeded()
        defer { window.isHidden = true }

        state.presented = true
        await waitForTimer(timer, disabled: true)
        state.phase = .inactive
        await waitForTimer(timer, disabled: false)
        state.phase = .active
        await waitForTimer(timer, disabled: true)
        state.phase = .background
        await waitForTimer(timer, disabled: false)
        state.phase = .active
        await waitForTimer(timer, disabled: true)
        state.presented = false
        await waitForTimer(timer, disabled: false)
    }

    private func waitForTimer(_ timer: TestIdleTimer, disabled: Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(3))
        while timer.isIdleTimerDisabled != disabled && clock.now < deadline { try? await Task.sleep(for: .milliseconds(16)) }
        XCTAssertEqual(timer.isIdleTimerDisabled, disabled, file: file, line: line)
    }
}

@MainActor
private final class TestIdleTimer: ConversationIdleTimer {
    private(set) var writes: [Bool] = []
    var isIdleTimerDisabled: Bool { didSet { writes.append(isIdleTimerDisabled) } }
    init(disabled: Bool = false) { isIdleTimerDisabled = disabled }
}

@MainActor
private final class DisplayFixtureState: ObservableObject {
    @Published var presented = false
    @Published var phase = ScenePhase.active
}

private struct DisplayFixture: View {
    @ObservedObject var state: DisplayFixtureState
    let display: ConversationDisplay

    var body: some View {
        Text("会话")
            .modifier(ConversationDisplayScope(display: display, surface: .captions, enabled: false))
            .fullScreenCover(isPresented: $state.presented) {
                Text("译文").modifier(ConversationDisplayScope(display: display, surface: .presentedTurn, enabled: true))
            }
            .environment(\.scenePhase, state.phase)
    }
}
