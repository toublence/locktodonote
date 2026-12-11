import Foundation
import StoreKit
import LockTodoNoteShared

/// Owns unified Pro entitlement state across StoreKit 2, Rewarded Ad Pass (24h),
/// and preserved legacy trials.
///
/// `Transaction.currentEntitlements` is the source of truth for paid rights.
/// Feature access (`hasProFeatures`) and ad removal (`hasAdFreeAccess`) are
/// strictly separated: Rewarded Ad Pass unlocks every Pro feature for 24 hours
/// while keeping the free App Open Ad policy intact.
@MainActor
final class PurchaseService: ObservableObject, EntitlementProviding {
    @Published private(set) var entitlement: Entitlement
    @Published private(set) var adPassState: RewardedAdPassStore.State
    @Published private(set) var templatePassStates: [LockScreenTemplate: TemplateAdPassStore.State]
    @Published private(set) var products: [Product] = []
    @Published private(set) var isLoadingProducts = false
    @Published private(set) var productLoadFailed = false
    @Published private(set) var isPurchasing = false
    @Published private(set) var isRestoring = false
    @Published private(set) var hasResolvedEntitlement = false
    @Published private(set) var introOfferEligibleProductIds: Set<String> = []
    /// For active auto-renewable subscriptions: whether Apple reports auto-renewal is still enabled.
    @Published private(set) var subscriptionWillAutoRenew: Bool? = nil

    let store: AppGroupStore
    let adPassStore: RewardedAdPassStore
    let templateAdPassStore: TemplateAdPassStore
    private let defaults: UserDefaults?
    private var updatesTask: Task<Void, Never>?
    private var expirationTask: Task<Void, Never>?

    var onEntitlementChanged: ((Entitlement, StoreKit.Transaction?) -> Void)?
    var onAdPassExpired: ((Int) -> Void)?
    var onTemplateAdPassExpired: ((LockScreenTemplate, Int) -> Void)?
    var onStoreKitBusyChanged: ((Bool) -> Void)?

    // MARK: - Unified entitlement properties

    /// True when the user can access all Pro features (Paid Pro, StoreKit free trial,
    /// remaining legacy Starter Trial, or active 24h Rewarded Ad Pass).
    var hasProFeatures: Bool { entitlement.hasProFeatures }

    /// Backward-compatible alias used by feature gates across the app.
    var isPro: Bool { hasProFeatures }

    /// True when the user holds a verified StoreKit purchase, subscription, or StoreKit free trial.
    var hasPaidEntitlement: Bool { entitlement.hasPaidEntitlement }

    /// Backward-compatible alias used by paid-only checks and purchase analytics.
    var hasPurchasedPro: Bool { hasPaidEntitlement }

    var isStoreKitFreeTrial: Bool { entitlement.isStoreKitFreeTrial }
    var hasStarterTrial: Bool { entitlement.hasStarterTrial }
    var hasAdPass: Bool { entitlement.hasAdPass }

    /// True when all ads (App Open and Rewarded prompts) must be removed.
    /// Paid Pro, StoreKit free trial, and remaining existing Starter Trial are ad-free.
    /// Rewarded Ad Pass does NOT remove App Open Ads.
    var hasAdFreeAccess: Bool { entitlement.hasAdFreeAccess }

    var adPassExpiresAt: Date? { entitlement.adPassExpiresAt }
    var adPassExpirationDate: Date? { entitlement.adPassExpiresAt }

    var adPassRemainingSeconds: TimeInterval {
        adPassTimeRemaining(at: Date()) ?? 0
    }

    func adPassTimeRemaining(at now: Date = Date()) -> TimeInterval? {
        guard hasAdPass else { return nil }
        let remaining = adPassStore.state(at: now).remainingSeconds
        return remaining > 0 ? remaining : nil
    }

    var adPassGrantCount: Int { adPassState.grantCount }
    var wasAdPassEverGranted: Bool { adPassState.wasEverGranted }

    /// Eligible to watch a Rewarded Ad for at least one locked template (used for preloading).
    /// Paid Pro, StoreKit free trial, remaining Starter Trial, and remaining legacy
    /// global Ad Pass users never see rewarded ads.
    var canWatchRewardedAd: Bool { entitlement.canWatchRewardedAd }

    /// True if the user can watch a Rewarded Ad specifically to unlock `template`.
    func canWatchRewardedAd(for template: LockScreenTemplate) -> Bool {
        entitlement.canWatchRewardedAd(for: template)
    }

