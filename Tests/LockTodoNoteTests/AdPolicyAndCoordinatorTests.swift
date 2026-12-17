import ActivityKit
import Foundation
import Testing
import UIKit

@testable import LockTodoNote
@testable import LockTodoNoteShared

@Suite("Rewarded template pass")
struct RewardedPassGateTests {
    @Test func autoRetryIsBoundedAndSkipsConfigurationErrors() {
        for reason in ["no_fill", "network_error", "sdk_network_error", "server_error", "sdk_timeout",
                       "can_present_failed", "presentation_failed"] {
            var remaining = AdPolicy.rewardedMaxWait
            for retries in 0..<3 {
                let delay = AdPolicy.rewardedWatchRetryDelay(reason: reason, retries: retries, remaining: remaining)
                #expect(delay != nil)
                remaining -= delay ?? .zero
            }
            #expect(AdPolicy.rewardedWatchRetryDelay(reason: reason, retries: 3, remaining: .seconds(15)) == nil)
            #expect(AdPolicy.rewardedWatchRetryDelay(reason: reason, retries: 0, remaining: .seconds(1)) == nil)
        }
        for reason in ["invalid_request", "consent_cannot_request_ads"] {
            #expect(AdPolicy.rewardedWatchRetryDelay(reason: reason, retries: 0, remaining: .seconds(15)) == nil)
        }
    }

    @Test(arguments: [true, false])
    func requiresBothCallbacksOnce(rewardFirst: Bool) {
        var gate = RewardedPassGate()
        #expect(!gate.consume())
        if rewardFirst { gate.recordReward() } else { gate.recordImpression() }
        #expect(!gate.consume())
        if rewardFirst { gate.recordImpression() } else { gate.recordReward() }
        #expect(gate.consume())
        gate.recordReward()
        gate.recordImpression()
        #expect(!gate.consume())
    }
}

@Suite("App Open Ad retention policy evaluator")
struct AppOpenAdPolicyEvaluatorTests {
    private func eligibleContext(now: Date = Date(timeIntervalSince1970: 1_800_500_000)) -> AppOpenAdPolicyInput {
        AppOpenAdPolicyInput(
            isAdsEnabled: true,
            isEntitlementResolved: true,
            hasAdFreeAccess: false,
            daysSinceInstall: 0,
            isOnboardingActive: false,
            hasFirstLockScreenActivated: false,
            launchCount: 2,
            enteredBackgroundAt: now.addingTimeInterval(-45),
            lastFullScreenAdDismissedAt: now.addingTimeInterval(-120),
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

    @Test func allowsInstallDayZeroOnceOnboardingCompletes() {
        var ctx = eligibleContext()
        ctx.daysSinceInstall = 0
        ctx.isOnboardingActive = false
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .show)

        ctx.isOnboardingActive = true
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .skip(reason: "onboarding_active"))
    }

