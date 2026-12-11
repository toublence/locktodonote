import Foundation
import Testing
@testable import LockTodoNoteShared

@Suite("Rewarded Ad Pass & unified entitlement", .serialized)
struct RewardedAdPassTests {
    private func makeSuite() -> (AppGroupStore, String) {
        let suite = "test.adpass.\(UUID().uuidString)"
        return (AppGroupStore(suiteName: suite), suite)
    }

    private func cleanUp(_ suite: String) {
        UserDefaults(suiteName: suite)?.removePersistentDomain(forName: suite)
    }

    // MARK: - Grant, Persistence, Expiry & Unlimited Renewal

    @Test func grantPersists24HoursAndSurvivesRelaunch() {
        let (store, suite) = makeSuite()
        defer { cleanUp(suite) }

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let passStore = RewardedAdPassStore(store: store)
        let outcome = passStore.grant(rewardToken: "tok-1", now: t0, monotonicNow: 100, bootID: "boot-a")
        guard case .granted(let isRenewal, let expiresAt, let grantCount) = outcome else {
            Issue.record("Expected initial grant, got \(outcome)")
            return
        }
        #expect(!isRenewal)
        #expect(grantCount == 1)
        #expect(expiresAt == t0.addingTimeInterval(24 * 3600))

        // Simulate app relaunch with fresh store instance.
        let relaunched = RewardedAdPassStore(store: AppGroupStore(suiteName: suite))
        let state1h = relaunched.state(at: t0.addingTimeInterval(3600), monotonicNow: 3700, bootID: "boot-a")
        #expect(state1h.isActive)
        #expect(state1h.remainingSeconds == 23 * 3600)

        // Exactly at expiry -> inactive.
        let stateExp = relaunched.state(at: t0.addingTimeInterval(24 * 3600), monotonicNow: 100 + 24 * 3600, bootID: "boot-a")
        #expect(!stateExp.isActive)
        #expect(stateExp.remainingSeconds == 0)
    }

    @Test func duplicateTokenAndActiveStackingAreRejected() {
        let (store, suite) = makeSuite()
        defer { cleanUp(suite) }

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let passStore = RewardedAdPassStore(store: store)
        _ = passStore.grant(rewardToken: "same-token", now: t0, monotonicNow: 10, bootID: "boot-a")

        // Duplicate callback with same token.
        let dup = passStore.grant(rewardToken: "same-token", now: t0.addingTimeInterval(5), monotonicNow: 15, bootID: "boot-a")
        #expect(dup == .duplicateRewardToken)

        // Different token while pass is still active cannot stack.
        let stacked = passStore.grant(rewardToken: "other-token", now: t0.addingTimeInterval(600), monotonicNow: 610, bootID: "boot-a")
        if case .alreadyActive(let expiresAt) = stacked {
            #expect(expiresAt == t0.addingTimeInterval(24 * 3600))
        } else {
            Issue.record("Expected alreadyActive, got \(stacked)")
        }
    }

    @Test func unlimitedRenewalsWorkAfterExpiryAndMarkIsRenewal() {
        let (store, suite) = makeSuite()
        defer { cleanUp(suite) }

        let passStore = RewardedAdPassStore(store: store)
        var cursor = Date(timeIntervalSince1970: 1_800_000_000)
        var mono: TimeInterval = 1_000

        for i in 1...5 {
            let outcome = passStore.grant(
                rewardToken: "tok-\(i)",
                now: cursor,
                monotonicNow: mono,
                bootID: "boot-a"
            )
            guard case .granted(let isRenewal, _, let grantCount) = outcome else {
                Issue.record("Expected grant #\(i), got \(outcome)")
                return
            }
            #expect(isRenewal == (i > 1))
            #expect(grantCount == i)
            cursor = cursor.addingTimeInterval(24 * 3600 + 60)
            mono += 24 * 3600 + 60
        }
        #expect(passStore.state(at: cursor, monotonicNow: mono, bootID: "boot-a").grantCount == 5)
    }

    // MARK: - Clock Rollback & Timezone Invariance