    /// True if `template` is unlocked for display (free, Paid Pro, legacy global pass,
    /// or active per-template Rewarded Ad Pass).
    func canUse(template: LockScreenTemplate) -> Bool {
        entitlement.canUse(template: template)
    }

    /// True if Photo Quick Actions expanded features (2–4 buttons, timers, goals,
    /// reminders, header) are unlocked via Pro or the `.photoQuickActions` template pass.
    var canUsePhotoQuickActionsPro: Bool {
        entitlement.canUsePhotoQuickActionsPro
    }

    func templatePassState(for template: LockScreenTemplate, at now: Date = Date()) -> TemplateAdPassStore.State {
        templateAdPassStore.state(for: template, at: now)
    }

    func templatePassTimeRemaining(for template: LockScreenTemplate, at now: Date = Date()) -> TimeInterval? {
        guard !hasAdFreeAccess && !hasAdPass else { return nil }
        let state = templateAdPassStore.state(for: template, at: now)
        return state.isActive && state.remainingSeconds > 0 ? state.remainingSeconds : nil
    }

    func activeTemplatePasses(at now: Date = Date()) -> [TemplateAdPassStore.State] {
        guard !hasAdFreeAccess && !hasAdPass else { return [] }
        return templateAdPassStore.allStates(at: now).values
            .filter(\.isActive)
            .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
    }

    var isStoreKitTransactionInProgress: Bool { isPurchasing || isRestoring }

    init(store: AppGroupStore = AppGroupStore()) {
        self.store = store
        self.defaults = store.defaults
        self.adPassStore = RewardedAdPassStore(store: store)
        self.templateAdPassStore = TemplateAdPassStore(store: store)
        self.adPassState = adPassStore.state()
        self.templatePassStates = templateAdPassStore.allStates()
        // New installs no longer receive an automatic 7-day starter trial.
        // Existing starter trial users keep their remaining period read-only.
        self.entitlement = SharedEntitlementResolver.resolve(from: store)
        scheduleExpirationRefresh()

        // A purchase can complete while the app is backgrounded, or an
        // interrupted one can resume; without this listener it would never be
        // acknowledged and StoreKit would keep retrying it.
        updatesTask = Task { [weak self] in
            for await update in Transaction.updates {
                guard case .verified(let transaction) = update else { continue }
                await transaction.finish()
                await self?.refreshEntitlement()
            }
        }
    }

    deinit {
        updatesTask?.cancel()
        expirationTask?.cancel()
    }

    // MARK: - Entitlement resolution

    func refreshEntitlement(now: Date = Date()) async {
        adPassStore.observeClock(now: now)
        templateAdPassStore.observeClock(now: now)
        #if DEBUG
        if let overrideMode = DeviceQASupport.entitlementOverride {
            applyQAOverride(overrideMode, now: now)
            return
        }
        #endif
        var best: StoreKit.Transaction?
        for await result in Transaction.currentEntitlements {
            guard case .verified(let transaction) = result else { continue }
            guard
                ProductIdentifiers.isSupported(transaction.productID),
                transaction.revocationDate == nil,
                transaction.expirationDate.map({ $0 > now }) ?? true
            else { continue }
            if let current = best,
               ProductIdentifiers.priority(current.productID)
                >= ProductIdentifiers.priority(transaction.productID) {
                continue
            }
            best = transaction
        }
        apply(best, now: now)
        hasResolvedEntitlement = true
        await refreshSubscriptionRenewalInfo(for: best)
    }

    private func refreshSubscriptionRenewalInfo(for transaction: StoreKit.Transaction?) async {
        guard let transaction,
              let groupID = transaction.subscriptionGroupID else {
            subscriptionWillAutoRenew = nil
            return
        }
        guard let statuses = try? await Product.SubscriptionInfo.status(for: groupID) else {
            subscriptionWillAutoRenew = nil
            return
        }
        for status in statuses where status.state == .subscribed || status.state == .inGracePeriod {
            if case .verified(let renewalInfo) = status.renewalInfo {
                subscriptionWillAutoRenew = renewalInfo.willAutoRenew
                return
            }
        }
        subscriptionWillAutoRenew = nil
    }

