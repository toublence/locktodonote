import Foundation
import Testing

@testable import LockTodoNote
@testable import LockTodoNoteShared

@Suite("App Open Ad retention policy evaluator")
struct AppOpenAdPolicyEvaluatorTests {
    private func eligibleContext(now: Date = Date(timeIntervalSince1970: 1_800_500_000)) -> AppOpenAdPolicyInput {
        AppOpenAdPolicyInput(
            isAdsEnabled: true,
            isEntitlementResolved: true,
            hasAdFreeAccess: false,
            daysSinceInstall: 2,
            isOnboardingActive: false,
            hasFirstLockScreenActivated: true,
            enteredBackgroundAt: now.addingTimeInterval(-5 * 60),
            lastFullScreenAdDismissedAt: now.addingTimeInterval(-20 * 60),
            todayImpressionCount: 1,
            hasUsablePreloadedAd: true,
            isContentAlreadyInteractive: false,
            activeProtectionReason: nil,
            now: now
        )
    }

    @Test func allowsPresentationWhenEveryConditionPasses() {
        let decision = AppOpenAdPolicyEvaluator.evaluate(eligibleContext())
        #expect(decision == .show)
    }

    @Test func blocksPaidProAndStarterTrialAdFreeUsers() {
        var ctx = eligibleContext()
        ctx.hasAdFreeAccess = true
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .skip(reason: "ad_free_entitlement"))
    }

    @Test func blocksInstallDayZero() {
        var ctx = eligibleContext()
        ctx.daysSinceInstall = 0
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .skip(reason: "install_day"))
    }

    @Test func blocksBeforeFirstLockScreenActivation() {
        var ctx = eligibleContext()
        ctx.hasFirstLockScreenActivated = false
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .skip(reason: "before_first_lock_screen"))
    }

    @Test func blocksShortBackgroundDwellUnderFourMinutes() {
        var ctx = eligibleContext()
        ctx.enteredBackgroundAt = ctx.now.addingTimeInterval(-239)
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .skip(reason: "short_background_dwell"))

        ctx.enteredBackgroundAt = ctx.now.addingTimeInterval(-240)
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .show)
    }

    @Test func enforcesFifteenMinuteCrossFormatCooldown() {
        let now = Date(timeIntervalSince1970: 1_800_500_000)
        var ctx = eligibleContext(now: now)
        ctx.lastFullScreenAdDismissedAt = now.addingTimeInterval(-14 * 60)
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .skip(reason: "cooldown_15m"))

        ctx.lastFullScreenAdDismissedAt = now.addingTimeInterval(-15 * 60)
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .show)
    }

    @Test func enforcesDailyCapOfThree() {
        var ctx = eligibleContext()
        ctx.todayImpressionCount = 3
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .skip(reason: "daily_cap_reached"))

        ctx.todayImpressionCount = 2
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .show)
    }

    @Test func blocksAllProtectedUserFlowsAndConflicts() {
        var ctx = eligibleContext()
        ctx.isOnboardingActive = true
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .skip(reason: "onboarding_active"))

        for reason in [
            "paywall_active", "storekit_active", "deep_link_protected", "capture_active",
            "photo_picker_active", "photo_picker_return", "photo_quick_action_active",
            "settings_or_permission_active", "rewarded_ad_active",
            "fullscreen_ad_in_progress", "consent_form_active",
        ] {
            ctx = eligibleContext()
            ctx.activeProtectionReason = reason
            #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .skip(reason: reason))
        }

        ctx = eligibleContext()
        ctx.isContentAlreadyInteractive = true
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .skip(reason: "content_already_visible"))

        ctx = eligibleContext()
        ctx.hasUsablePreloadedAd = false
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .skip(reason: "ad_not_ready"))
    }

    @Test func exponentialRetryBackoffIsBoundedAndStops() {
        #expect(AdPolicy.retryDelay(forFailureCount: 0) == nil)
        #expect(AdPolicy.retryDelay(forFailureCount: 1) == 5)
        #expect(AdPolicy.retryDelay(forFailureCount: 2) == 15)
        #expect(AdPolicy.retryDelay(forFailureCount: 3) == 45)
        #expect(AdPolicy.retryDelay(forFailureCount: 4) == 120)
        #expect(AdPolicy.retryDelay(forFailureCount: 5) == nil, "Must stop retrying instead of looping forever")
    }

    @Test func frequencyStoreTracksDailyImpressionsAndResetsNextDay() {
        let suite = "test.adfreq.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let store = AdFrequencyStore(store: AppGroupStore(suiteName: suite))

        let day1 = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(store.appOpenImpressionCount(on: day1) == 0)
        #expect(store.incrementAppOpenImpressionCount(on: day1) == 1)
        #expect(store.incrementAppOpenImpressionCount(on: day1.addingTimeInterval(3600)) == 2)
        #expect(store.appOpenImpressionCount(on: day1) == 2)

        let day2 = day1.addingTimeInterval(24 * 3600 + 3600)
        #expect(store.appOpenImpressionCount(on: day2) == 0)
    }
}

