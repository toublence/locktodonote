import Foundation
import LockTodoNoteShared

/// Explicit state machine for Rewarded Ad loading and presentation.
enum RewardedAdState: String, Equatable, Sendable {
    case idle
    case loading
    case ready
    case presenting
    case dismissed
    case failed
}

/// UI overlay state shown only when a user taps "Watch ad for 24h Pro" and no
/// preloaded ad is immediately ready, or when loading/presentation fails.
enum RewardedAdUIState: Equatable, Sendable {
    case hidden
    case loading(entryPoint: String)
    case failed(entryPoint: String, reason: String)

    var isVisible: Bool {
        if case .hidden = self { return false }
        return true
    }
}

/// Pure, deterministic evaluator for App Open Ad eligibility and suppression rules.
/// Separated from UIKit/SDK state so every policy boundary is unit-testable.
struct AppOpenAdPolicyInput: Equatable, Sendable {
    var isAdsEnabled: Bool
    var isEntitlementResolved: Bool
    var hasAdFreeAccess: Bool
    var daysSinceInstall: Int
    var isOnboardingActive: Bool
    var hasFirstLockScreenActivated: Bool
    var enteredBackgroundAt: Date?
    var lastFullScreenAdDismissedAt: Date?
    var todayImpressionCount: Int
    var hasUsablePreloadedAd: Bool
    var isContentAlreadyInteractive: Bool
    var activeProtectionReason: String?
    var now: Date
}

enum AppOpenAdDecision: Equatable, Sendable {
    case show
    case skip(reason: String)
}

enum AppOpenAdPolicyEvaluator {
    static func evaluate(_ input: AppOpenAdPolicyInput) -> AppOpenAdDecision {
        guard input.isAdsEnabled else {
            return .skip(reason: "ads_disabled")
        }
        guard input.isEntitlementResolved else {
            return .skip(reason: "entitlement_unresolved")
        }
        guard !input.hasAdFreeAccess else {
            return .skip(reason: "ad_free_entitlement")
        }
        if let protection = input.activeProtectionReason {
            return .skip(reason: protection)
        }
        guard !input.isOnboardingActive else {
            return .skip(reason: "onboarding_active")
        }
        guard input.todayImpressionCount < AdPolicy.appOpenMaxDailyImpressions else {
            return .skip(reason: "daily_cap_reached")
        }
        if let lastDismissed = input.lastFullScreenAdDismissedAt {
            let sinceDismiss = input.now.timeIntervalSince(lastDismissed)
            if sinceDismiss < AdPolicy.postDismissForegroundSuppression {
                return .skip(reason: "ad_dismiss_return")
            }
            if sinceDismiss < AdPolicy.fullScreenAdCooldown {
                return .skip(reason: "cooldown_3m")
            }
        }
        guard let backgroundedAt = input.enteredBackgroundAt else {
            return .skip(reason: "cold_launch_no_wait")
        }
        let dwell = input.now.timeIntervalSince(backgroundedAt)
        guard dwell >= AdPolicy.appOpenMinBackgroundDwell else {
            return .skip(reason: "short_background_dwell")
        }
        guard !input.isContentAlreadyInteractive else {
            return .skip(reason: "content_already_visible")
        }
        guard input.hasUsablePreloadedAd else {
            return .skip(reason: "ad_not_ready")
        }
        return .show
    }
}

/// Natural completion triggers eligible for an Interstitial Ad.
enum InterstitialTrigger: String, Equatable, Sendable {
    case templateApplied = "template_applied"
    case contentSaved = "content_saved"
    case layoutProfileApplied = "layout_profile_applied"
}

/// Pure, deterministic evaluator for Interstitial Ad eligibility.
struct InterstitialAdPolicyInput: Equatable, Sendable {
    var isAdsEnabled: Bool
    var isEntitlementResolved: Bool
    var hasAdFreeAccess: Bool
    var isOnboardingActive: Bool
    var hasCompletedFirstProtectedAction: Bool
    var trigger: InterstitialTrigger
    var contentSaveCountAfterFirstAction: Int
    var lastFullScreenAdDismissedAt: Date?
    var hasUsablePreloadedAd: Bool
    var activeProtectionReason: String?
    var now: Date
}

enum InterstitialAdDecision: Equatable, Sendable {
    case show
    case skip(reason: String)
}

