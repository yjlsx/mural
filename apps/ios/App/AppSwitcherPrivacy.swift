import UIKit

@MainActor
final class AppSwitcherPrivacy: NSObject {
    init(notifications: NotificationCenter = .default) {
        super.init()
        notifications.addObserver(self, selector: #selector(coverScene), name: UIScene.didEnterBackgroundNotification, object: nil)
        for name in [UIScene.didActivateNotification, UIScene.didDisconnectNotification] {
            notifications.addObserver(self, selector: #selector(uncoverScene), name: name, object: nil)
        }
    }

    @objc private func coverScene(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene else { return }
        for window in scene.windows where window.windowLevel == .normal && !window.isHidden && window.rootViewController != nil {
            let cover = window.subviews.compactMap { $0 as? PreviewCover }.first ?? PreviewCover(frame: window.bounds)
            cover.frame = window.bounds
            window.addSubview(cover)
        }
    }

    @objc private func uncoverScene(_ notification: Notification) {
        guard let scene = notification.object as? UIWindowScene else { return }
        for window in scene.windows {
            window.subviews.compactMap { $0 as? PreviewCover }.forEach { $0.removeFromSuperview() }
        }
    }

    private final class PreviewCover: UILabel {
        override init(frame: CGRect) {
            super.init(frame: frame)
            autoresizingMask = [.flexibleWidth, .flexibleHeight]
            backgroundColor = UIColor(named: "LaunchBackground") ?? .systemBackground
            textColor = .label
            isOpaque = true
            isUserInteractionEnabled = true
            isAccessibilityElement = true
            accessibilityViewIsModal = true
            text = "Mural 翻译"
            textAlignment = .center
            font = .preferredFont(forTextStyle: .headline)
            adjustsFontForContentSizeCategory = true
            accessibilityIdentifier = "app-switcher-cover"
        }

        required init?(coder: NSCoder) { return nil }
    }
}