    @Test func backwardWallClockManipulationCannotExtendPass() {
        let (store, suite) = makeSuite()
        defer { cleanUp(suite) }

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let passStore = RewardedAdPassStore(store: store)
        _ = passStore.grant(rewardToken: "tok-clock", now: t0, monotonicNow: 1_000, bootID: "boot-1")

        // Advance normally by 12 hours, updating high-water wall clock.
        let t12 = t0.addingTimeInterval(12 * 3600)
        passStore.observeClock(now: t12)
        #expect(passStore.state(at: t12, monotonicNow: 1_000 + 12 * 3600, bootID: "boot-1").isActive)

        // User rewinds system clock by 20 hours, but 25 monotonic hours have elapsed.
        let rewoundClock = t0.addingTimeInterval(5 * 3600)
        let elapsedMono: TimeInterval = 1_000 + 25 * 3600
        let tamperedState = passStore.state(at: rewoundClock, monotonicNow: elapsedMono, bootID: "boot-1")
        #expect(!tamperedState.isActive)
        #expect(tamperedState.clockRollbackDetected)
    }

    @Test func highWaterWallClockSurvivesRebootAndBlocksRewindAfterExpiry() {
        let (store, suite) = makeSuite()
        defer { cleanUp(suite) }

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let passStore = RewardedAdPassStore(store: store)
        _ = passStore.grant(rewardToken: "tok-reboot", now: t0, monotonicNow: 500, bootID: "boot-1")

        // Observed past expiration on boot-1 -> high-water clock records post-expiry UTC timestamp.
        let t25 = t0.addingTimeInterval(25 * 3600)
        passStore.observeClock(now: t25)
        #expect(!passStore.state(at: t25, monotonicNow: 500 + 25 * 3600, bootID: "boot-1").isActive)

        // Device reboots (new bootID) AND user rewinds clock to t0 + 1h.
        // High-water UTC timestamp still proves expiration already passed.
        let rewound = passStore.state(at: t0.addingTimeInterval(3600), monotonicNow: 60, bootID: "boot-2")
        #expect(!rewound.isActive)
        #expect(rewound.clockRollbackDetected)
    }

    @Test func expirationReportingFiresOncePerGrant() {
        let (store, suite) = makeSuite()
        defer { cleanUp(suite) }

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let passStore = RewardedAdPassStore(store: store)
        _ = passStore.grant(rewardToken: "tok-exp", now: t0, monotonicNow: 100, bootID: "boot-a")

        // Not expired yet -> hasExpiredUnreported is false.
        let active = passStore.state(at: t0.addingTimeInterval(1000), monotonicNow: 1100, bootID: "boot-a")
        #expect(!active.hasExpiredUnreported)

        // Expired -> hasExpiredUnreported is true until marked reported.
        let tExpired = t0.addingTimeInterval(24 * 3600 + 10)
        let expired1 = passStore.state(at: tExpired, monotonicNow: 100 + 24 * 3600 + 10, bootID: "boot-a")
        #expect(expired1.hasExpiredUnreported)
        passStore.markExpirationReported()

        let expired2 = passStore.state(at: tExpired.addingTimeInterval(60), monotonicNow: 100 + 24 * 3600 + 70, bootID: "boot-a")
        #expect(!expired2.hasExpiredUnreported)
    }

    // MARK: - Unified Tier Semantics (Free vs Ad Pass vs Paid Pro vs Legacy Starter Trial)

    @Test func adPassUnlocksProFeaturesWithoutRemovingAds() {
        let (store, suite) = makeSuite()
        defer { cleanUp(suite) }

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let passStore = RewardedAdPassStore(store: store)
        _ = passStore.grant(rewardToken: "tok-tier", now: t0, monotonicNow: 10, bootID: "boot-a")

        let entitlement = SharedEntitlementResolver.resolve(
            from: store,
            now: t0.addingTimeInterval(600),
            monotonicNow: 610,
            bootID: "boot-a"
        )
        #expect(entitlement.hasProFeatures)
        #expect(!entitlement.isPro, "Entitlement.isPro tracks verified paid/StoreKit access only")
        #expect(entitlement.hasAdPass)
        #expect(!entitlement.hasPaidEntitlement)
        #expect(!entitlement.hasAdFreeAccess)
        #expect(!entitlement.canWatchRewardedAd)
        #expect(entitlement.accessTier == .adPass)
        #expect(entitlement.entitlementStateLabel == "ad_pass")
    }

