import Foundation

/// Central advertising configuration for LockTodoNote.
///
/// Four AdMob formats are enabled for free users (`!hasAdFreeAccess`):
/// 1. Anchored Adaptive Banner (bottom of main content tabs, hidden on Settings & keyboard/protected states)
/// 2. Interstitial Ad (natural completion moments, high-intent preloaded, every 2nd save, 90s shared cooldown)
/// 3. App Open Ad (2nd+ cold launch bounded wait + foreground return after 30s dwell, 90s shared cooldown)
/// 4. Rewarded Ad (opt-in 24-hour Pro Ad Pass, strictly on-demand preloaded on CTA screens only)
enum AdPolicy {
    static let productionBannerUnitID = "ca-app-pub-6169297934919363/8606002846"
    /// Google's official iOS Adaptive Banner test ad unit ID.
    static let testBannerUnitID = "ca-app-pub-3940256099942544/2435281174"

    static let productionInterstitialUnitID = "ca-app-pub-6169297934919363/2039180755"
    /// Google's official iOS Interstitial test ad unit ID.
    static let testInterstitialUnitID = "ca-app-pub-3940256099942544/4411468910"

    static let productionAppOpenUnitID = "ca-app-pub-6169297934919363/1667809967"
    /// Google's official iOS App Open test ad unit ID.
    static let testAppOpenUnitID = "ca-app-pub-3940256099942544/5575463023"

    /// Google's official iOS Rewarded test ad unit ID.
    static let testRewardedUnitID = "ca-app-pub-3940256099942544/1712485313"

