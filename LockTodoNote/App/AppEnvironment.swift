import SwiftUI
import StoreKit
import UIKit
import WidgetKit
import LockTodoNoteShared
#if canImport(Darwin)
import Darwin
#endif

/// Wires the stores together and runs one-time launch work.
///
/// Migration happens here, synchronously, before the first view is built: a
/// view that renders an empty card list because migration had not finished yet
/// would look exactly like data loss to an upgrading user.
@MainActor
final class AppEnvironment: ObservableObject {
    let cardStore: CardStore
    let themeStore: ThemeStore
    let settingsStore: LockScreenSettingsStore
    let liveActivity: LiveActivityService
    let purchases: PurchaseService
    let analytics: AnalyticsService
    let ads: AdService
    let notifications: NotificationService
    let reviewCoordinator: ReviewRequestCoordinator
    let dashboard: DashboardCoordinator
    let links: LinkStore
    let smartLockScreen: SmartLockScreenService
    let lockScreenSchedule: SmartLockScreenStore
    let layoutProfiles: LayoutProfileStore
    let reminderSync: ReminderSyncService
    let appGroup: AppGroupStore

    @Published private(set) var migrationOutcome: FlutterDataMigrator.Outcome?
    @Published var pendingDeepLink: DeepLink? {
        didSet { ads.setDeepLinkPending(pendingDeepLink != nil) }
    }
    /// Migrated users carry their completed flag across, so onboarding shows
    /// only to genuinely new installs.
    @Published var needsOnboarding: Bool = false {
        didSet { ads.setOnboardingActive(needsOnboarding) }
    }
    /// Capture is presented from one place only. Nesting a sheet inside a tab
    /// while `TabView` also owns one means the inner sheet never appears.
    @Published var quickAddRequest: QuickAddRequest? {
        didSet { ads.setCaptureOrEditorActive(quickAddRequest != nil || memoEditorRequest != nil) }
    }
    @Published var paywallRequest: PaywallRequest? {
        didSet { ads.setPaywallActive(paywallRequest != nil || isProInfoPresented) }
    }
    @Published var showShortcutLimitPrompt = false
    @Published var isProInfoPresented = false {
        didSet { ads.setPaywallActive(paywallRequest != nil || isProInfoPresented) }
    }
    @Published var memoEditorRequest: Card? {
        didSet { ads.setCaptureOrEditorActive(quickAddRequest != nil || memoEditorRequest != nil) }
    }
    @Published var deepLinkError: String?
    @Published var showReminderSuggestion = false
    @Published var showProSuggestion = false
    @Published private(set) var isWidgetInstalled = false
    @Published private(set) var isLockScreenWidgetInstalled = false
    @Published private(set) var widgetConfigurationKnown = false
    private var isCheckingWidgetConfiguration = false
    private(set) var pendingProPreview: ProPreviewDraft?
    private var pendingPurchaseContext: PendingPurchaseContext?
    private var latestEntrySource = "app"
    private let preservationStore: ProSettingsPreservationStore
    private static let pendingPurchaseKey = "locktodonote.purchase.pending_context.v2"
    private static let trialStartedTransactionKey = "locktodonote.analytics.trial_started_tx.v1"
    private static let trialConvertedTransactionKey = "locktodonote.analytics.trial_converted_tx.v1"
    private static let previousTrialKindKey = "locktodonote.analytics.previous_trial_kind.v1"

    /// UI tests need a predictable starting point. Guarded by a launch
    /// argument so it can never fire in a shipped build.
    static let uiTestResetArgument = "-uitest-reset"
    static let uiTestSkipOnboardingArgument = "-uitest-skip-onboarding"