@Suite("Monetization & Ad Analytics full event contract", .serialized)
@MainActor
struct MonetizationAnalyticsContractTests {
    @Test func allSection13RewardedAndAppOpenEventsLogWithWithin25Parameters() {
        let suite = "test.monetization.analytics.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let backend = RecordingAnalyticsBackend()
        let service = AnalyticsService(store: AppGroupStore(suiteName: suite), backend: backend)
        service.entitlementState = "free"

        service.rewardedButtonClick(entryPoint: "paywall_settings", requestId: "r1", isAdReady: false)
        service.rewardedAdRequest(entryPoint: "paywall_settings", requestId: "r1", trigger: "user_request", consentState: 3)
        service.rewardedAdLoaded(entryPoint: "paywall_settings", requestId: "r1", loadDurationMs: 420, adapterName: "GADMAdapterGoogle", consentState: 3)
        service.rewardedAdLoadFailed(entryPoint: "paywall_settings", requestId: "r2", loadDurationMs: 1200, errorCode: 1, errorDomain: "com.google.admob", reason: "no_fill", consentState: 3)
        service.rewardedAdShowAttempt(entryPoint: "paywall_settings", requestId: "r1", presenter: "UIHostingController", adapterName: "GADMAdapterGoogle")
        service.rewardedAdShowFailed(entryPoint: "paywall_settings", requestId: "r1", errorCode: 2, errorDomain: "com.google.admob", reason: "present_failed")
        service.rewardedAdImpression(entryPoint: "paywall_settings", requestId: "r1", adapterName: "GADMAdapterGoogle")
        service.rewardedAdPaid(entryPoint: "paywall_settings", requestId: "r1", value: 0.03, currency: "USD", precision: 3, adapterName: "GADMAdapterGoogle")
        service.rewardedAdEarned(entryPoint: "paywall_settings", requestId: "r1", rewardType: "ProPass", rewardAmount: 1)
        service.rewardedAdDismissed(entryPoint: "paywall_settings", requestId: "r1", earnedReward: true, impressionRecorded: true)
        service.rewardedAdTimeout(entryPoint: "paywall_settings", requestId: "r3", waitDurationMs: 10_000)
        service.rewardedAdCancelled(entryPoint: "paywall_settings", requestId: "r4", waitDurationMs: 1_500, reason: "user_cancelled")
        service.rewardedPassGranted(entryPoint: "paywall_settings", requestId: "r1", grantCount: 1)
        service.rewardedPassRenewed(entryPoint: "paywall_settings", requestId: "r5", grantCount: 2)
        service.rewardedPassExpired(grantCount: 2)
        service.rewardedPassRestored(restoredTemplate: true, restoredTheme: true, restoredPhotoActions: true)

        service.appOpenAdRequest(requestId: "ao1", consentState: 3)
        service.appOpenAdLoaded(requestId: "ao1", loadDurationMs: 310, adapterName: "GADMAdapterGoogle", consentState: 3)
        service.appOpenAdLoadFailed(requestId: "ao2", loadDurationMs: 900, errorCode: 1, errorDomain: "com.google.admob", reason: "no_fill", consentState: 3)
        service.appOpenAdShowAttempt(requestId: "ao1", adapterName: "GADMAdapterGoogle")
        service.appOpenAdShowFailed(requestId: "ao1", errorCode: 5, errorDomain: "com.google.admob", reason: "can_present_failed")
        service.appOpenAdImpression(requestId: "ao1", dailyCount: 1, adapterName: "GADMAdapterGoogle")
        service.appOpenAdPaid(requestId: "ao1", value: 0.005, currency: "USD", precision: 2, adapterName: "GADMAdapterGoogle")
        service.appOpenAdDismissed(requestId: "ao1", impressionRecorded: true)
        service.appOpenAdSkipped(reason: "cooldown_15m")
        service.adConsentFailed(errorCode: 4, stage: "request_consent_info_update")

        service.firstLockScreenActivated(templateId: "calendarItems", source: "app")
        service.firstLockScreenActivated(templateId: "calendarItems", source: "app") // once only
        service.photoQuickActionUsed(action: "tap", mode: "instantComplete", source: "app")
        service.trialStarted(productId: ProductIdentifiers.yearlyCorrected, source: "paywall", attemptId: "att-1")
        service.trialConverted(productId: ProductIdentifiers.yearlyCorrected, previousAccess: "storekit_trial", environment: "sandbox")

        let expected: Set<String> = [
            "rewarded_button_click", "rewarded_ad_request", "rewarded_ad_loaded",
            "rewarded_ad_load_failed", "rewarded_ad_show_attempt", "rewarded_ad_show_failed",
            "rewarded_ad_impression", "rewarded_ad_paid", "rewarded_ad_earned",
            "rewarded_ad_dismissed", "rewarded_ad_timeout", "rewarded_ad_cancelled",
            "rewarded_pass_granted", "rewarded_pass_renewed", "rewarded_pass_expired",
            "rewarded_pass_restored",
            "app_open_ad_request", "app_open_ad_loaded", "app_open_ad_load_failed",
            "app_open_ad_show_attempt", "app_open_ad_show_failed", "app_open_ad_impression",
            "app_open_ad_paid", "app_open_ad_dismissed", "app_open_ad_skipped",
            "ad_consent_failed",
            "first_lock_screen_activated", "photo_quick_action_used",
            "trial_started", "trial_converted",
        ]

        let loggedNames = Set(backend.names())
        for name in expected {
            #expect(loggedNames.contains(name), "Missing expected event: \(name)")
        }
        #expect(!loggedNames.contains("ad_impression"), "Must never manually log Firebase reserved ad_impression")
        #expect(backend.names().filter { $0 == "first_lock_screen_activated" }.count == 1)
        for event in backend.events {
            #expect(event.parameters.count <= 25, "Event \(event.name) exceeded 25 Firebase params: \(event.parameters.count)")
        }
    }
}