    /// Production Rewarded Ad unit ID must be created in AdMob Console and provided
    /// via Info.plist key `GADRewardedAdUnitID` (or registered here) before release.
    /// Never fabricate a placeholder production unit ID.
    static var productionRewardedUnitID: String? {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "GADRewardedAdUnitID") as? String else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.hasPrefix("ca-app-pub-"),
              trimmed != testRewardedUnitID else {
            return nil
        }
        return trimmed
    }

    #if DEBUG
    /// Device QA only: `-qa-production-ads -qa-test-device <hash|auto>` sends requests to the
    /// production ad units while this device is registered as a Google test device, so only
    /// labelled test creatives are served. `auto` registers app-scoped identifier hashes as
    /// candidates. Nothing is presented until Ad Inspector has opened (it opens only on a
    /// registered test device), so a QA run can never record a real impression.
    static var qaTestDeviceIdentifier: String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-qa-test-device"),
              arguments.indices.contains(index + 1) else { return nil }
        let value = arguments[index + 1].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
    static var usesProductionUnitsForQA: Bool {
        ProcessInfo.processInfo.arguments.contains("-qa-production-ads") && qaTestDeviceIdentifier != nil
    }
    @MainActor static var qaTestDeviceVerified = false
    @MainActor static var qaPresentationBlocked: Bool { usesProductionUnitsForQA && !qaTestDeviceVerified }
    static var isTest: Bool { !usesProductionUnitsForQA }
    static var bannerUnitID: String { usesProductionUnitsForQA ? productionBannerUnitID : testBannerUnitID }
    static var interstitialUnitID: String { usesProductionUnitsForQA ? productionInterstitialUnitID : testInterstitialUnitID }
    static var appOpenUnitID: String { usesProductionUnitsForQA ? productionAppOpenUnitID : testAppOpenUnitID }
    static var rewardedUnitID: String? { usesProductionUnitsForQA ? productionRewardedUnitID : testRewardedUnitID }
    #else
    static let isTest = false
    static let bannerUnitID = productionBannerUnitID
    static let interstitialUnitID = productionInterstitialUnitID
    static let appOpenUnitID = productionAppOpenUnitID
    static var rewardedUnitID: String? { productionRewardedUnitID }
    #endif

    static let bannerPlacement = "main_tab_bottom"
    static let defaultInterstitialPlacement = "natural_completion"
    static let appOpenPlacement = "app_open"
    static let defaultRewardedPlacement = "paywall"

    /// Google invalidates a loaded App Open Ad after 4 hours.
    static let appOpenLifetime: TimeInterval = 4 * 60 * 60
    /// Google invalidates a loaded Interstitial Ad after 1 hour; use a 55-minute safety margin.
    static let interstitialLifetime: TimeInterval = 55 * 60
    /// Google invalidates a loaded Rewarded Ad after 1 hour; use a 55-minute safety margin.
    static let rewardedLifetime: TimeInterval = 55 * 60
    /// One budget for SDK readiness, loads, backoff and presentation per tap.
    static let rewardedMaxWait: Duration = .seconds(15)
    static let rewardedMaxRetries = 3

    static func rewardedWatchRetryDelay(reason: String, retries: Int, remaining: Duration) -> Duration? {
        guard (0..<rewardedMaxRetries).contains(retries) else { return nil }
        let delay: Duration
        switch reason {
        case "no_fill": delay = .seconds(3 + retries)
        case "network_error", "sdk_network_error", "server_error", "sdk_timeout":
            delay = .seconds(1 << retries)
        case "can_present_failed", "presentation_failed": delay = .milliseconds(300)
        default: return nil
        }
        // Leave time for the next auction. Never reset the deadline on retry.
        return remaining >= delay + .seconds(1) ? delay : nil
    }

    /// Retry spacing and cap when a rewarded preload is attempted while the app reads as background.
    static let deferredPreloadDelay: TimeInterval = 2
    static let deferredPreloadMaxAttempts = 5
    /// Bounded wait for SDK / UMP readiness during a user-triggered rewarded ad request.
    static let sdkReadinessTimeout: TimeInterval = 4
    /// Cap waiting for `MobileAds.shared.start` mediation adapter init so a slow adapter never blocks ad loads.
    static let sdkInitReadyFallbackTimeout: TimeInterval = 2.0

    /// Retention-safe App Open & Interstitial Ad rules.
    static let appOpenMinBackgroundDwell: TimeInterval = 30
    /// Protect launch #1 (install/onboarding); allow bounded cold-launch App Open loading from launch #2+.
    static let appOpenMinLaunchCountForColdLaunch = 2
    /// Maximum time the native launch cover waits for an App Open Ad on 2nd+ cold launch
    /// (covers entitlement check + mediation SDK init + bidding auction; never hangs).
    static let appOpenColdLaunchTimeout: TimeInterval = 3.0
    /// Maximum time the cover waits on an eligible foreground return (dwell >= 30s) when no cached ad exists.
    static let appOpenWarmReturnTimeout: TimeInterval = 2.0
    /// Minimum cooldown after ANY full-screen ad dismissal (App Open, Interstitial, or Rewarded).
    static let fullScreenAdCooldown: TimeInterval = 90
    /// Allow high-intent interstitial preloading up to 15s before cooldown expires so the ad is ready on time.
    static let interstitialPreloadCooldownLeadWindow: TimeInterval = 15
    /// Maximum App Open Ad impressions per calendar day.
    static let appOpenMaxDailyImpressions = 6
    /// Show an interstitial every N todo/memo saves after the first protected action.
    static let interstitialSaveInterval = 2
    /// Ignore foreground transitions emitted directly by a full-screen ad dismissal.
    static let postDismissForegroundSuppression: TimeInterval = 5
    /// Brief grace period after closing PhotosPicker so returning from system photos never triggers App Open Ad.
    static let postPhotoPickerGraceWindow: TimeInterval = 5

    /// Cap automatic preload retries with exponential backoff; never loop infinitely.
    static let automaticRetryDelays: [TimeInterval] = [5, 15, 45, 120]
    /// Exponential backoff for UMP consent info update failures; caps at 5 minutes so transient
    /// network failures recover on subsequent foreground returns.
    static let consentRetryDelays: [TimeInterval] = [15, 45, 120, 300]

    static func retryDelay(forFailureCount failures: Int) -> TimeInterval? {
        guard failures >= 1, failures <= automaticRetryDelays.count else { return nil }
        return automaticRetryDelays[failures - 1]
    }

    static func consentRetryDelay(forFailureCount failures: Int) -> TimeInterval {
        guard failures >= 1 else { return 0 }
        let index = min(failures - 1, consentRetryDelays.count - 1)
        return consentRetryDelays[index]
    }

    /// Always true in Release. Debug builds disable test ads during standard UI tests
    /// unless `-device-qa-ads` is explicitly passed.
    static var isEnabled: Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-device-qa") { return arguments.contains("-device-qa-ads") }
        return !arguments.contains("-disable-test-ads")
            && !arguments.contains(where: { $0.hasPrefix("-uitest-") })
        #else
        return true
        #endif
    }

    #if DEBUG
    /// Allows automated QA runs to exercise real test App Open Ad presentation without
    /// waiting 4 minutes in background, while unit tests verify every production gate.
    static var bypassAppOpenThrottleForQA: Bool {
        ProcessInfo.processInfo.arguments.contains("-qa-bypass-app-open-throttle")
    }
    #endif
}
