import Foundation
import LockTodoNoteShared

/// One gate per presented ad. Neither dismissal nor either callback alone is proof.
struct RewardedPassGate {
    private(set) var didRecordImpression = false
    private(set) var didEarnReward = false
    private var consumed = false

    mutating func recordImpression() { didRecordImpression = true }
    mutating func recordReward() { didEarnReward = true }

    mutating func consume() -> Bool {
        guard didRecordImpression, didEarnReward, !consumed else { return false }
        consumed = true
        return true
    }
}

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
    var launchCount: Int = 1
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
                return .skip(reason: "cooldown_90s")
            }
        }
        if let backgroundedAt = input.enteredBackgroundAt {
            let dwell = input.now.timeIntervalSince(backgroundedAt)
            guard dwell >= AdPolicy.appOpenMinBackgroundDwell else {
                return .skip(reason: "short_background_dwell")
            }
        } else {
            guard input.launchCount >= AdPolicy.appOpenMinLaunchCountForColdLaunch else {
                return .skip(reason: "cold_launch_first_session")
            }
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
                return .skip(reason: "cooldown_90s")
            }
        }
        guard input.hasUsablePreloadedAd else {
            return .skip(reason: "ad_not_ready")
        }
        return .show
    }
}

/// Pure, deterministic evaluator for high-intent Interstitial Ad preloading.
/// Prevents cold-launch / passive-browsing preloads that expire unused and depress Show Rate.
struct InterstitialPreloadPolicyInput: Equatable, Sendable {
    var isAdsEnabled: Bool
    var isEntitlementResolved: Bool
    var hasAdFreeAccess: Bool
    var isOnboardingActive: Bool
    var hasCompletedFirstProtectedAction: Bool
    var contentSaveCountAfterFirstAction: Int
    /// True when the user enters a surface whose next action triggers an interstitial
    /// immediately (e.g. template picker or layout profiles), regardless of save count.
    var isImminentTriggerSurface: Bool
    var lastFullScreenAdDismissedAt: Date?
    var now: Date
}

enum InterstitialPreloadDecision: Equatable, Sendable {
    case preload
    case skip(reason: String)
}

enum InterstitialPreloadPolicyEvaluator {
    static func evaluate(_ input: InterstitialPreloadPolicyInput) -> InterstitialPreloadDecision {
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
        guard input.hasCompletedFirstProtectedAction else {
            return .skip(reason: "first_action_not_completed")
        }
        if !input.isImminentTriggerSurface {
            let nextSaveCount = input.contentSaveCountAfterFirstAction + 1
            guard nextSaveCount % AdPolicy.interstitialSaveInterval == 0 else {
                return .skip(reason: "next_save_not_eligible")
            }
        }
        if let lastDismissed = input.lastFullScreenAdDismissedAt {
            let remainingCooldown = AdPolicy.fullScreenAdCooldown - input.now.timeIntervalSince(lastDismissed)
            if remainingCooldown > AdPolicy.interstitialPreloadCooldownLeadWindow {
                return .skip(reason: "cooldown_active")
            }
        }
        return .preload
    }
}

/// Persists daily App Open Ad impression counters, interstitial cadence counters,
/// app launch counts, and the 90-second cross-format full-screen ad cooldown across launches.
struct AdFrequencyStore: Sendable {
    private enum Keys {
        static let lastFullScreenDismissedAt = "locktodonote.ads.last_fullscreen_dismissed_at.v1"
        static let appOpenDailyDate = "locktodonote.ads.app_open_daily_date.v1"
        static let appOpenDailyCount = "locktodonote.ads.app_open_daily_count.v1"
        static let firstActionProtectedDone = "locktodonote.ads.first_action_protected_done.v1"
        static let interstitialSaveCount = "locktodonote.ads.interstitial_save_count.v1"
        static let appLaunchCount = "locktodonote.ads.app_launch_count.v1"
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

    var appLaunchCount: Int {
        max(0, store.defaults?.integer(forKey: Keys.appLaunchCount) ?? 0)
    }

    /// Records a cold launch. Existing installs updating from earlier versions
    /// (already having `installDate`) start at baseline 1 so their first launch
    /// after update is recognized as a returning launch (count 2).
    @discardableResult
    func recordAppLaunch(hasExistingInstall: Bool = false) -> Int {
        guard let defaults = store.defaults else { return 1 }
        let stored = max(0, defaults.integer(forKey: Keys.appLaunchCount))
        let baseline = (stored == 0 && hasExistingInstall) ? 1 : stored
        let next = baseline + 1
        defaults.set(next, forKey: Keys.appLaunchCount)
        return next
    }
}
