import UIKit
import XCTest
@testable import Mural

@MainActor
final class AppSwitcherPrivacyTests: XCTestCase {
    func testBackgroundCoverSurvivesCancelledForegroundReturnUntilActivationAndPreservesPresentedDraft() throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.frame = scene.coordinateSpace.bounds
        let root = UIViewController()
        window.rootViewController = root
        root.loadViewIfNeeded()
        window.isHidden = false
        window.layoutIfNeeded()
        defer { window.isHidden = true }

        let sheet = UIViewController()
        sheet.modalPresentationStyle = .fullScreen
        let draft = UITextField()
        draft.text = "尚未发送的测试草稿"
        sheet.view.addSubview(draft)
        root.present(sheet, animated: false)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        window.layoutIfNeeded()
        XCTAssertTrue(draft.window === window)

        let notifications = NotificationCenter()
        let privacy = AppSwitcherPrivacy(notifications: notifications)
        defer { withExtendedLifetime(privacy) {} }
        defer { notifications.post(name: UIScene.didActivateNotification, object: scene) }
        let keyWindow = scene.keyWindow
        func covers() -> [UIView] { window.subviews.filter { $0.accessibilityIdentifier == "app-switcher-cover" } }

        notifications.post(name: UIScene.willDeactivateNotification, object: scene)
        notifications.post(name: UIScene.didEnterBackgroundNotification, object: NSObject())
        XCTAssertTrue(covers().isEmpty)
        notifications.post(name: UIScene.didEnterBackgroundNotification, object: scene)
        let cover = try XCTUnwrap(covers().first as? UILabel)
        XCTAssertTrue(window.subviews.last === cover)
        XCTAssertEqual(cover.frame, window.bounds)
        XCTAssertTrue(cover.isOpaque)
        XCTAssertTrue(cover.isAccessibilityElement)
        XCTAssertTrue(cover.accessibilityViewIsModal)
        XCTAssertTrue(window.hitTest(CGPoint(x: window.bounds.midX, y: window.bounds.midY), with: nil) === cover)
        XCTAssertEqual(cover.text, "Mural 翻译")
        XCTAssertTrue(scene.keyWindow === keyWindow)

        notifications.post(name: UIScene.willEnterForegroundNotification, object: scene)
        XCTAssertTrue(window.subviews.last === cover)
        notifications.post(name: UIScene.didEnterBackgroundNotification, object: scene)
        XCTAssertEqual(covers().count, 1)
        XCTAssertTrue(window.subviews.last === cover)
        notifications.post(name: UIScene.willEnterForegroundNotification, object: scene)
        notifications.post(name: UIScene.didActivateNotification, object: NSObject())
        XCTAssertTrue(window.subviews.last === cover)
        notifications.post(name: UIScene.didActivateNotification, object: scene)
        XCTAssertTrue(covers().isEmpty)
        XCTAssertTrue(root.presentedViewController === sheet)
        XCTAssertTrue(draft.window === window)
        XCTAssertEqual(draft.text, "尚未发送的测试草稿")

        notifications.post(name: UIScene.didEnterBackgroundNotification, object: scene)
        notifications.post(name: UIScene.didDisconnectNotification, object: scene)
        XCTAssertTrue(covers().isEmpty)
    }
}