    @Test func paidProTakesPriorityOverActiveAdPassAndRemovesAllAds() {
        let (store, suite) = makeSuite()
        defer { cleanUp(suite) }

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        _ = RewardedAdPassStore(store: store).grant(rewardToken: "tok-paid", now: t0, monotonicNow: 10, bootID: "boot-a")

        let paid = Entitlement(
            isPro: true,
            productId: ProductIdentifiers.yearlyCorrected,
            purchasedAt: t0,
            expirationDate: t0.addingTimeInterval(365 * 86_400),
            source: "storekit"
        )
        store.defaults?.set(paid.cachedJSON, forKey: FlutterPreferenceKeys.purchaseState)

        let resolved = SharedEntitlementResolver.resolve(
            from: store,
            now: t0.addingTimeInterval(60),
            monotonicNow: 70,
            bootID: "boot-a"
        )
        #expect(resolved.hasPaidEntitlement)
        #expect(resolved.hasProFeatures)
        #expect(resolved.hasAdFreeAccess)
        #expect(!resolved.hasAdPass, "Paid entitlement takes priority over Ad Pass")
        #expect(!resolved.canWatchRewardedAd)
        #expect(resolved.accessTier == .paidPro)
        #expect(resolved.entitlementStateLabel == "paid_yearly")
    }

    @Test func legacyStarterTrialRemainsAdFreeUntilItsStoredExpiry() {
        let (store, suite) = makeSuite()
        defer { cleanUp(suite) }

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        store.defaults?.set(
            FlutterDate.utcString(from: t0.addingTimeInterval(3 * 86_400)),
            forKey: SharedEntitlementResolver.starterTrialExpiresKey
        )

        let active = SharedEntitlementResolver.resolve(from: store, now: t0)
        #expect(active.hasStarterTrial)
        #expect(active.hasProFeatures)
        #expect(active.hasAdFreeAccess)
        #expect(!active.canWatchRewardedAd)

        let expired = SharedEntitlementResolver.resolve(from: store, now: t0.addingTimeInterval(4 * 86_400))
        #expect(!expired.hasStarterTrial)
        #expect(!expired.hasProFeatures)
        #expect(!expired.hasAdFreeAccess)
        #expect(expired.canWatchRewardedAd)
    }

    // MARK: - Free 1-Button Photo Quick Action & Data Preservation

    @Test func photoQuickActionProjectsOneInstantButtonWhenFreeAndRestoresAllOnPro() {
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let config = PhotoQuickActionConfig(
            buttons: [
                PhotoQuickActionButton(id: "b1", title: "Water", mode: .instantComplete, dailyGoal: 8, remindAfterMinutes: 120),
                PhotoQuickActionButton(id: "b2", title: "Read", mode: .timerRecord, dailyGoal: 30, remindAfterMinutes: 180),
                PhotoQuickActionButton(id: "b3", title: "Walk", mode: .instantComplete),
            ],
            title: "My Routine",
            anchorDate: now.addingTimeInterval(-10 * 86_400)
        )

        let freeState = PhotoQuickActionResolver.activityState(
            config: config,
            cards: [],
            pending: [],
            timer: nil,
            records: [],
            now: now,
            hasProFeatures: false
        )
        #expect(freeState.buttons.count == 1)
        #expect(freeState.buttons[0].id == "b1")
        #expect(freeState.buttons[0].mode == PhotoQuickActionMode.instantComplete.rawValue)
        #expect(freeState.buttons[0].dailyGoal == nil)
        #expect(freeState.title == nil)
        #expect(freeState.anchorDate == nil)

        // All stored buttons/header/goals remain intact and immediately return on Pro / Ad Pass!
        let proState = PhotoQuickActionResolver.activityState(
            config: config,
            cards: [],
            pending: [],
            timer: nil,
            records: [],
            now: now,
            hasProFeatures: true
        )
        #expect(proState.buttons.count == 3)
        #expect(proState.buttons[0].dailyGoal == 8)
        #expect(proState.buttons[1].mode == PhotoQuickActionMode.timerRecord.rawValue)
        #expect(proState.title == "My Routine")
        #expect(proState.anchorDate != nil)
    }