    #if DEBUG
    private func applyQAOverride(_ mode: DeviceQASupport.EntitlementOverride, now: Date) {
        let updated: Entitlement
        switch mode {
        case .pro:
            updated = Entitlement(
                isPro: true,
                productId: ProductIdentifiers.lifetime,
                purchasedAt: now,
                expirationDate: nil,
                source: "device_qa_debug"
            )
            if let json = updated.cachedJSON {
                defaults?.set(json, forKey: FlutterPreferenceKeys.purchaseState)
            }
        case .free:
            defaults?.removeObject(forKey: FlutterPreferenceKeys.purchaseState)
            let resolved = SharedEntitlementResolver.resolve(from: store, now: now)
            updated = resolved
        case .adPass:
            defaults?.removeObject(forKey: FlutterPreferenceKeys.purchaseState)
            if !adPassStore.state(at: now).isActive {
                _ = adPassStore.grant(rewardToken: "qa-adpass-\(Int(now.timeIntervalSince1970))", now: now)
            }
            updated = SharedEntitlementResolver.resolve(from: store, now: now)
        case .starterTrial:
            defaults?.removeObject(forKey: FlutterPreferenceKeys.purchaseState)
            let expiry = now.addingTimeInterval(3 * 24 * 60 * 60)
            defaults?.set(FlutterDate.utcString(from: expiry), forKey: SharedEntitlementResolver.starterTrialExpiresKey)
            updated = SharedEntitlementResolver.resolve(from: store, now: now)
        }
        adPassState = adPassStore.state(at: now)
        entitlement = updated
        hasResolvedEntitlement = true
        scheduleExpirationRefresh(now: now)
        onEntitlementChanged?(updated, nil)
    }
    #endif

    private func apply(_ transaction: StoreKit.Transaction?, now: Date = Date()) {
        let isTrialOffer: Bool
        if let transaction {
            if #available(iOS 17.2, *) {
                isTrialOffer = transaction.offer?.paymentMode == .freeTrial
            } else {
                isTrialOffer = transaction.offerType == .introductory
            }
        } else {
            isTrialOffer = false
        }

        let paidState = Entitlement(
            isPro: transaction != nil,
            productId: transaction?.productID,
            purchasedAt: transaction?.purchaseDate,
            expirationDate: transaction?.expirationDate,
            source: "storekit2_verified",
            isStoreKitFreeTrial: isTrialOffer
        )

        if paidState.isPro, let json = paidState.cachedJSON {
            defaults?.set(json, forKey: FlutterPreferenceKeys.purchaseState)
        } else {
            defaults?.removeObject(forKey: FlutterPreferenceKeys.purchaseState)
        }
        defaults?.synchronize()

