import Foundation
import LockTodoNoteShared

/// One-shot paywall and reward moments. Each `claim` returns true at most once per install.
struct MonetizationTriggers {
    private let defaults: UserDefaults?
    private static let dismissedAtKey = "locktodonote.paywall.dismissed_at.v1"
    private static let onboardingPaywallPresentedKey = "locktodonote.paywall.onboarding_presented.v1"

    func allowsAutomaticPrompt(now: Date = Date()) -> Bool {
        guard let dismissedAt = defaults?.object(forKey: Self.dismissedAtKey) as? Date else { return true }
        return now.timeIntervalSince(dismissedAt) >= 7 * 24 * 60 * 60
    }

    func recordPaywallDismissal(now: Date = Date()) {
        defaults?.set(now, forKey: Self.dismissedAtKey)
    }

    init(store: AppGroupStore = AppGroupStore()) {
        self.defaults = store.defaults
    }

    init(defaults: UserDefaults?) {
        self.defaults = defaults
    }

    /// One-shot Day 0 paywall immediately after the user finishes onboarding and sees their Lock Screen card.
    func claimOnboardingPaywall() -> Bool {
        claimOnce(Self.onboardingPaywallPresentedKey)
    }

    /// Right after the user's first successful Lock Screen card — the moment
    /// the app has actually demonstrated what it does.
    func claimFirstLockScreenSuccess() -> Bool {
        claimOnce(FlutterPreferenceKeys.paywallFirstLockScreenSuccess)
    }

    private func claimOnce(_ key: String) -> Bool {
        guard let defaults, !defaults.bool(forKey: key) else { return false }
        defaults.set(true, forKey: key)
        return true
    }
}