enum InterstitialAdPolicyEvaluator {
    static func evaluate(_ input: InterstitialAdPolicyInput) -> InterstitialAdDecision {
        guard input.isAdsEnabled else {
            return .skip(reason: "ads_disabled")
        }
        guard input.isEntitlementResolved else {
            return .skip(reason: "entitlement_unresolved")
        }
        guard !input.hasAdFreeAccess else {
            return .skip(reason: "ad_free_entitlement")
        }
        guard !input.isOnboardingActive else {
            return .skip(reason: "onboarding_active")
        }
        if let protection = input.activeProtectionReason {
            return .skip(reason: protection)
        }
        guard input.hasCompletedFirstProtectedAction else {
            return .skip(reason: "first_action_protected")
        }
        if input.trigger == .contentSaved {
            guard input.contentSaveCountAfterFirstAction > 0,
                  input.contentSaveCountAfterFirstAction % AdPolicy.interstitialSaveInterval == 0 else {
                return .skip(reason: "save_interval_not_reached")
            }
        }
        if let lastDismissed = input.lastFullScreenAdDismissedAt {
            let sinceDismiss = input.now.timeIntervalSince(lastDismissed)
            if sinceDismiss < AdPolicy.fullScreenAdCooldown {
                return .skip(reason: "cooldown_3m")
            }
        }
        guard input.hasUsablePreloadedAd else {
            return .skip(reason: "ad_not_ready")
        }
        return .show
    }
}

/// Persists daily App Open Ad impression counters, interstitial cadence counters,
/// and the 3-minute cross-format full-screen ad cooldown across app launches.
struct AdFrequencyStore: Sendable {
    private enum Keys {
        static let lastFullScreenDismissedAt = "locktodonote.ads.last_fullscreen_dismissed_at.v1"
        static let appOpenDailyDate = "locktodonote.ads.app_open_daily_date.v1"
        static let appOpenDailyCount = "locktodonote.ads.app_open_daily_count.v1"
        static let firstActionProtectedDone = "locktodonote.ads.first_action_protected_done.v1"
        static let interstitialSaveCount = "locktodonote.ads.interstitial_save_count.v1"
    }

    private let store: AppGroupStore

    init(store: AppGroupStore = AppGroupStore()) {
        self.store = store
    }

    func lastFullScreenDismissedAt() -> Date? {
        guard let ts = store.defaults?.double(forKey: Keys.lastFullScreenDismissedAt), ts > 0 else {
            return nil
        }
        return Date(timeIntervalSince1970: ts)
    }

    func recordFullScreenAdDismissed(at now: Date = Date()) {
        store.defaults?.set(now.timeIntervalSince1970, forKey: Keys.lastFullScreenDismissedAt)
    }

    func appOpenImpressionCount(on date: Date = Date(), calendar: Calendar = .current) -> Int {
        guard let defaults = store.defaults else { return 0 }
        let key = FlutterDate.dateKey(date, calendar: calendar)
        guard defaults.string(forKey: Keys.appOpenDailyDate) == key else { return 0 }
        return max(0, defaults.integer(forKey: Keys.appOpenDailyCount))
    }

    @discardableResult
    func incrementAppOpenImpressionCount(on date: Date = Date(), calendar: Calendar = .current) -> Int {
        guard let defaults = store.defaults else { return 0 }
        let key = FlutterDate.dateKey(date, calendar: calendar)
        let current = defaults.string(forKey: Keys.appOpenDailyDate) == key
            ? max(0, defaults.integer(forKey: Keys.appOpenDailyCount))
            : 0
        let next = current + 1
        defaults.set(key, forKey: Keys.appOpenDailyDate)
        defaults.set(next, forKey: Keys.appOpenDailyCount)
        return next
    }

    var hasCompletedFirstProtectedAction: Bool {
        store.defaults?.bool(forKey: Keys.firstActionProtectedDone) ?? false
    }

    func markFirstProtectedActionCompleted() {
        store.defaults?.set(true, forKey: Keys.firstActionProtectedDone)
    }

    var contentSaveCountAfterFirstAction: Int {
        max(0, store.defaults?.integer(forKey: Keys.interstitialSaveCount) ?? 0)
    }

    @discardableResult
    func incrementContentSaveCount() -> Int {
        guard let defaults = store.defaults else { return 0 }
        let next = max(0, defaults.integer(forKey: Keys.interstitialSaveCount)) + 1
        defaults.set(next, forKey: Keys.interstitialSaveCount)
        return next
    }
}
