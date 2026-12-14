import SwiftUI
import UIKit

/// Resolves a valid, active, non-transitioning UIViewController across SwiftUI
/// sheets, fullScreenCovers, NavigationStacks, and multi-scene iPad windows.
@MainActor
enum TopViewControllerResolver {
    enum Resolution {
        case ready(UIViewController)
        case unavailable(reason: String)
    }

    /// Finds the active foreground UIWindowScene.
    static func activeWindowScene() -> UIWindowScene? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.first { $0.activationState == .foregroundActive }
            ?? scenes.first { $0.activationState == .foregroundInactive }
    }

    /// Returns the primary normal-level key window for the active scene.
    static func activeAppWindow() -> UIWindow? {
        guard let scene = activeWindowScene() else { return nil }
        let normalWindows = scene.windows.filter { !$0.isHidden && $0.windowLevel == .normal }
        return normalWindows.first(where: \.isKeyWindow)
            ?? normalWindows.last
            ?? scene.windows.first(where: { !$0.isHidden && $0.isKeyWindow })
    }

    /// Walks the modal presentation chain to the top-most live view controller,
    /// stopping before any controller currently being dismissed.
    static func topMostViewController(in window: UIWindow? = nil) -> UIViewController? {
        guard let root = (window ?? activeAppWindow())?.rootViewController else { return nil }
        var current = root
        while let presented = current.presentedViewController, !presented.isBeingDismissed {
            current = presented
        }
        return current
    }

    /// Waits briefly (up to `maxWait`) if SwiftUI or UIKit is mid-transition so
    /// presenting a Rewarded Ad over a sheet never fails due to a transient animation race.
    static func resolveForPresentation(maxWait: TimeInterval = 0.8) async -> Resolution {
        let deadline = Date().addingTimeInterval(maxWait)
        var lastReason = "no_presentable_vc"

        while true {
            guard UIApplication.shared.applicationState == .active else {
                return .unavailable(reason: "app_not_active")
            }
            guard let scene = activeWindowScene(), scene.activationState == .foregroundActive else {
                lastReason = "no_foreground_scene"
                if Date() >= deadline { return .unavailable(reason: lastReason) }
                try? await Task.sleep(for: .milliseconds(50))
                continue
            }
            guard let window = activeAppWindow(), let root = window.rootViewController else {
                lastReason = "no_key_window"
                if Date() >= deadline { return .unavailable(reason: lastReason) }
                try? await Task.sleep(for: .milliseconds(50))
                continue
            }

            var current = root
            var sawDismissingChild = false
            while let presented = current.presentedViewController {
                if presented.isBeingDismissed {
                    sawDismissingChild = true
                    break
                }
                current = presented
            }

            if sawDismissingChild || current.isBeingPresented || current.isBeingDismissed || current.transitionCoordinator != nil {
                lastReason = "vc_transitioning"
            } else if current is UIAlertController {
                lastReason = "alert_presenting"
            } else if isProtectedSystemController(current) {
                lastReason = "system_modal_active"
            } else if current.viewIfLoaded?.window == nil {
                lastReason = "vc_not_in_window"
            } else {
                return .ready(current)
            }

            if Date() >= deadline {
                return .unavailable(reason: lastReason)
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    /// Inspects the live view hierarchy for modals or active editing that must
    /// suppress an App Open Ad.
    static func activeAppOpenBlocker() -> String? {
        guard let window = activeAppWindow() else { return "no_key_window" }
        if hasActiveTextInput(in: window) {
            return "keyboard_editing_active"
        }
        guard let root = window.rootViewController else { return "no_root_vc" }
        var cursor: UIViewController? = root.presentedViewController
        while let vc = cursor {
            if isPhotoPickerController(vc) { return "photo_picker_active" }
            if isStoreKitController(vc) { return "storekit_active" }
            if vc is UIAlertController { return "alert_active" }
            cursor = vc.presentedViewController
        }
        if let presented = root.presentedViewController, !presented.isBeingDismissed {
            return "modal_sheet_active"
        }
        return nil
    }

    private static func isPhotoPickerController(_ vc: UIViewController) -> Bool {
        let name = String(describing: type(of: vc))
        return vc is UIImagePickerController
            || name.contains("PHPicker")
            || name.contains("PUPhotoPicker")
            || name.contains("PhotosPicker")
    }

    private static func isStoreKitController(_ vc: UIViewController) -> Bool {
        let name = String(describing: type(of: vc))
        return name.contains("SKStore") || name.contains("StoreKit") || name.contains("AMSUI")
    }

    private static func isProtectedSystemController(_ vc: UIViewController) -> Bool {
        isPhotoPickerController(vc) || isStoreKitController(vc)
    }

    private static func hasActiveTextInput(in view: UIView) -> Bool {
        if view.isFirstResponder, (view is UITextField || view is UITextView) {
            return true
        }
        for subview in view.subviews {
            if hasActiveTextInput(in: subview) { return true }
        }
        return false
    }
}

/// Transparent single-use overlay window used ONLY at the exact moment a preloaded
/// App Open Ad is ready to present. Never shows a waiting screen or spinner.
@MainActor
final class AppOpenAdCover {
    private var window: UIWindow?
    private weak var previousKeyWindow: UIWindow?

    var hostViewController: UIViewController? { window?.rootViewController }

    @discardableResult
    func showForImmediatePresentation() -> Bool {
        if window != nil { return true }
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let scene = scenes.first(where: { $0.activationState == .foregroundActive }) else {
            return false
        }
        previousKeyWindow = scene.windows.first(where: { !$0.isHidden && $0.isKeyWindow })
        let controller = UIViewController()
        controller.view.backgroundColor = .clear
        let window = UIWindow(windowScene: scene)
        window.backgroundColor = .clear
        window.windowLevel = .alert + 1
        window.rootViewController = controller
        window.makeKeyAndVisible()
        self.window = window
        return true
    }

    func hide() {
        guard let window else { return }
        window.isHidden = true
        self.window = nil
        let restored = previousKeyWindow
            ?? window.windowScene?.windows.first { !$0.isHidden && $0.windowLevel == .normal }
        restored?.makeKey()
        previousKeyWindow = nil
    }
}

/// Seamless native-style cover shown ONLY during the brief bounded App Open Ad load
/// window (`<= 2.5s` on 2nd+ cold launch, `<= 2.0s` on eligible >=30s foreground returns).
/// Matches `UILaunchScreen` (`LaunchBackground` + `LaunchIcon`) so content never becomes
/// tappable right before a full-screen App Open Ad presents.
struct AppOpenLoadingCoverView: View {
    var body: some View {
        ZStack {
            Color("LaunchBackground")
                .ignoresSafeArea()
            VStack(spacing: 16) {
                Image("LaunchIcon")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 80, height: 80)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                ProgressView()
                    .controlSize(.regular)
            }
        }
        .contentShape(Rectangle())
        .accessibilityIdentifier("ads.appOpenLoadingCover")
    }
}