    init(appGroup: AppGroupStore = AppGroupStore()) {
        self.appGroup = appGroup
        #if DEBUG
        DeviceQASupport.prepare(store: appGroup)
        #endif
        Self.resetForUITestsIfRequested(appGroup: appGroup)
        #if DEBUG
        DeviceQASupport.seedIfRequested(store: appGroup)
        #endif
        let outcome = FlutterDataMigrator(store: appGroup)?.migrateIfNeeded()
        self.migrationOutcome = outcome

        var nowProvider: () -> Date = Date.init
        #if DEBUG
        if DeviceQASupport.isEnabled { nowProvider = { DeviceQASupport.now } }
        #endif
        let cardStore = CardStore(nowProvider: nowProvider)
        let settingsStore = LockScreenSettingsStore(store: appGroup)
        let liveActivity = LiveActivityService(store: appGroup)
        let purchases = PurchaseService(store: appGroup)
        let analytics = AnalyticsService(store: appGroup)
        let notifications = NotificationService(store: appGroup)
        let reviewCoordinator = ReviewRequestCoordinator(store: appGroup)

        self.cardStore = cardStore
        self.themeStore = ThemeStore(store: appGroup)
        self.settingsStore = settingsStore
        self.liveActivity = liveActivity
        self.purchases = purchases
        self.analytics = analytics
        self.preservationStore = ProSettingsPreservationStore(store: appGroup)
        // Paid Pro, StoreKit free trials, and remaining legacy starter trials are ad-free.
        // Ad Pass unlocks Pro features while preserving the free App Open Ad policy.
        self.ads = AdService(
            analytics: analytics,
            store: appGroup,
            cachedHasAdFreeAccess: purchases.hasAdFreeAccess,
            cachedCanWatchRewardedAd: purchases.canWatchRewardedAd
        )
        self.notifications = notifications
        self.reviewCoordinator = reviewCoordinator
        self.links = LinkStore(store: appGroup)
        self.layoutProfiles = LayoutProfileStore(store: appGroup)
        self.lockScreenSchedule = SmartLockScreenStore(store: appGroup)
        self.reminderSync = ReminderSyncService(cardStore: cardStore, store: appGroup)
        let dashboard = DashboardCoordinator(
            cardStore: cardStore,
            settingsStore: settingsStore,
            liveActivity: liveActivity,
            entitlements: purchases,
            store: appGroup, nowProvider: nowProvider
        )
        self.dashboard = dashboard
        dashboard.analytics = analytics
        cardStore.analytics = analytics
        reminderSync.analytics = analytics
        self.smartLockScreen = SmartLockScreenService(dashboard: dashboard, store: appGroup)
        lockScreenSchedule.onChange = { [weak self] in self?.smartLockScreen.refresh() }
        layoutProfiles.onChange = { [weak self] in self?.smartLockScreen.refresh() }
        reviewCoordinator.attachAnalytics(analytics)
        analytics.reviewCoordinator = reviewCoordinator
        notifications.attachAnalytics(analytics)
        analytics.isPremium = purchases.hasPaidEntitlement
        analytics.entitlementState = purchases.entitlement.entitlementStateLabel
        analytics.trialType = Self.analyticsTrialType(for: purchases.entitlement)

        purchases.onEntitlementChanged = { [weak self] entitlement, transaction in
            guard let self else { return }
            Task { @MainActor in
                await self.entitlementDidChange(entitlement, transaction: transaction)
            }
        }
        purchases.onAdPassExpired = { [weak self] grantCount in
            self?.analytics.rewardedPassExpired(grantCount: grantCount)
        }
        purchases.onTemplateAdPassExpired = { [weak self] _, grantCount in
            guard let self else { return }
            self.analytics.rewardedPassExpired(grantCount: grantCount)
            _ = self.enforceOrRestoreProPreferences(self.purchases.entitlement)
            self.dashboard.publish()
        }
        purchases.onStoreKitBusyChanged = { [weak self] busy in
            self?.ads.setStoreKitTransactionActive(busy)
        }
        ads.onRewardEarned = { [weak self] template, rewardToken, entryPoint, adRequestId in
            guard let self else { return nil }
            return self.handleTemplateAdPassEarned(
                template: template,
                rewardToken: rewardToken,
                entryPoint: entryPoint,
                adRequestId: adRequestId
            )
        }

        cardStore.canConfigureAdvancedRepeat = { [weak purchases] in purchases?.isPro == true }
        cardStore.load()
        // Any edit anywhere republishes the Lock Screen.
        cardStore.onChange = { [weak self] in self?.dashboard.publish() }
        cardStore.onTodosAdded = { [weak self] added in
            guard let self else { return }
            let rule = self.lockScreenSchedule.schedule.activeRule(at: Date(), isPro: self.purchases.isPro,
                profiles: self.layoutProfiles.profiles)
            let visible = rule?.filteredCards(added) ?? added
            self.analytics.newTodoScope(total: added.flatMap(\.checklistItems).count,
                included: visible.flatMap(\.checklistItems).count, selected: rule?.todoSeriesIDs != nil)
        }
        settingsStore.onChange = { [weak self] in self?.dashboard.publish() }
        reminderSync.onSync = { [weak self] in
            guard let self else { return }
            await self.dashboard.updateLiveActivity()
            if UIApplication.shared.applicationState == .active && !self.needsOnboarding {
                await self.ensureLiveActivityStarted(reason: "apple_reminders_sync")
            }
        }
        analytics.record(migration: outcome)

        let defaults = appGroup.defaults
        let completed = defaults?.bool(forKey: FlutterPreferenceKeys.hasCompletedOnboarding) ?? false
        // Someone who already has cards has clearly used the app before, even
        // if the flag never got written.
        self.needsOnboarding = !completed && cardStore.cards.isEmpty
        self.ads.setOnboardingActive(self.needsOnboarding)
        self.ads.prepareColdLaunchIfEligible()
        if let data = defaults?.data(forKey: Self.pendingPurchaseKey),
           let envelope = try? JSONDecoder().decode(PendingPurchaseEnvelope.self, from: data) {
            pendingPurchaseContext = envelope.context
            pendingProPreview = envelope.preview?.draft(snapshot: dashboard.currentSnapshot())
        }
        setupDataChangeObserver()
    }

