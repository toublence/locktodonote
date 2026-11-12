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
    @Published var pendingDeepLink: DeepLink?
    /// Migrated users carry their completed flag across, so onboarding shows
    /// only to genuinely new installs.
    @Published var needsOnboarding: Bool = false
    /// Capture is presented from one place only. Nesting a sheet inside a tab
    /// while `TabView` also owns one means the inner sheet never appears.
    @Published var quickAddRequest: QuickAddRequest?
    @Published var paywallRequest: PaywallRequest?
    @Published var showShortcutLimitPrompt = false
    @Published var isProInfoPresented = false
    @Published var memoEditorRequest: Card?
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
    private static let pendingPurchaseKey = "locktodonote.purchase.pending_context.v2"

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
        // Ads follow what was actually bought; the starter trial keeps them.
        self.ads = AdService(analytics: analytics, cachedIsPro: purchases.hasPurchasedPro)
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
        purchases.onEntitlementChanged = { [weak self] entitlement, transaction in
            guard let self else { return }
            Task { @MainActor in
                await self.entitlementDidChange(entitlement, transaction: transaction)
            }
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

    func completeOnboarding() {
        appGroup.defaults?.set(true, forKey: FlutterPreferenceKeys.hasCompletedOnboarding)
        needsOnboarding = false
        dashboard.publish()
        Task { await ensureLiveActivityStarted(reason: "onboarding_complete") }
    }

    private let triggers = MonetizationTriggers()

    func bootstrap() async {
        analytics.ensureInstallDate()
        reviewCoordinator.recordUsageDay()
        await purchases.refreshEntitlement()
        // The launch ad is waiting on this answer; Reminders sync can take seconds.
        ads.updateEntitlement(isPro: purchases.hasPurchasedPro, resolved: purchases.hasResolvedEntitlement)
        _ = await verifyWidgetInstallation()
        reminderSync.updateEntitlement(isPro: purchases.isPro)
        await reminderSync.synchronize()
        analytics.isPremium = purchases.hasPurchasedPro
        enforceTemplateEntitlement(purchases.entitlement)
        offerPaywallAfterStarterTrialIfNeeded()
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

    /// Record success without interrupting it with an automatic promotion,
    /// reminder permission prompt or review request. Settings remain available.
    func offerPaywallAfterFirstLockScreenSuccess() async {
        analytics.tryCompleteActivation()
    }

    func checkLapsedTrialPaywall() {
        purchases.refreshTrialState()
        enforceTemplateEntitlement(purchases.entitlement)
        // An expired preview must not open a paywall over a foreground return.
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

    /// Installing the widget earns a fresh 24-hour Pro window, and re-arms the
    /// prompt for when that window closes.
    func grantWidgetInstallRewardIfNeeded() {
        guard triggers.claimWidgetInstallReward() else { return }
        guard !purchases.isPro else { return }
        purchases.grantWidgetInstallTrial()
        triggers.rearmTrialExpiredPrompt()
        analytics.temporaryTrialStarted(source: "widget_install")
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
        }
        grantWidgetInstallRewardIfNeeded()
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
        // A free trial that ended while the app was away closes Pro now.
        enforceTemplateEntitlement(purchases.entitlement)
        offerPaywallAfterStarterTrialIfNeeded()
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
            reminderSync.updateEntitlement(isPro: purchases.isPro)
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
        analytics.isPremium = entitlement.isPro
        reminderSync.updateEntitlement(isPro: purchases.isPro)
        ads.updateEntitlement(isPro: entitlement.isPro, resolved: purchases.hasResolvedEntitlement)
        analytics.trialType = entitlement.temporaryTrialActive ? "temporary_pro_24h" : "none"
        enforceTemplateEntitlement(entitlement)
        smartLockScreen.refresh()
        guard entitlement.isPro, let context = pendingPurchaseContext else { return }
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

    private static let starterTrialPaywallShownKey = "locktodonote.starter_pro_trial.paywall_shown.v1"

    /// The moment the starter trial ends is the moment Pro is worth most:
    /// show the paywall once, then never again for this reason.
    private func offerPaywallAfterStarterTrialIfNeeded() {
        guard purchases.starterTrialEnded, !needsOnboarding,
              appGroup.defaults?.bool(forKey: Self.starterTrialPaywallShownKey) != true else { return }
        appGroup.defaults?.set(true, forKey: Self.starterTrialPaywallShownKey)
        reminderSync.updateEntitlement(isPro: purchases.isPro)
        requestPaywall(source: "starter_trial_ended")
    }

    private func enforceTemplateEntitlement(_ entitlement: Entitlement) {
        // Accent themes were open during the trial; return to the default.
        if purchases.starterTrialEnded, !entitlement.canUse(.themes), themeStore.colorTheme != .default {
            themeStore.colorTheme = .default
        }
        guard let feature = settingsStore.settings.template.proFeature,
              !entitlement.canUse(feature)
        else { return }
        settingsStore.settings.template = .default
    }

    @discardableResult
    func applyPendingProValue() async -> ProValueApplicationResult {
        guard let draft = pendingProPreview else { return .nothingToApply }
        let resolved = draft.template.resolvedTemplate(
            for: settingsStore.settings.selectedContentSection
        )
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
        guard !purchases.isPro,
              appGroup.defaults?.bool(forKey: AppGroupKeys.shortcutLimitReached) == true
        else { return }
        appGroup.defaults?.set(false, forKey: AppGroupKeys.shortcutLimitReached)
        // The Shortcut already reports its limit. Do not surprise the user with
        // an upgrade alert on a later return; manual app capture remains free.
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