        let resolved = SharedEntitlementResolver.resolve(from: store, now: now)
        let currentPassState = adPassStore.state(at: now)
        let currentTemplateStates = templateAdPassStore.allStates(at: now)
        adPassState = currentPassState
        templatePassStates = currentTemplateStates
        entitlement = resolved
        reportAdPassExpirationIfNeeded(currentPassState, paidActive: resolved.hasPaidEntitlement)
        reportTemplatePassExpirationsIfNeeded(currentTemplateStates, paidActive: resolved.hasPaidEntitlement)
        scheduleExpirationRefresh(now: now)
        onEntitlementChanged?(resolved, transaction)
    }

    // MARK: - Per-Template Rewarded Ad Pass

    /// Grants an individual template Rewarded Ad Pass strictly after a verified SDK reward callback.
    /// Duration is compile-time fixed: 60s in Debug, 24h in Release (`RewardedAdPassPolicy.durationSeconds`).
    /// Never unlocks other templates or global Pro features.
    @discardableResult
    func grantTemplateAdPass(
        for template: LockScreenTemplate,
        rewardToken: String,
        now: Date = Date()
    ) -> RewardedAdPassStore.GrantOutcome {
        guard !hasAdFreeAccess && !hasAdPass else {
            return .alreadyActive(expiresAt: entitlement.expirationDate ?? entitlement.starterTrialExpiresAt ?? entitlement.adPassExpiresAt ?? now)
        }
        let outcome = templateAdPassStore.grant(
            for: template,
            rewardToken: rewardToken,
            duration: RewardedAdPassPolicy.durationSeconds,
            now: now
        )
        if case .granted = outcome {
            let resolved = SharedEntitlementResolver.resolve(from: store, now: now)
            templatePassStates = templateAdPassStore.allStates(at: now)
            entitlement = resolved
            store.reloadWidgetTimelines()
            scheduleExpirationRefresh(now: now)
            onEntitlementChanged?(resolved, nil)
        }
        return outcome
    }

    /// Re-evaluates time-based entitlements (per-template Ad Passes, legacy global Ad Pass,
    /// legacy Starter Trial, subscription cache) on foreground return, clock change, or expiration timer.
    @discardableResult
    func refreshTrialState(now: Date = Date()) -> Bool {
        adPassStore.observeClock(now: now)
        templateAdPassStore.observeClock(now: now)
        let previous = entitlement
        let updatedPassState = adPassStore.state(at: now)
        let updatedTemplateStates = templateAdPassStore.allStates(at: now)
        let updated = SharedEntitlementResolver.resolve(from: store, now: now)
        adPassState = updatedPassState
        templatePassStates = updatedTemplateStates
        entitlement = updated
        reportAdPassExpirationIfNeeded(updatedPassState, paidActive: updated.hasPaidEntitlement)
        reportTemplatePassExpirationsIfNeeded(updatedTemplateStates, paidActive: updated.hasPaidEntitlement)
        scheduleExpirationRefresh(now: now)
        if previous != updated {
            store.reloadWidgetTimelines()
            onEntitlementChanged?(updated, nil)
            return true
        }
        return false
    }

    private func reportAdPassExpirationIfNeeded(_ state: RewardedAdPassStore.State, paidActive: Bool) {
        guard state.hasExpiredUnreported else { return }
        adPassStore.markExpirationReported()
        adPassState = adPassStore.state()
        if !paidActive {
            onAdPassExpired?(state.grantCount)
        }
    }

    private func reportTemplatePassExpirationsIfNeeded(
        _ states: [LockScreenTemplate: TemplateAdPassStore.State],
        paidActive: Bool
    ) {
        var anyMarked = false
        for (template, state) in states where state.hasExpiredUnreported {
            templateAdPassStore.markExpirationReported(for: template)
            anyMarked = true
            if !paidActive {
                onTemplateAdPassExpired?(template, state.grantCount)
            }
        }
        if anyMarked {
            templatePassStates = templateAdPassStore.allStates()
        }
    }

    private func scheduleExpirationRefresh(now: Date = Date()) {
        expirationTask?.cancel()
        expirationTask = nil
        guard let nextExpiry = entitlement.nextExpirationDate(after: now) else { return }
        let delay = max(1, nextExpiry.timeIntervalSince(now) + 1)
        // Avoid scheduling multi-week sleeps; foreground refresh covers long durations.
        guard delay <= 48 * 60 * 60 else { return }
        let hadPaidEntitlement = entitlement.hasPaidEntitlement
        expirationTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(delay))
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            if hadPaidEntitlement {
                await self?.refreshEntitlement()
            } else {
                self?.refreshTrialState()
            }
        }
    }

    // MARK: - Products

    func loadProducts() async {
        isLoadingProducts = true
        productLoadFailed = false
        do {
            let loaded = try await Product.products(for: ProductIdentifiers.allSet)
            products = loaded.sorted {
                let lhs = ProductIdentifiers.all.firstIndex(of: $0.id) ?? .max
                let rhs = ProductIdentifiers.all.firstIndex(of: $1.id) ?? .max
                return lhs < rhs
            }
            await refreshIntroOfferEligibility()
            productLoadFailed = products.isEmpty
        } catch {
            products = []
            introOfferEligibleProductIds = []
            productLoadFailed = true
        }
        isLoadingProducts = false
    }

    /// Re-queries StoreKit introductory offer eligibility so users who already used,
    /// cancelled, or expired a 7-day free trial never see stale trial badges in the same session.
    func refreshIntroOfferEligibility() async {
        var eligibleIds: Set<String> = []
        for product in products where freeTrial(for: product) != nil {
            if await product.subscription?.isEligibleForIntroOffer == true {
                eligibleIds.insert(product.id)
            }
        }
        introOfferEligibleProductIds = eligibleIds
    }

    /// Whichever yearly identifier the store actually returned.
    var yearlyProduct: Product? {
        products.first { ProductIdentifiers.isYearly($0.id) }
    }

    var monthlyProduct: Product? {
        products.first { $0.id == ProductIdentifiers.monthly }
    }

    var lifetimeProduct: Product? {
        products.first { $0.id == ProductIdentifiers.lifetime }
    }

    /// Percentage saved by paying yearly instead of twelve monthly charges.
    var yearlySavingsPercent: Int? {
        guard
            let yearly = yearlyProduct,
            let monthly = monthlyProduct,
            monthly.price > 0
        else { return nil }
        let perMonth = yearly.price / 12
        guard perMonth < monthly.price else { return nil }
        let ratio = (1 - perMonth / monthly.price) * 100
        let percent = Int(NSDecimalNumber(decimal: ratio).doubleValue.rounded())
        return percent > 0 ? percent : nil
    }

    /// Introductory free trial attached to a subscription, if one is configured.
    func freeTrial(for product: Product) -> Product.SubscriptionPeriod? {
        guard
            let offer = product.subscription?.introductoryOffer,
            offer.paymentMode == .freeTrial
        else { return nil }
        return offer.period
    }

    func isEligibleForFreeTrial(_ product: Product) -> Bool {
        introOfferEligibleProductIds.contains(product.id)
    }

    // MARK: - Purchase

    enum PurchaseOutcome: Equatable {
        case success
        case cancelled
        /// Awaiting approval, e.g. Ask to Buy.
        case pending
        case failed(String)
    }

    func purchase(_ product: Product) async -> PurchaseOutcome {
        #if DEBUG
        if DeviceQASupport.isEnabled { return .failed("device_qa_no_real_payment") }
        #endif
        guard !isPurchasing else { return .failed("purchase_in_progress") }
        isPurchasing = true
        onStoreKitBusyChanged?(true)
        defer {
            isPurchasing = false
            onStoreKitBusyChanged?(isStoreKitTransactionInProgress)
        }

        do {
            switch try await product.purchase() {
            case .success(let verification):
                guard case .verified(let transaction) = verification else {
                    return .failed(
                        appString(localized: "purchase.unverified",
                            defaultValue: "This purchase could not be verified."
                        )
                    )
                }
                await transaction.finish()
                await refreshEntitlement()
                // StoreKit's entitlement sequence can lag just behind a verified purchase update.
                if !entitlement.hasPaidEntitlement {
                    apply(transaction)
                }
                return .success
            case .userCancelled:
                return .cancelled
            case .pending:
                return .pending
            @unknown default:
                return .failed("unknown_result")
            }
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    enum RestoreOutcome: Equatable {
        case restored
        case noPurchases
        case failed
    }

    /// Restores by syncing with the App Store, then re-reading entitlements.
    func restore() async -> RestoreOutcome {
        guard !isRestoring else { return .failed }
        isRestoring = true
        onStoreKitBusyChanged?(true)
        defer {
            isRestoring = false
            onStoreKitBusyChanged?(isStoreKitTransactionInProgress)
        }
        do {
            try await AppStore.sync()
        } catch {
            return .failed
        }
        await refreshEntitlement()
        return entitlement.hasPaidEntitlement ? .restored : .noPurchases
    }

    // MARK: - Legacy Starter Trial read-only compatibility

    var starterTrialExpiresAt: Date? {
        entitlement.starterTrialExpiresAt
    }

    /// True only for upgrading users who previously had a starter trial that has since ended.
    var starterTrialEnded: Bool {
        guard !entitlement.hasPaidEntitlement, let end = starterTrialExpiresAt else { return false }
        return end <= Date()
    }

    /// Time left on whichever temporary preview / Ad Pass / legacy starter trial is running.
    var trialTimeRemaining: TimeInterval? {
        guard !entitlement.hasPaidEntitlement else { return nil }
        if entitlement.hasAdPass {
            return adPassRemainingSeconds > 0 ? adPassRemainingSeconds : nil
        }
        let ends = [
            entitlement.starterTrialActive ? starterTrialExpiresAt : nil,
            entitlement.temporaryTrialActive ? entitlement.temporaryTrialExpiresAt : nil,
        ].compactMap { $0 }.filter { $0 > Date() }
        return ends.max()?.timeIntervalSinceNow
    }

    nonisolated static func isStarterTrialActive(defaults: UserDefaults?) -> Bool {
        guard let stored = defaults?.string(forKey: SharedEntitlementResolver.starterTrialExpiresKey),
              let expiry = FlutterDate.parse(stored) else { return false }
        return expiry > Date()
    }

    func canUse(_ feature: ProFeature) -> Bool {
        entitlement.canUse(feature)
    }
}
