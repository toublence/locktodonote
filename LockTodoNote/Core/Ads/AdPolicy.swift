import Foundation

/// Central advertising configuration for LockTodoNote.
///
/// Four AdMob formats are enabled for free users (`!hasAdFreeAccess`):
/// 1. Anchored Adaptive Banner (bottom of main tabs, hidden during protected flows)
/// 2. Interstitial Ad (natural completion moments, preloaded-only, 180s shared cooldown)
/// 3. App Open Ad (foreground return after onboarding, 60s dwell, 180s shared cooldown)
/// 4. Rewarded Ad (opt-in 24-hour Pro Ad Pass, on-demand preloaded on eligible screens)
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
    /// Maximum time the Rewarded Ad loading overlay waits before timing out cleanly.
    static let rewardedMaxWait: TimeInterval = 10
    /// Retry spacing and cap when a rewarded preload is attempted while the app reads as background.
    static let deferredPreloadDelay: TimeInterval = 2
    static let deferredPreloadMaxAttempts = 5
    /// Bounded wait for SDK / UMP readiness during a user-triggered rewarded ad request.
    static let sdkReadinessTimeout: TimeInterval = 4

    /// Retention-safe App Open & Interstitial Ad rules.
    static let appOpenMinBackgroundDwell: TimeInterval = 60
    /// Minimum cooldown after ANY full-screen ad dismissal (App Open, Interstitial, or Rewarded).
    static let fullScreenAdCooldown: TimeInterval = 3 * 60
    /// Maximum App Open Ad impressions per calendar day.
    static let appOpenMaxDailyImpressions = 6
    /// Show an interstitial every N todo/memo saves after the first protected action.
    static let interstitialSaveInterval = 3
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