    deinit {
        #if canImport(Darwin)
        let name = CFNotificationName(AppGroupKeys.dataChangedNotificationName as CFString)
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            observer,
            name,
            nil
        )
        #endif
    }

    private func setupDataChangeObserver() {
        #if canImport(Darwin)
        let name = CFNotificationName(AppGroupKeys.dataChangedNotificationName as CFString)
        let observer = Unmanaged.passUnretained(self).toOpaque()
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDarwinNotifyCenter(),
            observer,
            { _, observer, _, _, _ in
                guard let observer else { return }
                let environment = Unmanaged<AppEnvironment>.fromOpaque(observer).takeUnretainedValue()
                Task { @MainActor in
                    environment.refreshFromBackgroundWork()
                }
            },
            name.rawValue,
            nil,
            .deliverImmediately
        )
        #endif
    }

    private static func resetForUITestsIfRequested(appGroup: AppGroupStore) {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains(uiTestResetArgument) else { return }

        if let url = appGroup.cardStoreURL {
            try? FileManager.default.removeItem(at: url)
        }
        if let defaults = appGroup.defaults {
            for key in defaults.dictionaryRepresentation().keys {
                defaults.removeObject(forKey: key)
            }
            if arguments.contains(uiTestSkipOnboardingArgument) {
                defaults.set(true, forKey: FlutterPreferenceKeys.hasCompletedOnboarding)
            }
            if DeviceQASupport.isEnabled {
                defaults.set(FlutterDataMigrator.currentVersion, forKey: AppGroupKeys.migrationVersion)
            }
        }
        #endif
    }

    func completeOnboarding(skipped: Bool = false) {
        appGroup.defaults?.set(true, forKey: FlutterPreferenceKeys.hasCompletedOnboarding)
        needsOnboarding = false
        dashboard.publish()
        Task { await ensureLiveActivityStarted(reason: "onboarding_complete") }
        guard !skipped,
              !purchases.hasProFeatures,
              triggers.claimOnboardingPaywall()
        else { return }
        // Hold off App Open Ads during the brief cover-dismiss transition into the onboarding paywall.
        ads.setPaywallActive(true)
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard let self else { return }
            guard !self.purchases.hasProFeatures, self.paywallRequest == nil else {
                self.ads.setPaywallActive(self.paywallRequest != nil || self.isProInfoPresented)
                return
            }
            self.requestPaywall(source: "onboarding_complete")
        }
    }

    private let triggers = MonetizationTriggers()

    func bootstrap() async {
        analytics.ensureInstallDate()
        reviewCoordinator.recordUsageDay()
        await purchases.refreshEntitlement()
        syncAnalyticsEntitlement(purchases.entitlement)
        ads.updateEntitlement(
            hasAdFreeAccess: purchases.hasAdFreeAccess,
            canWatchRewardedAd: purchases.canWatchRewardedAd,
            resolved: purchases.hasResolvedEntitlement
        )
        _ = await verifyWidgetInstallation()
        reminderSync.updateEntitlement(isPro: purchases.hasProFeatures)
        await reminderSync.synchronize()
        _ = enforceOrRestoreProPreferences(purchases.entitlement)
        await purchases.loadProducts()
        dashboard.refreshSelectionFromSharedDefaults()
        dashboard.publish()
        if !needsOnboarding {
            await ensureLiveActivityStarted()
        }
        analytics.flushQueuedEvents()
        analytics.appReturned(
            entrySource: latestEntrySource,
            activityState: liveActivity.state.analyticsName,
            hasTodayContent: hasContent(on: Date())
        )
        recordStaleActivityIfNeeded()
        checkLapsedTrialPaywall()
        consumeShortcutLimitSignal()
    }

    /// Record first Lock Screen activation and offer a gentle, dismissible soft
    /// Pro / Ad Pass card once after the user experiences core Lock Screen value.
    func offerPaywallAfterFirstLockScreenSuccess() async {
        analytics.tryCompleteActivation()
        analytics.firstLockScreenActivated(
            templateId: settingsStore.settings.template.rawValue,
            source: "app"
        )
        guard !purchases.hasProFeatures,
              triggers.claimFirstLockScreenSuccess(),
              triggers.allowsAutomaticPrompt()
        else { return }
        showProSuggestion = true
    }

    func checkLapsedTrialPaywall() {
        purchases.refreshTrialState()
        _ = enforceOrRestoreProPreferences(purchases.entitlement)
        // Expired Ad Pass or trial must never automatically launch an ad or blocking modal.
    }

    func recordPaywallDismissal() {
        triggers.recordPaywallDismissal()
    }

    func dismissProSuggestion() {
        showProSuggestion = false
        triggers.recordPaywallDismissal()
    }

    /// Called when a Shortcut capture is refused by the free daily limit.
    func offerPaywallForShortcutLimit() {
        guard !purchases.isPro else { return }
        requestPaywall(source: "shortcut_limit_reached")
    }

    func requestReviewIfEarned() {
        reviewCoordinator.evaluate(trigger: "live_activity_success")
    }

    private var isStartingLiveActivity = false

    /// Today should already be on the Lock Screen when the user opens the app.
    /// Failures remain non-blocking; the Today status card still explains how
    /// to enable Live Activities if iOS has disabled them.
    func ensureLiveActivityStarted(reason: String = "cold_launch") async {
        guard !needsOnboarding, !isStartingLiveActivity else { return }
        liveActivity.refreshState()
        guard !liveActivity.state.isRunning else { return }
        // Never repeatedly call Activity.request when Live Activities are disabled or unsupported.
        guard liveActivity.isSupportedAndEnabled else { return }
        // Defer automatic starts if the app is not currently foreground `.active`.
        guard liveActivity.isForegroundActive else {
            liveActivity.enqueuePendingStart(snapshot: dashboard.currentSnapshot(), isPro: purchases.isPro)
            return
        }
        // Re-entering the app starts the selected card, even after dismissal
        // or when a calendar/date card currently has no todos or memos.
        isStartingLiveActivity = true
        defer { isStartingLiveActivity = false }
        let requestId = UUID().uuidString
        analytics.liveActivityStartAttempt(
            requestId: requestId,
            source: "automatic",
            templateId: settingsStore.settings.template.rawValue,
            reason: reason
        )
        do {
            try await dashboard.startLiveActivity()
            let todos = cardStore.todoCards(on: Date()).flatMap(\.checklistItems)
            analytics.liveActivityStarted(
                taskCount: todos.count,
                remainingCount: todos.filter { !$0.isDone }.count,
                hasMemo: cardStore.pinnedMemo != nil,
                templateId: settingsStore.settings.template.rawValue,
                source: "automatic",
                requestId: requestId
            )
        } catch let error as LiveActivityService.LiveActivityError {
            if error == .deferredUntilForeground { return }
            analytics.liveActivityStartFailed(
                reason: error.analyticsReason,
                templateId: settingsStore.settings.template.rawValue,
                source: "automatic",
                requestId: requestId
            )
        } catch {
            analytics.liveActivityStartFailed(
                reason: "automatic_start_failed",
                templateId: settingsStore.settings.template.rawValue,
                source: "automatic",
                requestId: requestId
            )
        }
    }

    @discardableResult
    func verifyWidgetInstallation() async -> Bool {
        guard !isCheckingWidgetConfiguration else { return isWidgetInstalled }
        isCheckingWidgetConfiguration = true
        defer { isCheckingWidgetConfiguration = false }
        let result = await withCheckedContinuation { continuation in
            WidgetCenter.shared.getCurrentConfigurations { result in
                continuation.resume(returning: result)
            }
        }
        let configurations: [WidgetInfo]
        switch result {
        case .success(let widgets): configurations = widgets.filter { $0.kind == AppGroupKeys.widgetKind }
        case .failure(let error):
            widgetConfigurationKnown = false
            analytics.widgetConfigurationCheckFailed(code: (error as NSError).code)
            return isWidgetInstalled
        }
        let home = configurations.filter { $0.family == .systemMedium }.count
        let rectangular = configurations.filter { $0.family == .accessoryRectangular }.count
        let inline = configurations.filter { $0.family == .accessoryInline }.count
        let installed = !configurations.isEmpty
        widgetConfigurationKnown = true
        isLockScreenWidgetInstalled = rectangular + inline > 0
        analytics.widgetConfigurationsChecked(home: home, rectangular: rectangular, inline: inline)
        isWidgetInstalled = installed
        guard installed else { return false }
        let wasLockScreenConfirmed = appGroup.defaults?.bool(forKey: "widget.lock_screen.confirmed") ?? false
        appGroup.defaults?.set(true, forKey: AppGroupKeys.widgetInstallationConfirmed)
        appGroup.defaults?.removeObject(forKey: AppGroupKeys.widgetConfirmationPending)
        if isLockScreenWidgetInstalled && !wasLockScreenConfirmed {
            appGroup.defaults?.set(true, forKey: "widget.lock_screen.confirmed")
            analytics.widgetInstalledConfirmed(method: "os_configuration")
            analytics.firstLockScreenActivated(templateId: settingsStore.settings.template.rawValue, source: "widget")
        }
        return true
    }

    /// Re-reads the card file and drains extension queues. Called on every
    /// foreground because intents mutate shared state while the app is away.
    func refreshFromBackgroundWork() {
        reviewCoordinator.recordUsageDay()
        let result = cardStore.load()
        dashboard.refreshSelectionFromSharedDefaults()
        settingsStore.refreshFromSharedDefaults()
        purchases.refreshTrialState()
        syncAnalyticsEntitlement(purchases.entitlement)
        ads.updateEntitlement(
            hasAdFreeAccess: purchases.hasAdFreeAccess,
            canWatchRewardedAd: purchases.canWatchRewardedAd,
            resolved: purchases.hasResolvedEntitlement
        )
        _ = enforceOrRestoreProPreferences(purchases.entitlement)
        liveActivity.refreshState()
        recordStaleActivityIfNeeded()
        analytics.flushQueuedEvents()
        // Drains the share extension's queue so it cannot grow unbounded.
        links.load()

        _ = result
        dashboard.publish()
        analytics.appReturned(
            entrySource: latestEntrySource,
            activityState: liveActivity.state.analyticsName,
            hasTodayContent: hasContent(on: Date())
        )
        latestEntrySource = "app"
        Task {
            await ensureLiveActivityStarted(reason: "foreground_recovery")
            _ = await verifyWidgetInstallation()
            await purchases.refreshEntitlement()
            reminderSync.updateEntitlement(isPro: purchases.hasProFeatures)
            await reminderSync.synchronize()
        }
        consumeShortcutLimitSignal()
    }

    private func recordStaleActivityIfNeeded() {
        guard case .possiblyExpired = liveActivity.state else { return }
        guard !(appGroup.defaults?.bool(forKey: AppGroupKeys.liveActivityStaleLogged) ?? false) else { return }
        appGroup.defaults?.set(true, forKey: AppGroupKeys.liveActivityStaleLogged)
        analytics.liveActivityBecameStale()
    }

    func handle(_ url: URL) {
        guard let link = DeepLink(url: url) else { return }
        ads.setDeepLinkPending(true)
        pendingDeepLink = link
        if let source = link.source {
            latestEntrySource = source
            analytics.openedApp(from: source)
        }
    }

    func openCard(id: String) {
        guard let card = cardStore.card(id: id) else {
            deepLinkError = appString(
                localized: "deeplink.cardMissing",
                defaultValue: "That item is no longer available."
            )
            return
        }
        dashboard.selectExplicitDate(card.targetDateTime ?? card.createdAt)
        if card.type == .quickNote {
            memoEditorRequest = card
        }
    }

    func enableSuggestedReminder(morning: Bool) async {
        let kind = morning ? "morning" : "evening"
        analytics.reminderAction("accepted", kind: kind, source: "activation")
        let granted = await notifications.requestAuthorization()
        analytics.reminderAction(granted ? "permission_granted" : "permission_denied", kind: kind, source: "activation")
        guard granted else { return }
        if morning {
            notifications.settings.morningEnabled = true
        } else {
            notifications.settings.eveningEnabled = true
        }
        analytics.reminderAction("enabled", kind: kind, source: "activation")
    }

    func dismissReminderSuggestion() {
        analytics.reminderAction("dismissed", kind: "none", source: "activation")
    }

    /// A manual capture may replace the currently visible ordinary memo, but
    /// must not rewrite a scheduled layout's explicit memo selection.
    var newMemoIsExcludedByRule: Bool {
        activeCaptureRule?.memoCardIDs != nil
    }

    var newMemoReplacesDisplayedMemo: Bool {
        let rule = activeCaptureRule
        let settings = rule.flatMap { rule in
            layoutProfiles.profiles.first { $0.id == rule.profileID }?.settings
        } ?? settingsStore.settings
        return settings.selectsNewMemoForDisplay(allowedMemoIDs: rule?.memoCardIDs)
    }

    private var activeCaptureRule: SmartLockScreenRule? {
        lockScreenSchedule.schedule.activeRule(
            at: dashboard.today, isPro: purchases.isPro, profiles: layoutProfiles.profiles
        )
    }

    func requestQuickAdd(_ mode: QuickAddMode, date: Date = Date(), source: String = "app") {
        quickAddRequest = QuickAddRequest(mode: mode, date: date, source: source)
    }

    /// Shows the paywall. `source` becomes the `paywall_trigger` parameter, so
    /// the values must stay stable for the existing funnel.
    func requestPaywall(source: String, preview: ProPreviewDraft? = nil) {
        pendingProPreview = preview
        paywallRequest = PaywallRequest(source: source)
    }

    func setPendingProPreview(_ preview: ProPreviewDraft?) {
        pendingProPreview = preview
    }

    func registerPendingPurchase(
        productId: String,
        source: String,
        price: Decimal?,
        currency: String?,
        isTrial: Bool,
        previewTemplate: String?,
        attemptId: String
    ) {
        pendingPurchaseContext = PendingPurchaseContext(
            productId: productId,
            source: source,
            price: price,
            currency: currency,
            isTrial: isTrial,
            previewTemplate: previewTemplate,
            attemptId: attemptId
        )
        persistPendingPurchase()
    }

    private func entitlementDidChange(
        _ entitlement: Entitlement,
        transaction: StoreKit.Transaction?
    ) async {
        syncAnalyticsEntitlement(entitlement)
        reminderSync.updateEntitlement(isPro: entitlement.hasProFeatures)
        ads.updateEntitlement(
            hasAdFreeAccess: entitlement.hasAdFreeAccess,
            canWatchRewardedAd: entitlement.canWatchRewardedAd,
            resolved: purchases.hasResolvedEntitlement
        )
        _ = enforceOrRestoreProPreferences(entitlement)
        smartLockScreen.refresh()
        dashboard.publish()

        if let transaction, entitlement.hasPaidEntitlement {
            trackTrialLifecycleIfNeeded(entitlement: entitlement, transaction: transaction)
        }

        guard entitlement.hasPaidEntitlement, let context = pendingPurchaseContext else { return }
        if let transaction {
            let trialState: AnalyticsService.VerifiedTrialState
            if #available(iOS 17.2, *) {
                if transaction.offer == nil { trialState = .notTrial }
                else if let mode = transaction.offer?.paymentMode { trialState = mode == .freeTrial ? .freeTrial : .notTrial }
                else { trialState = .unknown }
            } else {
                // Do not replace missing signed offer evidence with UI eligibility.
                trialState = .unknown
            }
            analytics.purchaseVerifiedEnvironment(transaction.environment.rawValue, trialState: trialState)
        }
        analytics.purchaseCompleted(
            productId: transaction?.productID ?? context.productId,
            source: context.source,
            price: context.price,
            currency: context.currency,
            isTrial: context.isTrial,
            previewTemplate: context.previewTemplate,
            attemptId: context.attemptId
        )
        let application = await applyPendingProValue()
        let applicationResult: String
        switch application {
        case .nothingToApply: applicationResult = "not_requested"
        case .applied: applicationResult = application.succeeded ? "success" : "display_recovery_needed"
        case .failed: applicationResult = "failed"
        }
        analytics.purchaseApplication(trigger: context.source, result: applicationResult)
        if application.valueApplied, context.previewTemplate != nil {
            analytics.purchaseValueApplied(
                productId: context.productId,
                source: context.source,
                price: context.price,
                currency: context.currency,
                isTrial: context.isTrial,
                previewTemplate: context.previewTemplate,
                attemptId: context.attemptId
            )
        }
        pendingPurchaseContext = nil
        appGroup.defaults?.removeObject(forKey: Self.pendingPurchaseKey)
    }

    private func handleTemplateAdPassEarned(
        template: LockScreenTemplate,
        rewardToken: String,
        entryPoint: String,
        adRequestId: String
    ) -> (isRenewal: Bool, expiresAt: Date, restoredPreferences: Bool)? {
        let outcome = purchases.grantTemplateAdPass(for: template, rewardToken: rewardToken)
        guard case .granted(let isRenewal, let expiresAt, let grantCount) = outcome else {
            return nil
        }

        appGroup.defaults?.set("template_ad_pass", forKey: Self.previousTrialKindKey)
        syncAnalyticsEntitlement(purchases.entitlement)

        if isRenewal {
            analytics.rewardedPassRenewed(entryPoint: entryPoint, requestId: adRequestId, grantCount: grantCount)
        } else {
            analytics.rewardedPassGranted(entryPoint: entryPoint, requestId: adRequestId, grantCount: grantCount)
        }

        let restored = enforceOrRestoreProPreferences(purchases.entitlement)
        if restored.any {
            analytics.rewardedPassRestored(
                restoredTemplate: restored.template,
                restoredTheme: restored.theme,
                restoredPhotoActions: restored.photoActions
            )
        }

        // Apply any previewed template matching the unlocked template right away.
        if let preview = pendingProPreview, preview.template.adPassKey == template.adPassKey {
            Task { @MainActor [weak self] in
                _ = await self?.applyPendingProValue()
            }
        }

        showProSuggestion = false
        dashboard.publish()
        smartLockScreen.refresh()
        return (isRenewal: isRenewal, expiresAt: expiresAt, restoredPreferences: restored.any)
    }

    private func syncAnalyticsEntitlement(_ entitlement: Entitlement) {
        analytics.isPremium = entitlement.hasPaidEntitlement
        analytics.entitlementState = entitlement.entitlementStateLabel
        analytics.trialType = Self.analyticsTrialType(for: entitlement)
    }

    private static func analyticsTrialType(for entitlement: Entitlement) -> String {
        if entitlement.isStoreKitFreeTrial { return "storekit_free_trial" }
        if entitlement.hasAdPass { return "rewarded_ad_pass" }
        if entitlement.hasAnyTemplateAdPass { return "template_ad_pass" }
        if entitlement.hasStarterTrial { return "legacy_starter_trial" }
        if entitlement.temporaryTrialActive { return "temporary_pro_24h" }
        return "none"
    }

    private func trackTrialLifecycleIfNeeded(entitlement: Entitlement, transaction: StoreKit.Transaction) {
        guard let defaults = appGroup.defaults else { return }
        let txID = String(transaction.id)
        let originalID = String(transaction.originalID)
        let env = transaction.environment.rawValue.lowercased()

        if entitlement.isStoreKitFreeTrial {
            if defaults.string(forKey: Self.trialStartedTransactionKey) != txID {
                defaults.set(txID, forKey: Self.trialStartedTransactionKey)
                defaults.set("storekit_trial", forKey: Self.previousTrialKindKey)
                analytics.trialStarted(
                    productId: transaction.productID,
                    source: pendingPurchaseContext?.source ?? "paywall",
                    attemptId: pendingPurchaseContext?.attemptId
                )
            }
        } else if let previous = defaults.string(forKey: Self.previousTrialKindKey),
                  !previous.isEmpty,
                  defaults.string(forKey: Self.trialConvertedTransactionKey) != originalID {
            defaults.set(originalID, forKey: Self.trialConvertedTransactionKey)
            analytics.trialConverted(
                productId: transaction.productID,
                previousAccess: previous,
                environment: env
            )
        }
    }

    private struct RestoredPreferencesSummary {
        var template = false
        var theme = false
        var photoActions = false
        var any: Bool { template || theme || photoActions }
    }

    /// Safely transitions between Pro and Free display states without EVER deleting
    /// user records, photos, layouts, schedules, or settings, and restores saved
    /// Pro visual preferences when Pro or Ad Pass is renewed.
    @discardableResult
    private func enforceOrRestoreProPreferences(_ entitlement: Entitlement) -> RestoredPreferencesSummary {
        var restored = RestoredPreferencesSummary()
        let appGroup = self.appGroup

        // 1. Restore preserved template whenever THAT template becomes unlocked again
        //    (via Paid Pro, legacy global Ad Pass, or its own per-template Ad Pass).
        if let savedTemplate = preservationStore.savedTemplate,
           entitlement.canUse(template: savedTemplate),
           settingsStore.settings.template == .default,
           pendingProPreview == nil {
            settingsStore.settings.template = savedTemplate
            preservationStore.savedTemplate = nil
            restored.template = true
        }

        // 2. Restore preserved color theme only when global themes feature is unlocked.
        if entitlement.canUse(.themes),
           let savedThemeRaw = preservationStore.savedColorThemeRawValue,
           themeStore.colorTheme == .default {
            themeStore.colorTheme = AppColorTheme(fromStored: savedThemeRaw)
            preservationStore.savedColorThemeRawValue = nil
            restored.theme = true
        }

        // 3. Track Photo Quick Actions restoration when Photo Quick Actions Pro unlocks.
        if entitlement.canUsePhotoQuickActionsPro {
            let photoConfig = PhotoQuickActionStore(store: appGroup).loadConfig()
            let hasProPhotoConfig = photoConfig.buttons.count > PhotoQuickActionResolver.freeMaxButtons
                || photoConfig.buttons.contains(where: { $0.mode == .timerRecord || $0.dailyGoal != nil || $0.remindAfterMinutes != nil })
                || photoConfig.title != nil
                || photoConfig.anchorDate != nil
            if hasProPhotoConfig {
                restored.photoActions = true
            }
        }

        // 4. Safe display fallback for expired preferences: preserve before switching, never delete data.
        if !entitlement.canUse(.themes), themeStore.colorTheme != .default {
            preservationStore.savedColorThemeRawValue = themeStore.colorTheme.rawValue
            themeStore.colorTheme = .default
        }
        if !entitlement.canUse(template: settingsStore.settings.template) {
            preservationStore.savedTemplate = settingsStore.settings.template
            settingsStore.settings.template = .default
        }

        Task { await PhotoQuickReminderScheduler.reschedule(store: appGroup) }
        return restored
    }

    @discardableResult
    func applyPendingProValue() async -> ProValueApplicationResult {
        guard let draft = pendingProPreview else { return .nothingToApply }
        let resolved = draft.template.resolvedTemplate(
            for: settingsStore.settings.selectedContentSection
        )
        guard purchases.canUse(template: resolved) else {
            return .failed(reason: "template_locked")
        }
        if let imageData = draft.imageData {
            do {
                let imageStore = LockScreenImageStore(store: appGroup)
                let fileName = try imageStore.save(
                    imageData: imageData,
                    replacing: nil
                )
                if resolved == .imageTodo {
                    settingsStore.settings.imageTodoFileName = fileName
                } else if resolved == .imageMemo {
                    settingsStore.settings.imageMemoFileName = fileName
                }
                settingsStore.settings.imageFileName = fileName
            } catch {
                return .failed(reason: "image_save_failed")
            }
        }
        if resolved == .ddayMemo {
            settingsStore.settings.ddayTitle = draft.ddayTitle?.trimmingCharacters(in: .whitespacesAndNewlines)
            settingsStore.settings.ddayTargetDate = draft.ddayDate
            settingsStore.settings.ddayMemo = draft.ddayMemo?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        settingsStore.settings.template = resolved
        analytics.templateChanged(resolved.rawValue)
        liveActivity.refreshState()
        dashboard.publish()
        var liveActivityResult = "already_active"
        if !liveActivity.state.isRunning {
            do {
                try await dashboard.startLiveActivity()
                liveActivityResult = "started"
            } catch {
                liveActivityResult = "start_failed"
            }
        }
        analytics.proDisplayResult(template: resolved.rawValue, result: liveActivityResult)
        if liveActivityResult != "start_failed" { pendingProPreview = nil }
        return .applied(liveActivityResult: liveActivityResult)
    }

    func clearPendingProPreview() {
        pendingProPreview = nil
    }

    private func persistPendingPurchase() {
        guard let context = pendingPurchaseContext,
              let data = try? JSONEncoder().encode(
                PendingPurchaseEnvelope(context: context, preview: pendingProPreview)
              )
        else { return }
        appGroup.defaults?.set(data, forKey: Self.pendingPurchaseKey)
    }

    private func consumeShortcutLimitSignal() {
        guard !purchases.hasProFeatures,
              appGroup.defaults?.bool(forKey: AppGroupKeys.shortcutLimitReached) == true
        else { return }
        appGroup.defaults?.set(false, forKey: AppGroupKeys.shortcutLimitReached)
        showShortcutLimitPrompt = true
    }

    private func hasContent(on date: Date) -> Bool {
        !cardStore.todoCards(on: date).isEmpty || !cardStore.memoCards(on: date).isEmpty
    }
}