    @Test func proSettingsPreservationStoreRoundTripsWithoutLosingUserPreferences() {
        let (store, suite) = makeSuite()
        defer { cleanUp(suite) }

        let preservation = ProSettingsPreservationStore(store: store)
        preservation.savedTemplate = .ddayMemo
        preservation.savedColorThemeRawValue = "ocean"

        let reloaded = ProSettingsPreservationStore(store: AppGroupStore(suiteName: suite))
        #expect(reloaded.savedTemplate == .ddayMemo)
        #expect(reloaded.savedColorThemeRawValue == "ocean")

        reloaded.savedTemplate = nil
        reloaded.savedColorThemeRawValue = nil
        #expect(reloaded.savedTemplate == nil)
        #expect(reloaded.savedColorThemeRawValue == nil)
    }

    @Test func smartLockScreenScheduleHonorsActiveAdPassAndFallsBackOnExpiry() {
        let (store, suite) = makeSuite()
        defer { cleanUp(suite) }

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let profile = LayoutProfile(id: UUID(), name: "Work", settings: LockScreenSettings(template: .memoTodo), colorTheme: "ocean")
        let rule = SmartLockScreenRule(
            name: "All Day",
            profileID: profile.id,
            weekdays: [1, 2, 3, 4, 5, 6, 7],
            startMinute: 0,
            endMinute: 23 * 60 + 59,
            isEnabled: true
        )
        let schedule = SmartLockScreenSchedule(isEnabled: true, rules: [rule])
        store.defaults?.set(Entitlement.none.cachedJSON, forKey: FlutterPreferenceKeys.purchaseState)

        let freeEntitlement = SharedEntitlementResolver.resolve(from: store, now: t0)
        #expect(schedule.activeRule(at: t0, isPro: freeEntitlement.hasProFeatures, profiles: [profile]) == nil)

        // Grant Ad Pass -> rule activates via SharedEntitlementResolver!
        _ = RewardedAdPassStore(store: store).grant(rewardToken: "tok-smart", now: t0, monotonicNow: 10, bootID: "boot-a")
        let adPassEntitlement = SharedEntitlementResolver.resolve(
            from: store,
            now: t0.addingTimeInterval(60),
            monotonicNow: 70,
            bootID: "boot-a"
        )
        #expect(schedule.activeRule(at: t0.addingTimeInterval(60), isPro: adPassEntitlement.hasProFeatures, profiles: [profile])?.id == rule.id)
    }

    // MARK: - Per-Template Rewarded Ad Pass & Build-Configuration Duration

    @Test func buildConfigurationDurationIs60sInDebugAnd24hInRelease() {
        #if DEBUG
        #expect(RewardedAdPassPolicy.durationSeconds == 60)
        #expect(RewardedAdPassPolicy.isDebugShortDuration == true)
        #else
        #expect(RewardedAdPassPolicy.durationSeconds == 24 * 60 * 60)
        #expect(RewardedAdPassPolicy.isDebugShortDuration == false)
        #endif
    }

    @Test func templateAUnlockDoesNotUnlockTemplateBOrOtherProFeatures() {
        let (store, suite) = makeSuite()
        defer { cleanUp(suite) }

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let templateStore = TemplateAdPassStore(store: store)
        let outcome = templateStore.grant(
            for: .ddayMemo,
            rewardToken: "tpl-a-1",
            now: t0,
            monotonicNow: 100,
            bootID: "boot-1"
        )
        guard case .granted(let isRenewal, let expiresAt, let count) = outcome else {
            Issue.record("Expected grant for template A, got \(outcome)")
            return
        }
        #expect(!isRenewal)
        #expect(count == 1)
        #expect(expiresAt == t0.addingTimeInterval(RewardedAdPassPolicy.durationSeconds))

        let entitlement = SharedEntitlementResolver.resolve(
            from: store,
            now: t0.addingTimeInterval(10),
            monotonicNow: 110,
            bootID: "boot-1"
        )
        // Template A is unlocked
        #expect(entitlement.canUse(template: .ddayMemo))
        #expect(entitlement.canUse(.ddayMemoTemplate))
        #expect(!entitlement.canWatchRewardedAd(for: .ddayMemo))
        // Template B and other Pro features stay locked
        #expect(!entitlement.canUse(template: .memoTodo))
        #expect(!entitlement.canUse(.memoTodoTemplate))
        #expect(!entitlement.canUse(template: .imageTodo))
        #expect(!entitlement.canUsePhotoQuickActionsPro)
        #expect(!entitlement.canUse(.themes))
        #expect(!entitlement.canUse(.smartLockScreen))
        #expect(!entitlement.canUse(.appleReminders))
        #expect(!entitlement.canUse(.unlimitedShortcuts))
        #expect(entitlement.canWatchRewardedAd(for: .memoTodo))
        #expect(!entitlement.hasAdFreeAccess)
    }