    @Test func allowsPresentationWithoutFirstLockScreenGate() {
        var ctx = eligibleContext()
        ctx.hasFirstLockScreenActivated = false
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .show)
    }

    @Test func blocksShortBackgroundDwellUnderThirtySeconds() {
        var ctx = eligibleContext()
        ctx.enteredBackgroundAt = ctx.now.addingTimeInterval(-29)
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .skip(reason: "short_background_dwell"))

        ctx.enteredBackgroundAt = ctx.now.addingTimeInterval(-30)
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .show)
    }

    @Test func protectsFirstColdLaunchAndAllowsReturningColdLaunch() {
        var ctx = eligibleContext()
        ctx.enteredBackgroundAt = nil
        ctx.launchCount = 1
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .skip(reason: "cold_launch_first_session"))

        ctx.launchCount = 2
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .show)

        ctx.hasUsablePreloadedAd = false
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .skip(reason: "ad_not_ready"))

        ctx.hasUsablePreloadedAd = true
        ctx.isContentAlreadyInteractive = true
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .skip(reason: "content_already_visible"))
    }

    @Test func enforcesNinetySecondCrossFormatCooldown() {
        let now = Date(timeIntervalSince1970: 1_800_500_000)
        var ctx = eligibleContext(now: now)
        ctx.lastFullScreenAdDismissedAt = now.addingTimeInterval(-89)
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .skip(reason: "cooldown_90s"))

        ctx.lastFullScreenAdDismissedAt = now.addingTimeInterval(-90)
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .show)
    }

    @Test func enforcesDailyCapOfSix() {
        var ctx = eligibleContext()
        ctx.todayImpressionCount = 6
        #expect(AppOpenAdPolicyEvaluator.evaluate(ctx) == .skip(reason: "daily_cap_reached"))

        ctx.todayImpressionCount = 5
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

    @Test func consentRetryBackoffIsExponentialAndCapped() {
        #expect(AdPolicy.consentRetryDelay(forFailureCount: 0) == 0)
        #expect(AdPolicy.consentRetryDelay(forFailureCount: 1) == 15)
        #expect(AdPolicy.consentRetryDelay(forFailureCount: 2) == 45)
        #expect(AdPolicy.consentRetryDelay(forFailureCount: 3) == 120)
        #expect(AdPolicy.consentRetryDelay(forFailureCount: 4) == 300)
        #expect(AdPolicy.consentRetryDelay(forFailureCount: 10) == 300)
    }

    @Test func adPolicyDefinesAllFourFormatsWithProductionAndTestIDs() {
        #expect(AdPolicy.productionBannerUnitID == "ca-app-pub-6169297934919363/8606002846")
        #expect(AdPolicy.testBannerUnitID == "ca-app-pub-3940256099942544/2435281174")
        #expect(AdPolicy.productionInterstitialUnitID == "ca-app-pub-6169297934919363/2039180755")
        #expect(AdPolicy.testInterstitialUnitID == "ca-app-pub-3940256099942544/4411468910")
        #expect(AdPolicy.productionAppOpenUnitID == "ca-app-pub-6169297934919363/1667809967")
        #expect(AdPolicy.appOpenMinBackgroundDwell == 30)
        #expect(AdPolicy.appOpenMinLaunchCountForColdLaunch == 2)
        #expect(AdPolicy.fullScreenAdCooldown == 90)
        #expect(AdPolicy.interstitialSaveInterval == 2)
        #expect(AdPolicy.appOpenMaxDailyImpressions == 6)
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

    @Test func frequencyStoreTracksLaunchCountsForFreshAndUpgradingInstalls() {
        let freshSuite = "test.adlaunch.fresh.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: freshSuite)?.removePersistentDomain(forName: freshSuite) }
        let freshStore = AdFrequencyStore(store: AppGroupStore(suiteName: freshSuite))
        #expect(freshStore.recordAppLaunch(hasExistingInstall: false) == 1)
        #expect(freshStore.recordAppLaunch(hasExistingInstall: false) == 2)
        #expect(freshStore.appLaunchCount == 2)

        let upgradeSuite = "test.adlaunch.upgrade.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: upgradeSuite)?.removePersistentDomain(forName: upgradeSuite) }
        let upgradeStore = AdFrequencyStore(store: AppGroupStore(suiteName: upgradeSuite))
        #expect(upgradeStore.recordAppLaunch(hasExistingInstall: true) == 2)
        #expect(upgradeStore.recordAppLaunch(hasExistingInstall: true) == 3)
    }
}

@Suite("Interstitial Ad policy evaluator")
struct InterstitialAdPolicyEvaluatorTests {
    private func eligibleContext(
        trigger: InterstitialTrigger = .templateApplied,
        saveCount: Int = 2,
        now: Date = Date(timeIntervalSince1970: 1_800_500_000)
    ) -> InterstitialAdPolicyInput {
        InterstitialAdPolicyInput(
            isAdsEnabled: true,
            isEntitlementResolved: true,
            hasAdFreeAccess: false,
            isOnboardingActive: false,
            hasCompletedFirstProtectedAction: true,
            trigger: trigger,
            contentSaveCountAfterFirstAction: saveCount,
            lastFullScreenAdDismissedAt: now.addingTimeInterval(-120),
            hasUsablePreloadedAd: true,
            activeProtectionReason: nil,
            now: now
        )
    }

    @Test func protectsFirstSaveOrApplyAfterInstall() {
        var ctx = eligibleContext(trigger: .templateApplied)
        ctx.hasCompletedFirstProtectedAction = false
        #expect(InterstitialAdPolicyEvaluator.evaluate(ctx) == .skip(reason: "first_action_protected"))
    }

    @Test func showsOnTemplateAndProfileApplyAfterFirstProtectedAction() {
        #expect(InterstitialAdPolicyEvaluator.evaluate(eligibleContext(trigger: .templateApplied)) == .show)
        #expect(InterstitialAdPolicyEvaluator.evaluate(eligibleContext(trigger: .layoutProfileApplied)) == .show)
    }

    @Test func showsEverySecondContentSave() {
        #expect(InterstitialAdPolicyEvaluator.evaluate(eligibleContext(trigger: .contentSaved, saveCount: 1)) == .skip(reason: "save_interval_not_reached"))
        #expect(InterstitialAdPolicyEvaluator.evaluate(eligibleContext(trigger: .contentSaved, saveCount: 2)) == .show)
        #expect(InterstitialAdPolicyEvaluator.evaluate(eligibleContext(trigger: .contentSaved, saveCount: 3)) == .skip(reason: "save_interval_not_reached"))
        #expect(InterstitialAdPolicyEvaluator.evaluate(eligibleContext(trigger: .contentSaved, saveCount: 4)) == .show)
    }

    @Test func enforcesSharedNinetySecondCooldownAndPreloadedOnlyRule() {
        let now = Date(timeIntervalSince1970: 1_800_500_000)
        var ctx = eligibleContext(now: now)
        ctx.lastFullScreenAdDismissedAt = now.addingTimeInterval(-89)
        #expect(InterstitialAdPolicyEvaluator.evaluate(ctx) == .skip(reason: "cooldown_90s"))

        ctx.lastFullScreenAdDismissedAt = now.addingTimeInterval(-90)
        ctx.hasUsablePreloadedAd = false
        #expect(InterstitialAdPolicyEvaluator.evaluate(ctx) == .skip(reason: "ad_not_ready"))
    }

    @Test func blocksAdFreeAndOnboardingUsers() {
        var ctx = eligibleContext()
        ctx.hasAdFreeAccess = true
        #expect(InterstitialAdPolicyEvaluator.evaluate(ctx) == .skip(reason: "ad_free_entitlement"))

        ctx = eligibleContext()
        ctx.isOnboardingActive = true
        #expect(InterstitialAdPolicyEvaluator.evaluate(ctx) == .skip(reason: "onboarding_active"))
    }

    @Test func frequencyStorePersistsFirstActionProtectionAndSaveCount() {
        let suite = "test.interstitial.freq.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let store = AdFrequencyStore(store: AppGroupStore(suiteName: suite))

        #expect(!store.hasCompletedFirstProtectedAction)
        store.markFirstProtectedActionCompleted()
        #expect(store.hasCompletedFirstProtectedAction)
        #expect(store.incrementContentSaveCount() == 1)
        #expect(store.incrementContentSaveCount() == 2)
        #expect(store.incrementContentSaveCount() == 3)
        #expect(store.contentSaveCountAfterFirstAction == 3)
    }
}

@Suite("Interstitial Ad high-intent preload policy evaluator")
struct InterstitialPreloadPolicyEvaluatorTests {
    private func eligibleContext(
        saveCount: Int = 1,
        isImminentTriggerSurface: Bool = false,
        now: Date = Date(timeIntervalSince1970: 1_800_500_000)
    ) -> InterstitialPreloadPolicyInput {
        InterstitialPreloadPolicyInput(
            isAdsEnabled: true,
            isEntitlementResolved: true,
            hasAdFreeAccess: false,
            isOnboardingActive: false,
            hasCompletedFirstProtectedAction: true,
            contentSaveCountAfterFirstAction: saveCount,
            isImminentTriggerSurface: isImminentTriggerSurface,
            lastFullScreenAdDismissedAt: now.addingTimeInterval(-120),
            now: now
        )
    }

    @Test func blocksPreloadBeforeFirstProtectedAction() {
        var ctx = eligibleContext(isImminentTriggerSurface: true)
        ctx.hasCompletedFirstProtectedAction = false
        #expect(InterstitialPreloadPolicyEvaluator.evaluate(ctx) == .skip(reason: "first_action_not_completed"))
    }

    @Test func preloadsOnlyImmediatelyBeforeEligibleSaveOrOnImminentSurface() {
        #expect(InterstitialPreloadPolicyEvaluator.evaluate(eligibleContext(saveCount: 0)) == .skip(reason: "next_save_not_eligible"))
        #expect(InterstitialPreloadPolicyEvaluator.evaluate(eligibleContext(saveCount: 1)) == .preload)
        #expect(InterstitialPreloadPolicyEvaluator.evaluate(eligibleContext(saveCount: 2)) == .skip(reason: "next_save_not_eligible"))
        #expect(InterstitialPreloadPolicyEvaluator.evaluate(eligibleContext(saveCount: 3)) == .preload)
        #expect(InterstitialPreloadPolicyEvaluator.evaluate(eligibleContext(saveCount: 0, isImminentTriggerSurface: true)) == .preload)
    }

    @Test func suppressesPreloadDuringCooldownUntilLeadWindow() {
        let now = Date(timeIntervalSince1970: 1_800_500_000)
        var ctx = eligibleContext(saveCount: 1, now: now)
        // 74s elapsed -> 16s remaining (> 15s lead window): skip to avoid wasted requests.
        ctx.lastFullScreenAdDismissedAt = now.addingTimeInterval(-74)
        #expect(InterstitialPreloadPolicyEvaluator.evaluate(ctx) == .skip(reason: "cooldown_active"))

        // 75s elapsed -> 15s remaining (within lead window): allow preload so ad is ready on time.
        ctx.lastFullScreenAdDismissedAt = now.addingTimeInterval(-75)
        #expect(InterstitialPreloadPolicyEvaluator.evaluate(ctx) == .preload)
    }

    @Test func blocksAdFreeAndOnboardingPreloads() {
        var ctx = eligibleContext()
        ctx.hasAdFreeAccess = true
        #expect(InterstitialPreloadPolicyEvaluator.evaluate(ctx) == .skip(reason: "ad_free_entitlement"))

        ctx = eligibleContext()
        ctx.isOnboardingActive = true
        #expect(InterstitialPreloadPolicyEvaluator.evaluate(ctx) == .skip(reason: "onboarding_active"))
    }
}

@Suite("Live Activity foreground guard and payload budget", .serialized)
@MainActor
struct LiveActivityGuardTests {
    @Test func startDefersWhenAppIsNotForegroundActive() async {
        // A Live Activity left running on a real device (e.g. by UI tests) sends
        // start() down the update path; end it so this test sees a clean state.
        if #available(iOS 16.2, *) {
            for activity in Activity<GlanceDashboardAttributes>.activities {
                await activity.end(nil, dismissalPolicy: .immediate)
            }
        }
        let suite = "test.liveactivity.fg.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let store = AppGroupStore(suiteName: suite)
        let service = LiveActivityService(
            store: store,
            applicationStateProvider: { .background },
            activitiesEnabledProvider: { true }
        )
        let snapshot = DashboardComposer(strings: .current).compose(
            cards: [],
            selectedDate: Date(),
            settings: LockScreenSettings(),
            privacyMode: .full,
            now: Date()
        )

        do {
            try await service.start(snapshot: snapshot, isPro: false)
            Issue.record("Expected deferredUntilForeground when app is not .active")
        } catch let error as LiveActivityService.LiveActivityError {
            #expect(error == .deferredUntilForeground)
            #expect(service.hasPendingStartRequest)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func startRoutesToWidgetFallbackWhenActivitiesAreDisabled() async {
        let suite = "test.liveactivity.disabled.\(UUID().uuidString)"
        defer { UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite) }
        let store = AppGroupStore(suiteName: suite)
        let service = LiveActivityService(
            store: store,
            applicationStateProvider: { .active },
            activitiesEnabledProvider: { false }
        )
        let snapshot = DashboardComposer(strings: .current).compose(
            cards: [],
            selectedDate: Date(),
            settings: LockScreenSettings(),
            privacyMode: .full,
            now: Date()
        )

        #expect(!service.isSupportedAndEnabled)
        do {
            try await service.start(snapshot: snapshot, isPro: false)
            Issue.record("Expected disabledInSettings when Live Activities are disabled")
        } catch let error as LiveActivityService.LiveActivityError {
            #expect(error == .disabledInSettings)
            #expect(error.requiresWidgetFallback)
            #expect(!service.hasPendingStartRequest)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func contentStateSanitizerEnforces4KBBudget() {
        let longText = String(repeating: "가나다라마바사아자차카타파하", count: 400)
        let todos = (0..<20).map { GlanceTodoState(id: "todo-\($0)", text: "Task \($0): \(longText)", isDone: false) }
        let memos = (0..<10).map { GlanceMemoState(id: "memo-\($0)", title: longText, bodyPreview: longText) }
        let state = DashboardActivityState(
            calendarTitle: longText,
            calendarText: longText,
            itemDateIds: (1...60).map { String(format: "2026-12-%02d", $0) },
            todayTitle: longText,
            todayText: longText,
            memoTitle: longText,
            memoText: longText,
            memoItems: memos,
            todoItems: todos,
            doneCount: 0,
            totalCount: 20,
            ddayMemo: longText
        )

        let sanitized = state.sanitizedForLiveActivity()
        #expect(sanitized.encodedByteCount() <= DashboardActivityState.maxPayloadBytes)
        #expect(sanitized.encodedByteCount() < 4_096)
    }
}

@Suite("Monetization & Ad Analytics full event contract", .serialized)
@MainActor
struct MonetizationAnalyticsContractTests {
    @Test func allFourAdFormatsLogWithWithin25Parameters() {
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
        service.appOpenAdSkipped(reason: "cooldown_90s")

        service.interstitialAdRequest(requestId: "in1", consentState: 3)
        service.interstitialAdLoaded(requestId: "in1", loadDurationMs: 280, adapterName: "GADMAdapterGoogle", consentState: 3)
        service.interstitialAdLoadFailed(requestId: "in2", loadDurationMs: 850, errorCode: 1, errorDomain: "com.google.admob", reason: "no_fill", consentState: 3)
        service.interstitialAdShowAttempt(entryPoint: "template_applied", requestId: "in1", adapterName: "GADMAdapterGoogle")
        service.interstitialAdShowFailed(entryPoint: "template_applied", requestId: "in1", errorCode: 5, errorDomain: "com.google.admob", reason: "can_present_failed")
        service.interstitialAdImpression(entryPoint: "template_applied", requestId: "in1", adapterName: "GADMAdapterGoogle")
        service.interstitialAdPaid(entryPoint: "template_applied", requestId: "in1", value: 0.012, currency: "USD", precision: 2, adapterName: "GADMAdapterGoogle")
        service.interstitialAdDismissed(entryPoint: "template_applied", requestId: "in1", impressionRecorded: true)
        service.interstitialAdSkipped(entryPoint: "content_saved", reason: "save_interval_not_reached")

        service.bannerAdLoaded(requestId: "bn1", adapterName: "GADMAdapterGoogle")
        service.bannerAdLoadFailed(requestId: "bn2", errorCode: 1, errorDomain: "com.google.admob", reason: "no_fill")
        service.bannerAdImpression(requestId: "bn1", adapterName: "GADMAdapterGoogle")
        service.bannerAdPaid(requestId: "bn1", value: 0.001, currency: "USD", precision: 2, adapterName: "GADMAdapterGoogle")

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
            "interstitial_ad_request", "interstitial_ad_loaded", "interstitial_ad_load_failed",
            "interstitial_ad_show_attempt", "interstitial_ad_show_failed", "interstitial_ad_impression",
            "interstitial_ad_paid", "interstitial_ad_dismissed", "interstitial_ad_skipped",
            "banner_ad_loaded", "banner_ad_load_failed", "banner_ad_impression", "banner_ad_paid",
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