struct ProPreviewDraft: Hashable {
    let template: LockScreenTemplate
    let snapshot: DashboardSnapshot
    let imageData: Data?
    let ddayTitle: String?
    let ddayDate: Date?
    let ddayMemo: String?
}

private struct PendingPurchaseContext: Codable {
    let productId: String
    let source: String
    let price: Decimal?
    let currency: String?
    let isTrial: Bool
    let previewTemplate: String?
    let attemptId: String
}

private struct PendingPurchaseEnvelope: Codable {
    let context: PendingPurchaseContext
    let preview: PersistedProPreview?

    init(context: PendingPurchaseContext, preview: ProPreviewDraft?) {
        self.context = context
        self.preview = preview.map(PersistedProPreview.init)
    }
}

private struct PersistedProPreview: Codable {
    let template: LockScreenTemplate
    let imageData: Data?
    let ddayTitle: String?
    let ddayDate: Date?
    let ddayMemo: String?

    init(_ draft: ProPreviewDraft) {
        template = draft.template
        imageData = draft.imageData
        ddayTitle = draft.ddayTitle
        ddayDate = draft.ddayDate
        ddayMemo = draft.ddayMemo
    }

    func draft(snapshot: DashboardSnapshot) -> ProPreviewDraft {
        ProPreviewDraft(
            template: template,
            snapshot: snapshot,
            imageData: imageData,
            ddayTitle: ddayTitle,
            ddayDate: ddayDate,
            ddayMemo: ddayMemo
        )
    }
}