    @Test func templateAAndBHaveIndependentPassesExpiryAndUnlimitedRenewals() {
        let (store, suite) = makeSuite()
        defer { cleanUp(suite) }

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let templateStore = TemplateAdPassStore(store: store)

        // Grant A (60s) at t0, grant B (60s) at t0 + 25s.
        _ = templateStore.grant(for: .ddayMemo, rewardToken: "tok-a1", duration: 60, now: t0, monotonicNow: 100, bootID: "boot-1")
        _ = templateStore.grant(for: .memoTodo, rewardToken: "tok-b1", duration: 60, now: t0.addingTimeInterval(25), monotonicNow: 125, bootID: "boot-1")

        // Relaunch check at t0 + 30s: A has 30s left, B has 55s left.
        let relaunched = TemplateAdPassStore(store: AppGroupStore(suiteName: suite))
        let stateA30 = relaunched.state(for: .ddayMemo, at: t0.addingTimeInterval(30), monotonicNow: 130, bootID: "boot-1")
        let stateB30 = relaunched.state(for: .memoTodo, at: t0.addingTimeInterval(30), monotonicNow: 130, bootID: "boot-1")
        #expect(stateA30.isActive && stateA30.remainingSeconds == 30)
        #expect(stateB30.isActive && stateB30.remainingSeconds == 55)

        // Background expiry at t0 + 61s: A is expired & locked, B still has 24s left!
        let ent61 = SharedEntitlementResolver.resolve(
            from: AppGroupStore(suiteName: suite),
            now: t0.addingTimeInterval(61),
            monotonicNow: 161,
            bootID: "boot-1"
        )
        #expect(!ent61.canUse(template: .ddayMemo))
        #expect(ent61.canUse(template: .memoTodo))
        #expect(ent61.canWatchRewardedAd(for: .ddayMemo))
        #expect(!ent61.canWatchRewardedAd(for: .memoTodo))

        // Unlimited renewal of A after expiry
        let renew = relaunched.grant(for: .ddayMemo, rewardToken: "tok-a2", duration: 60, now: t0.addingTimeInterval(62), monotonicNow: 162, bootID: "boot-1")
        guard case .granted(let isRenewal, _, let grantCount) = renew else {
            Issue.record("Expected renewal of template A, got \(renew)")
            return
        }
        #expect(isRenewal)
        #expect(grantCount == 2)
    }

    @Test func photoQuickActionsTemplatePassUnlocksOnlyPhotoQuickActionsAndPreservesDataOnExpiry() {
        let (store, suite) = makeSuite()
        defer { cleanUp(suite) }

        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        let templateStore = TemplateAdPassStore(store: store)
        _ = templateStore.grant(for: .photoQuickActions, rewardToken: "tok-pqa", duration: 60, now: t0, monotonicNow: 100, bootID: "boot-1")

        let active = SharedEntitlementResolver.resolve(from: store, now: t0.addingTimeInterval(10), monotonicNow: 110, bootID: "boot-1")
        #expect(active.canUsePhotoQuickActionsPro)
        #expect(!active.canUse(template: .ddayMemo))
        #expect(!active.hasProFeatures)

        let expired = SharedEntitlementResolver.resolve(from: store, now: t0.addingTimeInterval(65), monotonicNow: 165, bootID: "boot-1")
        #expect(!expired.canUsePhotoQuickActionsPro)
    }
}