enum ProValueApplicationResult: Equatable {
    case nothingToApply
    case applied(liveActivityResult: String)
    case failed(reason: String)

    var valueApplied: Bool {
        if case .applied = self { return true }
        return false
    }

    var succeeded: Bool {
        switch self {
        case .nothingToApply: true
        case .applied(let result): result != "start_failed"
        case .failed: false
        }
    }

    var displayNeedsRecovery: Bool {
        if case .applied(let result) = self { return result == "start_failed" }
        return false
    }

    var recoveryMessage: String {
        if displayNeedsRecovery {
            return bilingualString(
                korean: "Pro와 구성이 저장되었습니다. 잠금화면을 시작하지 못했습니다. Live 및 위젯 설정에서 다시 시작하거나 위젯을 사용하세요.",
                english: "Pro and your layout are saved, but the Live Activity could not start. Retry from Live & Widgets or use a widget."
            )
        }
        return appString(localized: "purchase.applyFailed", defaultValue: "The preview could not be applied. Please try again from Settings.")
    }
}

struct QuickAddRequest: Identifiable, Equatable {
    let mode: QuickAddMode
    let date: Date
    let source: String

    var id: String { "\(mode.rawValue)-\(source)-\(date.timeIntervalSince1970)" }
}

struct PaywallRequest: Identifiable, Equatable {
    let source: String
    var id: String { source }
}

/// Observable wrapper around the Lock Screen settings stored in the App Group.
@MainActor
final class LockScreenSettingsStore: ObservableObject {
    @Published var settings: LockScreenSettings {
        didSet {
            guard let defaults else { return }
            settings.save(to: defaults)
            onChange?()
        }
    }

    @Published var defaultPrivacyMode: PrivacyMode {
        didSet {
            defaults?.set(defaultPrivacyMode.rawValue, forKey: FlutterPreferenceKeys.defaultPrivacyMode)
            onChange?()
        }
    }

    var onChange: (@MainActor () -> Void)?

    private let defaults: UserDefaults?

    init(store: AppGroupStore = AppGroupStore()) {
        let defaults = store.defaults
        self.defaults = defaults
        self.settings = Self.normalized(
            defaults.map(LockScreenSettings.load(from:)) ?? LockScreenSettings()
        )
        self.defaultPrivacyMode = PrivacyMode(
            fromStored: defaults?.string(forKey: FlutterPreferenceKeys.defaultPrivacyMode)
        )
        if let defaults {
            self.settings.save(to: defaults)
        }
    }

    func refreshFromSharedDefaults() {
        guard let defaults else { return }
        let refreshed = Self.normalized(LockScreenSettings.load(from: defaults))
        guard refreshed != settings else { return }
        settings = refreshed
    }

    /// Content and date selection are controlled from Today/Calendar. Keeping
    /// hidden legacy switches would let old values make the chosen content disappear.
    private static func normalized(_ stored: LockScreenSettings) -> LockScreenSettings {
        var settings = stored
        settings.showTodos = true
        settings.showMemos = true
        settings.showCompletedTodos = false
        settings.syncCalendarSelectionToLockScreen = false
        return settings
    }
}
