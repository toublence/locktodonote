import AdSupport
import AppTrackingTransparency
import CryptoKit
@preconcurrency import FBAudienceNetwork
import GoogleMobileAds
import LockTodoNoteShared
import SwiftUI
import UIKit
import UserMessagingPlatform

/// Notification published when a verified Rewarded Ad grant completes and the ad
/// has cleanly dismissed (or if reward arrived immediately after dismissal).
struct AdPassGrantNotification: Identifiable, Equatable {
    let id = UUID()
    let template: LockScreenTemplate
    let entryPoint: String
    let isRenewal: Bool
    let expiresAt: Date
    let restoredPreferences: Bool
}

/// Unified Full-Screen Ad Coordinator for LockTodoNote.
///
/// Owns both allowed ad formats — Rewarded Ad (24h Pro Ad Pass) and retention-safe
/// App Open Ad — under a single mutual-exclusion coordinator so the two formats
/// can never collide, overlap, or interfere with SwiftUI sheets, quick capture,
/// photo picking, deep links, or StoreKit purchases.
@MainActor
final class AdService: NSObject, ObservableObject {
    #if DEBUG
    @Published private(set) var qaLastEvent = "none"
    @Published private(set) var qaLastRewardedEvent = "none"
    @Published private(set) var qaPreloadSkip = "none"
    #endif

    // MARK: - Observable state

    @Published private(set) var isReady = false
    @Published private(set) var isGatheringConsent = false
    @Published private(set) var requiresPrivacyOptions = false
    @Published private(set) var eligibilityRevision = 0

    /// True only while an App Open Ad is actually presenting on screen (never during a wait).
    @Published private(set) var isAppOpenInProgress = false
    @Published private(set) var isFullScreenAdPresenting = false {
        didSet { refreshBannerVisibility() }
    }
    @Published private(set) var isBannerEligible = false
    @Published private(set) var rewardedState: RewardedAdState = .idle
    @Published private(set) var rewardedUIState: RewardedAdUIState = .hidden
    @Published private(set) var adPassGrantNotification: AdPassGrantNotification?
    @Published private(set) var sdkInitializationSummary = "not_started"
    @Published private(set) var lastDiagnosticMessage = ""

    /// True when the user does not have ad-free access (Free or active Ad Pass).
    private(set) var isEligible = false
    /// True when the user can watch a Rewarded Ad (Free only; excludes Paid Pro, Starter Trial, and active Ad Pass).
    private(set) var canWatchRewardedAd = false
    /// True once StoreKit entitlement resolution has completed.
    private var entitlementResolved = false
    private var hasAdFreeAccess: Bool

    // MARK: - Dependencies & callbacks

    private let analytics: AnalyticsService
    private let store: AppGroupStore
    private let frequencyStore: AdFrequencyStore
    private let appOpenHost = AppOpenAdCover()

    /// Invoked on MainActor immediately upon verified SDK reward callback.
    /// Returns `(isRenewal, expiresAt, restoredPreferences)` if granted, or `nil` if rejected/duplicate.
    var onRewardEarned: ((_ template: LockScreenTemplate, _ rewardToken: String, _ entryPoint: String, _ adRequestId: String) -> (isRenewal: Bool, expiresAt: Date, restoredPreferences: Bool)?)?

    // MARK: - Consent & SDK state

    private var didUpdateConsent = false
    private var didStartSDK = false
    private var consentFailureCount = 0
    private var nextConsentRetryAt: Date?

    // MARK: - Interstitial Ad state

    private var interstitialAd: InterstitialAd?
    private var interstitialLoadedAt: Date?
    private var interstitialLoadedRequestId: String?
    private var interstitialLoadedAdapter: String?
    private var presentedInterstitialAd: InterstitialAd?
    private var presentedInterstitialRequestId: String?
    private var presentedInterstitialEntryPoint: String?
    private var presentedInterstitialAdapter: String?
    private var presentedInterstitialRecordedImpression = false
    private var isLoadingInterstitialAd = false
    private var interstitialLoadFailures = 0
    nonisolated(unsafe) private var interstitialRetryTask: Task<Void, Never>?

    // MARK: - App Open Ad state

    private var appOpenAd: AppOpenAd?
    private var appOpenLoadedAt: Date?
    private var appOpenLoadedRequestId: String?
    private var appOpenLoadedAdapter: String?
    private var presentedAppOpenAd: AppOpenAd?
    private var presentedAppOpenRequestId: String?
    private var presentedAppOpenAdapter: String?
    private var presentedAppOpenRecordedImpression = false
    private var isLoadingAppOpenAd = false
    private var appOpenLoadFailures = 0
    nonisolated(unsafe) private var appOpenRetryTask: Task<Void, Never>?
    private var enteredBackgroundAt: Date?
    private var pendingForegroundAppOpenCheck = false
    private var isContentAlreadyInteractive = false
    private var lastFullScreenAdDismissedAt: Date?

    // MARK: - Rewarded Ad state

    private struct WatchRequest {
        let id: UUID
        let targetTemplate: LockScreenTemplate
        let adRequestId: String
        let entryPoint: String
        let screenToken: UUID
        let startedAt: Date
        var isCancelled: Bool = false
    }

    private struct RewardedPresentationSession {
        let sessionToken: String
        let targetTemplate: LockScreenTemplate
        let adRequestId: String
        let entryPoint: String
        let adapterName: String?
        var didRecordImpression: Bool = false
        var didEarnReward: Bool = false
        var didGrantPass: Bool = false
        var grantResult: (isRenewal: Bool, expiresAt: Date, restoredPreferences: Bool)?
        var didDismiss: Bool = false
        var dismissedAt: Date?
    }

    private var rewardedAd: RewardedAd?
    private var rewardedLoadedAt: Date?
    private var rewardedLoadedRequestId: String?
    private var rewardedLoadedAdapter: String?
    private var presentedRewardedAd: RewardedAd?
    private var activeRewardedSession: RewardedPresentationSession?
    /// Retained briefly after dismissal so a late reward callback still grants safely.
    private var recentlyDismissedSessions: [String: RewardedPresentationSession] = [:]
    private var activeWatchRequest: WatchRequest?
    private var lastRewardedScreenToken: UUID?
    private var lastRewardedTemplate: LockScreenTemplate?
    nonisolated(unsafe) private var rewardedTimeoutTask: Task<Void, Never>?
    nonisolated(unsafe) private var rewardedRetryTask: Task<Void, Never>?
    private var rewardedLoadFailures = 0
    nonisolated(unsafe) private var deferredPreloadTask: Task<Void, Never>?
    private var deferredPreloadAttempts = 0
    private var inFlightRewardedRequestId: String?

    // MARK: - Protected flow flags (App Open Ad suppression)

    private var isOnboardingActive = false
    private(set) var isPaywallActive = false
    private var isStoreKitActive = false
    private var isDeepLinkPending = false
    private var isCaptureOrEditorActive = false
    private var isPhotoPickerActive = false
    private var lastPhotoPickerEndedAt: Date?
    private var isPhotoQuickActionActive = false
    private var isSettingsOrPermissionActive = false

    // MARK: - Init

    init(
        analytics: AnalyticsService,
        store: AppGroupStore = AppGroupStore(),
        cachedHasAdFreeAccess: Bool,
        cachedCanWatchRewardedAd: Bool
    ) {
        self.analytics = analytics
        self.store = store
        self.frequencyStore = AdFrequencyStore(store: store)
        self.hasAdFreeAccess = cachedHasAdFreeAccess
        self.canWatchRewardedAd = cachedCanWatchRewardedAd
        self.lastFullScreenAdDismissedAt = frequencyStore.lastFullScreenDismissedAt()
        super.init()

        requiresPrivacyOptions = ConsentInformation.shared.privacyOptionsRequirementStatus == .required
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(appWillEnterForeground),
                           name: UIApplication.willEnterForegroundNotification, object: nil)
        center.addObserver(self, selector: #selector(appDidBecomeActive),
                           name: UIApplication.didBecomeActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(appDidEnterBackground),
                           name: UIApplication.didEnterBackgroundNotification, object: nil)
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        appOpenRetryTask?.cancel()
        interstitialRetryTask?.cancel()
        rewardedTimeoutTask?.cancel()
        rewardedRetryTask?.cancel()
        deferredPreloadTask?.cancel()
    }

    // MARK: - Entitlement & protection updates

    func updateEntitlement(
        hasAdFreeAccess: Bool,
        canWatchRewardedAd: Bool,
        resolved: Bool
    ) {
        self.hasAdFreeAccess = hasAdFreeAccess
        self.canWatchRewardedAd = canWatchRewardedAd
        self.entitlementResolved = resolved

        if hasAdFreeAccess {
            discardAppOpenAd()
            discardInterstitialAd()
            discardRewardedAd()
            appOpenRetryTask?.cancel()
            appOpenRetryTask = nil
            interstitialRetryTask?.cancel()
            interstitialRetryTask = nil
            rewardedRetryTask?.cancel()
            rewardedRetryTask = nil
            if activeWatchRequest != nil {
                cancelRewardedAd(reason: "became_ad_free")
            }
        } else if !canWatchRewardedAd {
            // User now holds an active 24h Ad Pass: stop preloading rewarded ads,
            // while keeping App Open, Interstitial, and Banner eligibility intact.
            discardRewardedAd()
            rewardedRetryTask?.cancel()
            rewardedRetryTask = nil
        }

        let newEligible = AdPolicy.isEnabled && entitlementResolved && !hasAdFreeAccess
        let eligibilityChanged = newEligible != isEligible
        isEligible = newEligible
        isReady = newEligible && didStartSDK && ConsentInformation.shared.canRequestAds
        refreshBannerVisibility()
        if eligibilityChanged {
            eligibilityRevision += 1
        }

        if isEligible, isReady {
            loadAppOpenAdIfNeeded()
            loadInterstitialAdIfNeeded()
        }
    }

    func setOnboardingActive(_ active: Bool) {
        let wasActive = isOnboardingActive
        isOnboardingActive = active
        refreshBannerVisibility()
        if wasActive && !active && isEligible && isReady {
            loadAppOpenAdIfNeeded()
            loadInterstitialAdIfNeeded()
        }
    }
    func setPaywallActive(_ active: Bool) {
        isPaywallActive = active
        refreshBannerVisibility()
    }
    func setStoreKitTransactionActive(_ active: Bool) {
        isStoreKitActive = active
        refreshBannerVisibility()
    }
    func setDeepLinkPending(_ pending: Bool) { isDeepLinkPending = pending }
    func setCaptureOrEditorActive(_ active: Bool) {
        isCaptureOrEditorActive = active
        refreshBannerVisibility()
    }
    func setPhotoQuickActionActive(_ active: Bool) { isPhotoQuickActionActive = active }
    func setSettingsOrPermissionActive(_ active: Bool) { isSettingsOrPermissionActive = active }

    func setPhotoPickerActive(_ active: Bool) {
        isPhotoPickerActive = active
        if !active {
            lastPhotoPickerEndedAt = Date()
        }
        refreshBannerVisibility()
    }

    private func refreshBannerVisibility() {
        let visible = isEligible
            && isReady
            && !hasAdFreeAccess
            && !isOnboardingActive
            && !isPaywallActive
            && !isStoreKitActive
            && !isCaptureOrEditorActive
            && !isPhotoPickerActive
            && !isGatheringConsent
            && !isFullScreenAdPresenting
        if isBannerEligible != visible {
            isBannerEligible = visible
        }
    }

    func clearAdPassGrantNotification() {
        adPassGrantNotification = nil
    }

    var isRewardedAdReady: Bool { usableRewardedAd != nil }

    // MARK: - App lifecycle & App Open Ad coordination

    @objc private func appWillEnterForeground() {
        // Recover cleanly if a full-screen ad dismissal callback was ever dropped by the OS.
        if presentedAppOpenAd != nil, appOpenHost.hostViewController?.presentedViewController == nil {
            finishPresentedAppOpenAd(unexpectedCleanup: true)
        }
        pendingForegroundAppOpenCheck = true
        isContentAlreadyInteractive = false
    }

    @objc private func appDidBecomeActive() {
        evaluateForegroundAppOpenIfPending()
        // Once the app has settled into active interactive state, never show a late App Open Ad.
        isContentAlreadyInteractive = true

        if isEligible {
            if isReady {
                loadAppOpenAdIfNeeded()
                loadInterstitialAdIfNeeded()
            }
            if !isReady || !didUpdateConsent {
                Task { await prepareIfNeeded() }
            }
        }
    }

    @objc private func appDidEnterBackground() {
        enteredBackgroundAt = Date()
        pendingForegroundAppOpenCheck = false
        isContentAlreadyInteractive = false
        // If user backgrounded while waiting for a Rewarded Ad to load, cancel so it never fires unexpectedly on return.
        if activeWatchRequest != nil {
            cancelRewardedAd(reason: "app_backgrounded")
        }
    }

    private func evaluateForegroundAppOpenIfPending() {
        guard pendingForegroundAppOpenCheck else { return }
        pendingForegroundAppOpenCheck = false
        let now = Date()
        let backgroundedAt = enteredBackgroundAt
        // Consume the dwell anchor so a single background trip is evaluated at most once.
        enteredBackgroundAt = nil

        #if DEBUG
        if AdPolicy.bypassAppOpenThrottleForQA {
            if isEligible, activeProtectionReason(now: now) == nil, let ad = usableAppOpenAd {
                _ = presentAppOpenAd(ad)
            }
            return
        }
        #endif

        let input = AppOpenAdPolicyInput(
            isAdsEnabled: AdPolicy.isEnabled,
            isEntitlementResolved: entitlementResolved,
            hasAdFreeAccess: hasAdFreeAccess,
            daysSinceInstall: store.daysSinceInstall,
            isOnboardingActive: isOnboardingActive,
            hasFirstLockScreenActivated: hasFirstLockScreenActivated,
            enteredBackgroundAt: backgroundedAt,
            lastFullScreenAdDismissedAt: effectiveLastFullScreenDismissedAt,
            todayImpressionCount: frequencyStore.appOpenImpressionCount(on: now),
            hasUsablePreloadedAd: usableAppOpenAd != nil,
            isContentAlreadyInteractive: isContentAlreadyInteractive,
            activeProtectionReason: activeProtectionReason(now: now),
            now: now
        )

        switch AppOpenAdPolicyEvaluator.evaluate(input) {
        case .show:
            guard let ad = usableAppOpenAd else {
                analytics.appOpenAdSkipped(reason: "ad_not_ready")
                loadAppOpenAdIfNeeded()
                return
            }
            _ = presentAppOpenAd(ad)
        case .skip(let reason):
            if AdPolicy.isEnabled && !hasAdFreeAccess {
                analytics.appOpenAdSkipped(reason: reason)
                recordDebugAppOpen("app_open_ad_skipped:\(reason)")
            }
            if reason == "ad_not_ready" {
                appOpenLoadFailures = 0
                loadAppOpenAdIfNeeded()
            }
        }
    }

    private var hasFirstLockScreenActivated: Bool {
        guard let defaults = store.defaults else { return false }
        return defaults.bool(forKey: FlutterPreferenceKeys.liveActivityStarted)
            || defaults.bool(forKey: FlutterPreferenceKeys.lockscreenConfirmed)
    }

    private var effectiveLastFullScreenDismissedAt: Date? {
        let persisted = frequencyStore.lastFullScreenDismissedAt()
        switch (lastFullScreenAdDismissedAt, persisted) {
        case let (mem?, disk?): return max(mem, disk)
        case let (mem?, nil): return mem
        case let (nil, disk?): return disk
        case (nil, nil): return nil
        }
    }

    private func activeProtectionReason(now: Date) -> String? {
        if isFullScreenAdPresenting || presentedAppOpenAd != nil || presentedRewardedAd != nil || presentedInterstitialAd != nil {
            return "fullscreen_ad_in_progress"
        }
        if activeWatchRequest != nil || rewardedState == .loading || rewardedUIState.isVisible {
            return "rewarded_ad_active"
        }
        if isStoreKitActive { return "storekit_active" }
        if isDeepLinkPending { return "deep_link_protected" }
        if isPaywallActive { return "paywall_active" }
        if isCaptureOrEditorActive { return "capture_active" }
        if isPhotoPickerActive { return "photo_picker_active" }
        if let ended = lastPhotoPickerEndedAt,
           now.timeIntervalSince(ended) < AdPolicy.postPhotoPickerGraceWindow {
            return "photo_picker_return"
        }
        if isPhotoQuickActionActive { return "photo_quick_action_active" }
        if isSettingsOrPermissionActive { return "settings_or_permission_active" }
        if isGatheringConsent { return "consent_form_active" }
        if let hierarchyBlocker = TopViewControllerResolver.activeAppOpenBlocker() {
            return hierarchyBlocker
        }
        return nil
    }

    // MARK: - App Open Ad loading & presentation

    private var usableAppOpenAd: AppOpenAd? {
        guard let appOpenAd, let appOpenLoadedAt,
              Date().timeIntervalSince(appOpenLoadedAt) < AdPolicy.appOpenLifetime else {
            return nil
        }
        return appOpenAd
    }

    private func discardAppOpenAd() {
        appOpenAd = nil
        appOpenLoadedAt = nil
        appOpenLoadedRequestId = nil
        appOpenLoadedAdapter = nil
    }

    func loadAppOpenAdIfNeeded() {
        guard isReady, isEligible, !isLoadingAppOpenAd, usableAppOpenAd == nil,
              !isFullScreenAdPresenting,
              UIApplication.shared.applicationState != .background else { return }
        // Do not burn ad requests during onboarding or after daily cap is already reached.
        #if DEBUG
        let bypassPreloadGate = AdPolicy.bypassAppOpenThrottleForQA
        #else
        let bypassPreloadGate = false
        #endif
        if !bypassPreloadGate {
            guard !isOnboardingActive,
                  frequencyStore.appOpenImpressionCount() < AdPolicy.appOpenMaxDailyImpressions
            else { return }
        }

        discardAppOpenAd()
        appOpenRetryTask?.cancel()
        appOpenRetryTask = nil
        isLoadingAppOpenAd = true

        let requestId = UUID().uuidString
        let startedAt = Date()
        let consentState = Int(ConsentInformation.shared.consentStatus.rawValue)
        analytics.appOpenAdRequest(requestId: requestId, consentState: consentState)
        recordDebugAppOpen("app_open_ad_request")
        refreshMetaPrivacy()

        Task { [weak self] in
            do {
                let ad = try await AppOpenAd.load(with: AdPolicy.appOpenUnitID, request: Request())
                self?.didLoadAppOpenAd(ad, requestId: requestId, startedAt: startedAt)
            } catch {
                self?.didFailToLoadAppOpenAd(error, requestId: requestId, startedAt: startedAt)
            }
        }
    }

    private func didLoadAppOpenAd(_ ad: AppOpenAd, requestId: String, startedAt: Date) {
        isLoadingAppOpenAd = false
        appOpenLoadFailures = 0
        let durationMs = Int(Date().timeIntervalSince(startedAt) * 1000)
        let adapter = ad.responseInfo.loadedAdNetworkResponseInfo?.adNetworkClassName
        let consentState = Int(ConsentInformation.shared.consentStatus.rawValue)

        guard isEligible else { return }
        ad.fullScreenContentDelegate = self
        ad.paidEventHandler = { [weak self] value in
            let amount = value.value.decimalValue
            let currency = value.currencyCode
            let precision = Int(value.precision.rawValue)
            Task { @MainActor in
                self?.analytics.appOpenAdPaid(
                    requestId: requestId,
                    value: amount,
                    currency: currency,
                    precision: precision,
                    adapterName: adapter
                )
            }
        }
        appOpenAd = ad
        appOpenLoadedAt = Date()
        appOpenLoadedRequestId = requestId
        appOpenLoadedAdapter = adapter
        analytics.appOpenAdLoaded(
            requestId: requestId,
            loadDurationMs: durationMs,
            adapterName: adapter,
            consentState: consentState
        )
        recordDebugAppOpen("app_open_ad_loaded")
    }

    private func didFailToLoadAppOpenAd(_ error: Error, requestId: String, startedAt: Date) {
        isLoadingAppOpenAd = false
        appOpenLoadFailures += 1
        let durationMs = Int(Date().timeIntervalSince(startedAt) * 1000)
        let nsError = error as NSError
        let consentState = Int(ConsentInformation.shared.consentStatus.rawValue)
        analytics.appOpenAdLoadFailed(
            requestId: requestId,
            loadDurationMs: durationMs,
            errorCode: nsError.code,
            errorDomain: nsError.domain,
            reason: Self.classifyAdError(nsError),
            consentState: consentState
        )
        recordDebugAppOpen("app_open_ad_load_failed:\(nsError.code)")
        lastDiagnosticMessage = "AppOpen load failed (\(Self.classifyAdError(nsError))): \(nsError.localizedDescription)"

        guard let delay = AdPolicy.retryDelay(forFailureCount: appOpenLoadFailures) else {
            // Bounded retry policy reached; wait for next eligible foreground return.
            return
        }
        appOpenRetryTask?.cancel()
        appOpenRetryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.appOpenRetryTask = nil
            self?.loadAppOpenAdIfNeeded()
        }
    }

    @discardableResult
    private func presentAppOpenAd(_ ad: AppOpenAd) -> Bool {
        #if DEBUG
        if AdPolicy.qaPresentationBlocked {
            recordDebugAppOpen("app_open_blocked_until_test_device_verified")
            return false
        }
        #endif
        let requestId = appOpenLoadedRequestId ?? UUID().uuidString
        let adapter = appOpenLoadedAdapter
        discardAppOpenAd()

        guard !isFullScreenAdPresenting else {
            analytics.appOpenAdShowFailed(requestId: requestId, errorCode: nil, errorDomain: nil, reason: "fullscreen_ad_in_progress")
            return false
        }
        guard appOpenHost.showForImmediatePresentation(), let host = appOpenHost.hostViewController else {
            analytics.appOpenAdShowFailed(requestId: requestId, errorCode: nil, errorDomain: nil, reason: "no_host_window")
            return false
        }
        do {
            try ad.canPresent(from: host)
        } catch {
            let nsError = error as NSError
            appOpenHost.hide()
            analytics.appOpenAdShowFailed(
                requestId: requestId,
                errorCode: nsError.code,
                errorDomain: nsError.domain,
                reason: "can_present_failed"
            )
            recordDebugAppOpen("app_open_ad_show_failed:\(nsError.code)")
            loadAppOpenAdIfNeeded()
            return false
        }

        presentedAppOpenAd = ad
        presentedAppOpenRequestId = requestId
        presentedAppOpenAdapter = adapter
        presentedAppOpenRecordedImpression = false
        isAppOpenInProgress = true
        isFullScreenAdPresenting = true
        ad.fullScreenContentDelegate = self
        analytics.appOpenAdShowAttempt(requestId: requestId, adapterName: adapter)
        recordDebugAppOpen("app_open_ad_show_attempt")
        ad.present(from: host)
        return true
    }

    private func finishPresentedAppOpenAd(unexpectedCleanup: Bool) {
        let requestId = presentedAppOpenRequestId ?? "unknown"
        let recordedImpression = presentedAppOpenRecordedImpression
        presentedAppOpenAd = nil
        presentedAppOpenRequestId = nil
        presentedAppOpenAdapter = nil
        presentedAppOpenRecordedImpression = false
        appOpenHost.hide()
        isAppOpenInProgress = false
        isFullScreenAdPresenting = presentedRewardedAd != nil || presentedInterstitialAd != nil

        let now = Date()
        lastFullScreenAdDismissedAt = now
        frequencyStore.recordFullScreenAdDismissed(at: now)
        if !unexpectedCleanup {
            analytics.appOpenAdDismissed(requestId: requestId, impressionRecorded: recordedImpression)
            recordDebugAppOpen("app_open_ad_dismissed")
        }
        loadAppOpenAdIfNeeded()
    }

    // MARK: - Interstitial Ad preloading & natural-completion presentation

    private var usableInterstitialAd: InterstitialAd? {
        guard let interstitialAd, let interstitialLoadedAt else { return nil }
        if Date().timeIntervalSince(interstitialLoadedAt) >= AdPolicy.interstitialLifetime {
            discardInterstitialAd()
            return nil
        }
        return interstitialAd
    }

    private func discardInterstitialAd() {
        interstitialAd = nil
        interstitialLoadedAt = nil
        interstitialLoadedRequestId = nil
        interstitialLoadedAdapter = nil
    }

    func loadInterstitialAdIfNeeded() {
        guard isReady, isEligible, !isOnboardingActive, !isLoadingInterstitialAd,
              usableInterstitialAd == nil,
              !isFullScreenAdPresenting,
              UIApplication.shared.applicationState != .background else { return }

        discardInterstitialAd()
        interstitialRetryTask?.cancel()
        interstitialRetryTask = nil
        isLoadingInterstitialAd = true

        let requestId = UUID().uuidString
        let startedAt = Date()
        let consentState = Int(ConsentInformation.shared.consentStatus.rawValue)
        analytics.interstitialAdRequest(requestId: requestId, consentState: consentState)
        refreshMetaPrivacy()

        Task { [weak self] in
            do {
                let ad = try await InterstitialAd.load(with: AdPolicy.interstitialUnitID, request: Request())
                self?.didLoadInterstitialAd(ad, requestId: requestId, startedAt: startedAt)
            } catch {
                self?.didFailToLoadInterstitialAd(error, requestId: requestId, startedAt: startedAt)
            }
        }
    }

    private func didLoadInterstitialAd(_ ad: InterstitialAd, requestId: String, startedAt: Date) {
        isLoadingInterstitialAd = false
        interstitialLoadFailures = 0
        let durationMs = Int(Date().timeIntervalSince(startedAt) * 1000)
        let adapter = ad.responseInfo.loadedAdNetworkResponseInfo?.adNetworkClassName
        let consentState = Int(ConsentInformation.shared.consentStatus.rawValue)

        guard isEligible else { return }
        ad.fullScreenContentDelegate = self
        interstitialAd = ad
        interstitialLoadedAt = Date()
        interstitialLoadedRequestId = requestId
        interstitialLoadedAdapter = adapter
        analytics.interstitialAdLoaded(
            requestId: requestId,
            loadDurationMs: durationMs,
            adapterName: adapter,
            consentState: consentState
        )
    }

    private func didFailToLoadInterstitialAd(_ error: Error, requestId: String, startedAt: Date) {
        isLoadingInterstitialAd = false
        interstitialLoadFailures += 1
        let durationMs = Int(Date().timeIntervalSince(startedAt) * 1000)
        let nsError = error as NSError
        let reason = Self.classifyAdError(nsError)
        let consentState = Int(ConsentInformation.shared.consentStatus.rawValue)

        analytics.interstitialAdLoadFailed(
            requestId: requestId,
            loadDurationMs: durationMs,
            errorCode: nsError.code,
            errorDomain: nsError.domain,
            reason: reason,
            consentState: consentState
        )
        lastDiagnosticMessage = "Interstitial load failed (\(reason)): \(nsError.localizedDescription)"

        guard isEligible,
              let delay = AdPolicy.retryDelay(forFailureCount: interstitialLoadFailures) else {
            return
        }
        interstitialRetryTask?.cancel()
        interstitialRetryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.interstitialRetryTask = nil
            self?.loadInterstitialAdIfNeeded()
        }
    }

    /// Records a natural completion moment (template apply, layout profile apply,
    /// or todo/memo save) and immediately presents a preloaded interstitial if eligible.
    /// Never waits for network loading; if not ready, skips cleanly and triggers background preload.
    func recordNaturalActionAndPresentInterstitialIfReady(
        trigger: InterstitialTrigger,
        deferForSheetDismissal: Bool = false
    ) {
        guard AdPolicy.isEnabled, entitlementResolved, !hasAdFreeAccess, !isOnboardingActive else {
            return
        }

        let hadFirstProtectedAction = frequencyStore.hasCompletedFirstProtectedAction
        if !hadFirstProtectedAction {
            frequencyStore.markFirstProtectedActionCompleted()
            analytics.interstitialAdSkipped(entryPoint: trigger.rawValue, reason: "first_action_protected")
            loadInterstitialAdIfNeeded()
            return
        }

        let saveCount: Int
        if trigger == .contentSaved {
            saveCount = frequencyStore.incrementContentSaveCount()
        } else {
            saveCount = frequencyStore.contentSaveCountAfterFirstAction
        }

        if deferForSheetDismissal {
            Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                self?.evaluateAndPresentInterstitial(
                    trigger: trigger,
                    hadFirstProtectedAction: true,
                    saveCount: saveCount
                )
            }
        } else {
            evaluateAndPresentInterstitial(
                trigger: trigger,
                hadFirstProtectedAction: true,
                saveCount: saveCount
            )
        }
    }

    private func evaluateAndPresentInterstitial(
        trigger: InterstitialTrigger,
        hadFirstProtectedAction: Bool,
        saveCount: Int
    ) {
        let now = Date()
        let input = InterstitialAdPolicyInput(
            isAdsEnabled: AdPolicy.isEnabled,
            isEntitlementResolved: entitlementResolved,
            hasAdFreeAccess: hasAdFreeAccess,
            isOnboardingActive: isOnboardingActive,
            hasCompletedFirstProtectedAction: hadFirstProtectedAction,
            trigger: trigger,
            contentSaveCountAfterFirstAction: saveCount,
            lastFullScreenAdDismissedAt: effectiveLastFullScreenDismissedAt,
            hasUsablePreloadedAd: usableInterstitialAd != nil,
            activeProtectionReason: interstitialProtectionReason(now: now),
            now: now
        )

        switch InterstitialAdPolicyEvaluator.evaluate(input) {
        case .show:
            guard let ad = usableInterstitialAd else {
                analytics.interstitialAdSkipped(entryPoint: trigger.rawValue, reason: "ad_not_ready")
                loadInterstitialAdIfNeeded()
                return
            }
            _ = presentInterstitialAd(ad, entryPoint: trigger.rawValue)
        case .skip(let reason):
            analytics.interstitialAdSkipped(entryPoint: trigger.rawValue, reason: reason)
            if reason == "ad_not_ready" {
                interstitialLoadFailures = 0
                loadInterstitialAdIfNeeded()
            }
        }
    }

    private func interstitialProtectionReason(now: Date) -> String? {
        if isFullScreenAdPresenting || presentedAppOpenAd != nil || presentedRewardedAd != nil || presentedInterstitialAd != nil {
            return "fullscreen_ad_in_progress"
        }
        if activeWatchRequest != nil || rewardedState == .loading || rewardedUIState.isVisible {
            return "rewarded_ad_active"
        }
        if isStoreKitActive { return "storekit_active" }
        if isDeepLinkPending { return "deep_link_protected" }
        if isPaywallActive { return "paywall_active" }
        if isPhotoPickerActive { return "photo_picker_active" }
        if let ended = lastPhotoPickerEndedAt,
           now.timeIntervalSince(ended) < AdPolicy.postPhotoPickerGraceWindow {
            return "photo_picker_return"
        }
        if isGatheringConsent { return "consent_form_active" }
        if UIApplication.shared.applicationState != .active { return "app_not_active" }
        return nil
    }

    @discardableResult
    private func presentInterstitialAd(_ ad: InterstitialAd, entryPoint: String) -> Bool {
        #if DEBUG
        if AdPolicy.qaPresentationBlocked {
            return false
        }
        #endif
        let requestId = interstitialLoadedRequestId ?? UUID().uuidString
        let adapter = interstitialLoadedAdapter
        discardInterstitialAd()

        guard !isFullScreenAdPresenting,
              presentedAppOpenAd == nil,
              presentedRewardedAd == nil,
              presentedInterstitialAd == nil else {
            analytics.interstitialAdShowFailed(
                entryPoint: entryPoint,
                requestId: requestId,
                errorCode: nil,
                errorDomain: nil,
                reason: "fullscreen_ad_in_progress"
            )
            return false
        }
        guard let presenter = TopViewControllerResolver.topMostViewController(),
              !presenter.isBeingPresented,
              !presenter.isBeingDismissed,
              presenter.transitionCoordinator == nil else {
            analytics.interstitialAdShowFailed(
                entryPoint: entryPoint,
                requestId: requestId,
                errorCode: nil,
                errorDomain: nil,
                reason: "no_presentable_vc"
            )
            loadInterstitialAdIfNeeded()
            return false
        }
        do {
            try ad.canPresent(from: presenter)
        } catch {
            let nsError = error as NSError
            analytics.interstitialAdShowFailed(
                entryPoint: entryPoint,
                requestId: requestId,
                errorCode: nsError.code,
                errorDomain: nsError.domain,
                reason: "can_present_failed"
            )
            loadInterstitialAdIfNeeded()
            return false
        }

        presentedInterstitialAd = ad
        presentedInterstitialRequestId = requestId
        presentedInterstitialEntryPoint = entryPoint
        presentedInterstitialAdapter = adapter
        presentedInterstitialRecordedImpression = false
        isFullScreenAdPresenting = true

        ad.fullScreenContentDelegate = self
        ad.paidEventHandler = { [weak self] value in
            let amount = value.value.decimalValue
            let currency = value.currencyCode
            let precision = Int(value.precision.rawValue)
            Task { @MainActor in
                self?.analytics.interstitialAdPaid(
                    entryPoint: entryPoint,
                    requestId: requestId,
                    value: amount,
                    currency: currency,
                    precision: precision,
                    adapterName: adapter
                )
            }
        }

        analytics.interstitialAdShowAttempt(
            entryPoint: entryPoint,
            requestId: requestId,
            adapterName: adapter
        )
        ad.present(from: presenter)
        return true
    }

    private func finishPresentedInterstitialAd(unexpectedCleanup: Bool) {
        let requestId = presentedInterstitialRequestId ?? "unknown"
        let entryPoint = presentedInterstitialEntryPoint ?? AdPolicy.defaultInterstitialPlacement
        let recordedImpression = presentedInterstitialRecordedImpression
        presentedInterstitialAd = nil
        presentedInterstitialRequestId = nil
        presentedInterstitialEntryPoint = nil
        presentedInterstitialAdapter = nil
        presentedInterstitialRecordedImpression = false
        isFullScreenAdPresenting = presentedAppOpenAd != nil || presentedRewardedAd != nil

        let now = Date()
        lastFullScreenAdDismissedAt = now
        frequencyStore.recordFullScreenAdDismissed(at: now)
        if !unexpectedCleanup {
            analytics.interstitialAdDismissed(
                entryPoint: entryPoint,
                requestId: requestId,
                impressionRecorded: recordedImpression
            )
        }
        loadInterstitialAdIfNeeded()
    }

    // MARK: - Rewarded Ad hybrid loading & presentation

    private var usableRewardedAd: RewardedAd? {
        guard let rewardedAd, let rewardedLoadedAt else { return nil }
        if Date().timeIntervalSince(rewardedLoadedAt) >= AdPolicy.rewardedLifetime {
            discardRewardedAd()
            return nil
        }
        return rewardedAd
    }

    private func discardRewardedAd() {
        rewardedAd = nil
        rewardedLoadedAt = nil
        rewardedLoadedRequestId = nil
        rewardedLoadedAdapter = nil
        if rewardedState == .ready {
            rewardedState = .idle
        }
    }

    private var canPreloadRewardedAd: Bool {
        AdPolicy.isEnabled
            && entitlementResolved
            && canWatchRewardedAd
            && !hasAdFreeAccess
            && AdPolicy.rewardedUnitID != nil
    }

    /// Preloads a Rewarded Ad only for free users eligible to earn a 24h Ad Pass.
    func preloadRewardedAdIfNeeded() {
        #if DEBUG
        let skip: String? = !AdPolicy.isEnabled ? "disabled" : !entitlementResolved ? "unresolved"
            : !canWatchRewardedAd ? "cannot_watch" : hasAdFreeAccess ? "ad_free" : AdPolicy.rewardedUnitID == nil ? "no_unit"
            : !isReady ? "not_ready" : rewardedState == .loading ? "loading" : rewardedState == .presenting ? "presenting"
            : usableRewardedAd != nil ? "has_ad" : UIApplication.shared.applicationState == .background ? "background" : nil
        qaPreloadSkip = skip ?? "requested"
        #endif
        guard canPreloadRewardedAd,
              isReady,
              rewardedState != .loading,
              rewardedState != .presenting,
              usableRewardedAd == nil
        else { return }
        // A full-screen ad dismissal (or a click-through return) can momentarily report
        // `.background` without a later didBecomeActive, which used to leave the next ad
        // unloaded for the rest of the session. Retry shortly instead of dropping it.
        guard UIApplication.shared.applicationState != .background else {
            scheduleDeferredRewardedPreload()
            return
        }
        deferredPreloadAttempts = 0
        loadRewardedAd(
            trigger: "preload",
            entryPoint: AdPolicy.defaultRewardedPlacement,
            requestId: UUID().uuidString
        )
    }

    private func scheduleDeferredRewardedPreload() {
        guard deferredPreloadTask == nil, deferredPreloadAttempts < AdPolicy.deferredPreloadMaxAttempts else { return }
        deferredPreloadAttempts += 1
        deferredPreloadTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(AdPolicy.deferredPreloadDelay))
            guard let self, !Task.isCancelled else { return }
            self.deferredPreloadTask = nil
            self.preloadRewardedAdIfNeeded()
        }
    }

    /// Entry point invoked when the user taps "광고 보고 이용하기" for a specific template.
    func requestRewardedAd(
        for template: LockScreenTemplate,
        entryPoint: String,
        screenToken: UUID
    ) {
        let canonical = template.adPassKey
        guard canonical.supportsRewardedAdUnlock else { return }
        // Prevent duplicate concurrent requests or presenting over another full-screen ad.
        guard activeWatchRequest == nil,
              presentedRewardedAd == nil,
              presentedAppOpenAd == nil,
              presentedInterstitialAd == nil,
              !isFullScreenAdPresenting
        else { return }

        guard canWatchRewardedAd, !hasAdFreeAccess else { return }

        let requestId = UUID().uuidString
        let preloaded = usableRewardedAd
        rewardedLoadFailures = 0
        rewardedRetryTask?.cancel()
        rewardedRetryTask = nil

        analytics.rewardedButtonClick(
            entryPoint: entryPoint,
            requestId: requestId,
            isAdReady: preloaded != nil
        )
        recordDebugRewarded("rewarded_button_click")

        let watch = WatchRequest(
            id: UUID(),
            targetTemplate: canonical,
            adRequestId: requestId,
            entryPoint: entryPoint,
            screenToken: screenToken,
            startedAt: Date()
        )
        lastRewardedScreenToken = screenToken
        lastRewardedTemplate = canonical
        activeWatchRequest = watch

        // Fast path: immediately present a valid preloaded ad without showing the loading overlay.
        if let preloaded {
            let loadedReqId = rewardedLoadedRequestId ?? requestId
            let adapter = rewardedLoadedAdapter
            discardRewardedAd()
            Task { [weak self] in
                await self?.presentRewardedAd(
                    preloaded,
                    adRequestId: loadedReqId,
                    adapterName: adapter,
                    watch: watch,
                    allowReloadFallback: true
                )
            }
            return
        }

        // On-demand path: show non-modal loading UI and enforce a 10-second timeout.
        beginOnDemandRewardedLoad(for: watch)
    }

    /// Retries loading/presenting after a failure or timeout UI state.
    func retryRewardedAd(screenToken: UUID? = nil) {
        let entryPoint: String
        if case .failed(let ep, _) = rewardedUIState {
            entryPoint = ep
        } else {
            entryPoint = AdPolicy.defaultRewardedPlacement
        }
        rewardedUIState = .hidden
        guard let target = lastRewardedTemplate else { return }
        let resolvedToken = screenToken ?? lastRewardedScreenToken ?? UUID()
        requestRewardedAd(for: target, entryPoint: entryPoint, screenToken: resolvedToken)
    }

    /// Cancels an active wait (e.g. user tapped Cancel or left the triggering screen).
    func cancelRewardedAd(screenToken: UUID? = nil, reason: String = "user_cancelled") {
        guard let watch = activeWatchRequest else {
            if screenToken == nil || lastRewardedScreenToken == screenToken {
                rewardedUIState = .hidden
            }
            return
        }
        if let screenToken, watch.screenToken != screenToken { return }
        let waitMs = Int(Date().timeIntervalSince(watch.startedAt) * 1000)
        rewardedTimeoutTask?.cancel()
        rewardedTimeoutTask = nil
        activeWatchRequest = nil
        rewardedUIState = .hidden
        analytics.rewardedAdCancelled(
            entryPoint: watch.entryPoint,
            requestId: watch.adRequestId,
            waitDurationMs: waitMs,
            reason: reason
        )
        recordDebugRewarded("rewarded_ad_cancelled:\(reason)")
    }

    func dismissRewardedFailureUI() {
        if case .failed = rewardedUIState {
            rewardedUIState = .hidden
        }
    }

    func screenDidDisappear(screenToken: UUID) {
        cancelRewardedAd(screenToken: screenToken, reason: "screen_dismissed")
        if lastRewardedScreenToken == screenToken, case .failed = rewardedUIState {
            rewardedUIState = .hidden
        }
    }

    private func beginOnDemandRewardedLoad(for watch: WatchRequest) {
        guard activeWatchRequest?.id == watch.id else { return }
        rewardedUIState = .loading(entryPoint: watch.entryPoint)
        startRewardedTimeout(for: watch)

        Task { [weak self] in
            guard let self else { return }
            await self.ensureSDKReadyForUserRequest(timeout: AdPolicy.sdkReadinessTimeout)
            guard self.activeWatchRequest?.id == watch.id else { return }

            guard AdPolicy.isEnabled else {
                self.failActiveWatchRequest(
                    watch,
                    errorCode: nil,
                    errorDomain: nil,
                    reason: "ads_disabled_in_build"
                )
                return
            }

            guard AdPolicy.rewardedUnitID != nil else {
                self.failActiveWatchRequest(
                    watch,
                    errorCode: nil,
                    errorDomain: nil,
                    reason: "missing_production_ad_unit_id"
                )
                return
            }

            guard ConsentInformation.shared.canRequestAds else {
                self.failActiveWatchRequest(
                    watch,
                    errorCode: nil,
                    errorDomain: nil,
                    reason: "consent_cannot_request_ads"
                )
                return
            }

            // If an ad finished preloading while waiting on SDK readiness, show it immediately.
            if let readyAd = self.usableRewardedAd {
                let loadedReqId = self.rewardedLoadedRequestId ?? watch.adRequestId
                let adapter = self.rewardedLoadedAdapter
                self.discardRewardedAd()
                await self.presentRewardedAd(
                    readyAd,
                    adRequestId: loadedReqId,
                    adapterName: adapter,
                    watch: watch,
                    allowReloadFallback: false
                )
                return
            }

            // If a preload request is ALREADY in flight, attach to it rather than issuing a duplicate request.
            if self.rewardedState == .loading {
                return
            }

            self.loadRewardedAd(
                trigger: "user_request",
                entryPoint: watch.entryPoint,
                requestId: watch.adRequestId
            )
        }
    }

    private func startRewardedTimeout(for watch: WatchRequest) {
        rewardedTimeoutTask?.cancel()
        rewardedTimeoutTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(AdPolicy.rewardedMaxWait))
            } catch {
                return
            }
            guard !Task.isCancelled, let self else { return }
            guard let current = self.activeWatchRequest, current.id == watch.id else { return }
            let waitMs = Int(Date().timeIntervalSince(current.startedAt) * 1000)
            self.activeWatchRequest = nil
            self.rewardedTimeoutTask = nil
            self.rewardedUIState = .failed(entryPoint: current.entryPoint, reason: "timeout")
            self.analytics.rewardedAdTimeout(
                entryPoint: current.entryPoint,
                requestId: current.adRequestId,
                waitDurationMs: waitMs
            )
            self.recordDebugRewarded("rewarded_ad_timeout")
        }
    }

    private func loadRewardedAd(trigger: String, entryPoint: String, requestId: String) {
        guard rewardedState != .loading, rewardedState != .presenting else { return }
        guard let unitID = AdPolicy.rewardedUnitID else {
            rewardedState = .failed
            lastDiagnosticMessage = "Rewarded Ad unit ID is not configured for Release."
            analytics.rewardedAdLoadFailed(
                entryPoint: entryPoint,
                requestId: requestId,
                loadDurationMs: 0,
                errorCode: nil,
                errorDomain: nil,
                reason: "missing_production_ad_unit_id",
                consentState: Int(ConsentInformation.shared.consentStatus.rawValue)
            )
            return
        }
        guard ConsentInformation.shared.canRequestAds else {
            rewardedState = .failed
            analytics.rewardedAdLoadFailed(
                entryPoint: entryPoint,
                requestId: requestId,
                loadDurationMs: 0,
                errorCode: nil,
                errorDomain: nil,
                reason: "consent_cannot_request_ads",
                consentState: Int(ConsentInformation.shared.consentStatus.rawValue)
            )
            return
        }

        rewardedRetryTask?.cancel()
        rewardedRetryTask = nil
        rewardedState = .loading
        inFlightRewardedRequestId = requestId
        let startedAt = Date()
        let consentState = Int(ConsentInformation.shared.consentStatus.rawValue)
        analytics.rewardedAdRequest(
            entryPoint: entryPoint,
            requestId: requestId,
            trigger: trigger,
            consentState: consentState
        )
        recordDebugRewarded("rewarded_ad_request")
        refreshMetaPrivacy()

        Task { [weak self] in
            do {
                let ad = try await RewardedAd.load(with: unitID, request: Request())
                self?.didLoadRewardedAd(ad, requestId: requestId, entryPoint: entryPoint, startedAt: startedAt)
            } catch {
                self?.didFailToLoadRewardedAd(error, requestId: requestId, entryPoint: entryPoint, startedAt: startedAt)
            }
        }
    }

    private func didLoadRewardedAd(
        _ ad: RewardedAd,
        requestId: String,
        entryPoint: String,
        startedAt: Date
    ) {
        inFlightRewardedRequestId = nil
        rewardedLoadFailures = 0
        let durationMs = Int(Date().timeIntervalSince(startedAt) * 1000)
        let adapter = ad.responseInfo.loadedAdNetworkResponseInfo?.adNetworkClassName
        let consentState = Int(ConsentInformation.shared.consentStatus.rawValue)

        analytics.rewardedAdLoaded(
            entryPoint: activeWatchRequest?.entryPoint ?? entryPoint,
            requestId: requestId,
            loadDurationMs: durationMs,
            adapterName: adapter,
            consentState: consentState
        )
        recordDebugRewarded("rewarded_ad_loaded")

        guard canWatchRewardedAd, !hasAdFreeAccess else {
            rewardedState = .idle
            return
        }

        rewardedAd = ad
        rewardedLoadedAt = Date()
        rewardedLoadedRequestId = requestId
        rewardedLoadedAdapter = adapter
        rewardedState = .ready

        // If the user's watch request is STILL active and valid, present immediately!
        if let watch = activeWatchRequest,
           !watch.isCancelled,
           UIApplication.shared.applicationState == .active,
           !isFullScreenAdPresenting {
            discardRewardedAd()
            Task { [weak self] in
                await self?.presentRewardedAd(
                    ad,
                    adRequestId: requestId,
                    adapterName: adapter,
                    watch: watch,
                    allowReloadFallback: false
                )
            }
        }
    }

    private func didFailToLoadRewardedAd(
        _ error: Error,
        requestId: String,
        entryPoint: String,
        startedAt: Date
    ) {
        inFlightRewardedRequestId = nil
        rewardedState = .failed
        rewardedLoadFailures += 1
        let durationMs = Int(Date().timeIntervalSince(startedAt) * 1000)
        let nsError = error as NSError
        let reason = Self.classifyAdError(nsError)
        let consentState = Int(ConsentInformation.shared.consentStatus.rawValue)

        analytics.rewardedAdLoadFailed(
            entryPoint: activeWatchRequest?.entryPoint ?? entryPoint,
            requestId: requestId,
            loadDurationMs: durationMs,
            errorCode: nsError.code,
            errorDomain: nsError.domain,
            reason: reason,
            consentState: consentState
        )
        recordDebugRewarded("rewarded_ad_load_failed:\(nsError.code)")
        lastDiagnosticMessage = "Rewarded load failed (\(reason)): \(nsError.localizedDescription)"

        if let watch = activeWatchRequest {
            rewardedTimeoutTask?.cancel()
            rewardedTimeoutTask = nil
            activeWatchRequest = nil
            rewardedUIState = .failed(entryPoint: watch.entryPoint, reason: reason)
            return
        }

        // Background preload failure: exponential backoff with strict retry limit.
        guard canPreloadRewardedAd,
              let delay = AdPolicy.retryDelay(forFailureCount: rewardedLoadFailures) else {
            return
        }
        rewardedRetryTask?.cancel()
        rewardedRetryTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            guard !Task.isCancelled else { return }
            self?.rewardedRetryTask = nil
            self?.preloadRewardedAdIfNeeded()
        }
    }

    private func failActiveWatchRequest(
        _ watch: WatchRequest,
        errorCode: Int?,
        errorDomain: String?,
        reason: String
    ) {
        guard activeWatchRequest?.id == watch.id else { return }
        let waitMs = Int(Date().timeIntervalSince(watch.startedAt) * 1000)
        rewardedTimeoutTask?.cancel()
        rewardedTimeoutTask = nil
        activeWatchRequest = nil
        rewardedUIState = .failed(entryPoint: watch.entryPoint, reason: reason)
        analytics.rewardedAdLoadFailed(
            entryPoint: watch.entryPoint,
            requestId: watch.adRequestId,
            loadDurationMs: waitMs,
            errorCode: errorCode,
            errorDomain: errorDomain,
            reason: reason,
            consentState: Int(ConsentInformation.shared.consentStatus.rawValue)
        )
        recordDebugRewarded("rewarded_ad_load_failed:\(reason)")
    }

    private func presentRewardedAd(
        _ ad: RewardedAd,
        adRequestId: String,
        adapterName: String?,
        watch: WatchRequest,
        allowReloadFallback: Bool
    ) async {
        #if DEBUG
        if AdPolicy.qaPresentationBlocked {
            failPresentation(watch: watch, adRequestId: adRequestId, errorCode: nil, errorDomain: nil, reason: "qa_test_device_unverified")
            return
        }
        #endif
        // Resolve the active top-most SwiftUI/UIKit view controller, waiting briefly if mid-transition.
        let resolution = await TopViewControllerResolver.resolveForPresentation(maxWait: 0.8)

        // Verify user did not cancel, navigate away, or background during VC resolution.
        guard activeWatchRequest?.id == watch.id, !watch.isCancelled else {
            return
        }
        guard !isFullScreenAdPresenting, presentedAppOpenAd == nil, presentedRewardedAd == nil, presentedInterstitialAd == nil else {
            failPresentation(watch: watch, adRequestId: adRequestId, errorCode: nil, errorDomain: nil, reason: "fullscreen_ad_in_progress")
            return
        }

        let presenterVC: UIViewController
        switch resolution {
        case .ready(let vc):
            presenterVC = vc
        case .unavailable(let reason):
            failPresentation(watch: watch, adRequestId: adRequestId, errorCode: nil, errorDomain: nil, reason: reason)
            return
        }

        do {
            try ad.canPresent(from: presenterVC)
        } catch {
            let nsError = error as NSError
            analytics.rewardedAdShowFailed(
                entryPoint: watch.entryPoint,
                requestId: adRequestId,
                errorCode: nsError.code,
                errorDomain: nsError.domain,
                reason: "can_present_failed"
            )
            recordDebugRewarded("rewarded_ad_show_failed:\(nsError.code)")
            // If a preloaded object became invalid/expired, seamlessly try a fresh on-demand load once.
            if allowReloadFallback {
                beginOnDemandRewardedLoad(for: watch)
            } else {
                failPresentation(
                    watch: watch,
                    adRequestId: adRequestId,
                    errorCode: nsError.code,
                    errorDomain: nsError.domain,
                    reason: "can_present_failed",
                    alreadyLogged: true
                )
            }
            return
        }

        // Everything verified: clear wait UI/timeout and present the ad!
        rewardedTimeoutTask?.cancel()
        rewardedTimeoutTask = nil
        activeWatchRequest = nil
        rewardedUIState = .hidden

        let sessionToken = UUID().uuidString
        let session = RewardedPresentationSession(
            sessionToken: sessionToken,
            targetTemplate: watch.targetTemplate,
            adRequestId: adRequestId,
            entryPoint: watch.entryPoint,
            adapterName: adapterName
        )
        activeRewardedSession = session
        presentedRewardedAd = ad
        rewardedState = .presenting
        isFullScreenAdPresenting = true

        ad.fullScreenContentDelegate = self
        ad.paidEventHandler = { [weak self] value in
            let amount = value.value.decimalValue
            let currency = value.currencyCode
            let precision = Int(value.precision.rawValue)
            Task { @MainActor in
                self?.analytics.rewardedAdPaid(
                    entryPoint: watch.entryPoint,
                    requestId: adRequestId,
                    value: amount,
                    currency: currency,
                    precision: precision,
                    adapterName: adapterName
                )
            }
        }

        let presenterName = String(describing: type(of: presenterVC))
        analytics.rewardedAdShowAttempt(
            entryPoint: watch.entryPoint,
            requestId: adRequestId,
            presenter: presenterName,
            adapterName: adapterName
        )
        recordDebugRewarded("rewarded_ad_show_attempt")

        ad.present(from: presenterVC) { [weak self] in
            let rewardType = ad.adReward.type
            let rewardAmount = ad.adReward.amount.doubleValue
            Task { @MainActor in
                self?.handleRewardEarned(
                    sessionToken: sessionToken,
                    rewardType: rewardType,
                    rewardAmount: rewardAmount
                )
            }
        }
    }

    private func failPresentation(
        watch: WatchRequest,
        adRequestId: String,
        errorCode: Int?,
        errorDomain: String?,
        reason: String,
        alreadyLogged: Bool = false
    ) {
        rewardedTimeoutTask?.cancel()
        rewardedTimeoutTask = nil
        activeWatchRequest = nil
        rewardedState = .failed
        rewardedUIState = .failed(entryPoint: watch.entryPoint, reason: reason)
        lastDiagnosticMessage = "Rewarded show failed (\(reason))"
        if !alreadyLogged {
            analytics.rewardedAdShowFailed(
                entryPoint: watch.entryPoint,
                requestId: adRequestId,
                errorCode: errorCode,
                errorDomain: errorDomain,
                reason: reason
            )
            recordDebugRewarded("rewarded_ad_show_failed:\(reason)")
        }
    }

    private func handleRewardEarned(
        sessionToken: String,
        rewardType: String,
        rewardAmount: Double
    ) {
        // Handle both normal order (reward before dismiss) and reversed order (dismiss before reward).
        var session: RewardedPresentationSession
        var wasAlreadyDismissed = false
        if let active = activeRewardedSession, active.sessionToken == sessionToken {
            session = active
        } else if let dismissed = recentlyDismissedSessions[sessionToken] {
            session = dismissed
            wasAlreadyDismissed = true
        } else {
            return
        }

        // Strict duplicate callback guard.
        guard !session.didEarnReward else { return }
        session.didEarnReward = true

        analytics.rewardedAdEarned(
            entryPoint: session.entryPoint,
            requestId: session.adRequestId,
            rewardType: rewardType,
            rewardAmount: rewardAmount
        )
        recordDebugRewarded("rewarded_ad_earned")

        // Immediately grant and persist the per-template pass so even force-quit before
        // ad dismissal preserves the user's earned reward.
        if !session.didGrantPass,
           let granted = onRewardEarned?(session.targetTemplate, sessionToken, session.entryPoint, session.adRequestId) {
            session.didGrantPass = true
            session.grantResult = granted
        }

        if wasAlreadyDismissed {
            recentlyDismissedSessions[sessionToken] = session
            if let granted = session.grantResult {
                adPassGrantNotification = AdPassGrantNotification(
                    template: session.targetTemplate,
                    entryPoint: session.entryPoint,
                    isRenewal: granted.isRenewal,
                    expiresAt: granted.expiresAt,
                    restoredPreferences: granted.restoredPreferences
                )
            }
        } else {
            activeRewardedSession = session
        }
    }

    private func pruneOldDismissedSessions(now: Date = Date()) {
        recentlyDismissedSessions = recentlyDismissedSessions.filter { _, session in
            guard let dismissedAt = session.dismissedAt else { return false }
            return now.timeIntervalSince(dismissedAt) < 60
        }
    }

    // MARK: - Consent, SDK start & Ad Inspector

    func prepareIfNeeded() async {
        guard isEligible, UIApplication.shared.applicationState != .background else { return }
        // A choice stored by an earlier launch already allows requests; never block
        // SDK initialization or ad loads while consent info refresh is pending or throttled.
        if ConsentInformation.shared.canRequestAds {
            await startSDKIfAllowed()
        }
        guard !didUpdateConsent, !isGatheringConsent else { return }
        if let retryAt = nextConsentRetryAt, Date() < retryAt {
            return
        }
        isGatheringConsent = true
        refreshBannerVisibility()
        defer {
            isGatheringConsent = false
            refreshBannerVisibility()
        }

        let parameters = RequestParameters()
        let updated = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            ConsentInformation.shared.requestConsentInfoUpdate(with: parameters) { [weak self] error in
                Task { @MainActor in
                    if let error {
                        self?.analytics.adConsentFailed(errorCode: (error as NSError).code, stage: "info_update")
                    }
                    continuation.resume(returning: error == nil)
                }
            }
        }

        requiresPrivacyOptions = ConsentInformation.shared.privacyOptionsRequirementStatus == .required
        guard isEligible, UIApplication.shared.applicationState != .background else { return }

        guard updated else {
            consentFailureCount += 1
            let delay = AdPolicy.consentRetryDelay(forFailureCount: consentFailureCount)
            nextConsentRetryAt = Date().addingTimeInterval(delay)
            // UMP can retain a valid prior choice when offline.
            await startSDKIfAllowed()
            return
        }

        do {
            let presenter = TopViewControllerResolver.topMostViewController()
            try await ConsentForm.loadAndPresentIfRequired(from: presenter)
        } catch {
            consentFailureCount += 1
            let delay = AdPolicy.consentRetryDelay(forFailureCount: consentFailureCount)
            nextConsentRetryAt = Date().addingTimeInterval(delay)
            analytics.adConsentFailed(errorCode: (error as NSError).code, stage: "load_and_present")
            await startSDKIfAllowed()
            return
        }

        didUpdateConsent = true
        consentFailureCount = 0
        nextConsentRetryAt = nil
        requiresPrivacyOptions = ConsentInformation.shared.privacyOptionsRequirementStatus == .required
        await startSDKIfAllowed()
    }

    /// Bounded readiness helper for user-triggered Rewarded Ad clicks so SDK/UMP
    /// initialization can never hang the user indefinitely.
    private func ensureSDKReadyForUserRequest(timeout: TimeInterval) async {
        if isReady { return }
        if ConsentInformation.shared.canRequestAds {
            await startSDKIfAllowed()
            if isReady { return }
        }
        let prepTask = Task { await self.prepareIfNeeded() }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if ConsentInformation.shared.canRequestAds {
                await startSDKIfAllowed()
                if isReady { return }
            }
            if !isGatheringConsent && didUpdateConsent {
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        _ = prepTask
        if ConsentInformation.shared.canRequestAds {
            await startSDKIfAllowed()
        }
    }

    private func startSDKIfAllowed() async {
        // Gate strictly on UMP's `canRequestAds`, never on ATT authorization or consentStatus == .obtained.
        guard isEligible, ConsentInformation.shared.canRequestAds else {
            isReady = false
            refreshBannerVisibility()
            discardAppOpenAd()
            discardInterstitialAd()
            discardRewardedAd()
            return
        }
        guard UIApplication.shared.applicationState != .background else { return }
        refreshMetaPrivacy()

        if !didStartSDK {
            MobileAds.shared.requestConfiguration.setPublisherFirstPartyIDEnabled(false)
            #if DEBUG
            if AdPolicy.usesProductionUnitsForQA, let testDevice = AdPolicy.qaTestDeviceIdentifier {
                MobileAds.shared.requestConfiguration.testDeviceIdentifiers = Self.qaTestDeviceCandidates(testDevice)
            }
            #endif
            didStartSDK = true
            sdkInitializationSummary = "starting"
            MobileAds.shared.start { [weak self] status in
                let summary = status.adapterStatusesByClassName
                    .sorted { $0.key < $1.key }
                    .map { name, adapter in
                        let short = name.replacingOccurrences(of: "GADMediationAdapter", with: "")
                        let state = adapter.state == .ready ? "ready" : "not_ready"
                        return "\(short):\(state)"
                    }
                    .joined(separator: ",")
                Task { @MainActor [weak self] in
                    self?.sdkInitializationSummary = summary.isEmpty ? "started" : summary
                }
            }
        }

        isReady = isEligible && ConsentInformation.shared.canRequestAds
        refreshBannerVisibility()
        if isReady {
            loadAppOpenAdIfNeeded()
            loadInterstitialAdIfNeeded()
        }
    }

    func refreshMetaPrivacy() {
        // On iOS 17+, Meta Audience Network reads OS ATT status directly.
        // On iOS 16, forward actual ATT status without ever tying ad eligibility to ATT grant.
        if #unavailable(iOS 17) {
            FBAdSettings.setAdvertiserTrackingEnabled(ATTrackingManager.trackingAuthorizationStatus == .authorized)
        }
        // Conservative Meta Limited Data Use with Meta geolocation.
        FBAdSettings.setDataProcessingOptions(["LDU"], country: 0, state: 0)
    }

    func presentPrivacyOptions() async throws {
        guard !isGatheringConsent, UIApplication.shared.applicationState == .active else { return }
        isGatheringConsent = true
        defer { isGatheringConsent = false }
        do {
            let presenter = TopViewControllerResolver.topMostViewController()
            try await ConsentForm.presentPrivacyOptionsForm(from: presenter)
        } catch {
            await startSDKIfAllowed()
            throw error
        }
        requiresPrivacyOptions = ConsentInformation.shared.privacyOptionsRequirementStatus == .required
        await startSDKIfAllowed()
    }

    /// Presents Google Mobile Ads Ad Inspector for device verification of mediation,
    /// ad units, adapters, and test ad requests.
    func presentAdInspector() async -> String? {
        guard case .ready(let vc) = await TopViewControllerResolver.resolveForPresentation(maxWait: 0.5) else {
            return "Unable to find active view controller for Ad Inspector."
        }
        let error: String? = await withCheckedContinuation { continuation in
            MobileAds.shared.presentAdInspector(from: vc) { error in
                #if DEBUG
                // Ad Inspector only opens on a registered test device; a clean close proves it.
                if error == nil { AdPolicy.qaTestDeviceVerified = true }
                NSLog("[LTN-Ads] adInspector closed error=%@ verified=%d", error?.localizedDescription ?? "none", AdPolicy.qaTestDeviceVerified)
                #endif
                continuation.resume(returning: error?.localizedDescription)
            }
        }
        #if DEBUG
        recordDebugRewarded(error == nil ? "qa_test_device_verified" : "qa_ad_inspector_failed")
        #endif
        return error
    }

    #if DEBUG
    /// Google hashes an app-scoped identifier for its test-device ID; register every
    /// plausible variant so Ad Inspector can confirm the match on device.
    private static func qaTestDeviceCandidates(_ explicit: String) -> [String] {
        if explicit != "auto" { return [explicit] }
        var identifiers = [UIDevice.current.identifierForVendor?.uuidString].compactMap { $0 }
        if ATTrackingManager.trackingAuthorizationStatus == .authorized {
            identifiers.append(ASIdentifierManager.shared().advertisingIdentifier.uuidString)
        }
        let variants = identifiers.flatMap { [$0, $0.lowercased(), $0.replacingOccurrences(of: "-", with: "")] }
        let hashes = variants.flatMap { value -> [String] in
            let hash = Insecure.MD5.hash(data: Data(value.utf8)).map { String(format: "%02x", $0) }.joined()
            return [hash, hash.uppercased()]
        }
        return Array(Set(hashes))
    }
    #endif

    // MARK: - Diagnostics helpers

    static func classifyAdError(_ error: NSError) -> String {
        // Separate local code/configuration problems from external supply/network errors.
        if error.domain == NSURLErrorDomain {
            return "network_error"
        }
        // GoogleMobileAds RequestError codes:
        // 0 = invalidRequest, 1 = noFill, 2 = networkError, 3 = serverError,
        // 4 = osVersionTooLow, 5 = timeout, 9 = noFillMediation
        switch error.code {
        case 0: return "invalid_request"
        case 1, 9: return "no_fill"
        case 2: return "sdk_network_error"
        case 3: return "server_error"
        case 5: return "sdk_timeout"
        default: return "ad_error_\(error.code)"
        }
    }

    private func recordDebugAppOpen(_ event: String) {
        #if DEBUG
        qaLastEvent = event
        NSLog("[LTN-Ads] appOpen event=%@ unit=%@ eligible=%d ready=%d diag=%@", event, AdPolicy.appOpenUnitID, isEligible, isReady, lastDiagnosticMessage)
        #endif
    }

    private func recordDebugRewarded(_ event: String) {
        #if DEBUG
        qaLastRewardedEvent = event
        NSLog("[LTN-Ads] rewarded event=%@ unit=%@ state=%@ diag=%@", event, AdPolicy.rewardedUnitID ?? "none", rewardedState.rawValue, lastDiagnosticMessage)
        #endif
    }
}

// MARK: - FullScreenContentDelegate

extension AdService: FullScreenContentDelegate {
    func adDidRecordImpression(_ ad: FullScreenPresentingAd) {
        if ad === presentedRewardedAd, var session = activeRewardedSession {
            session.didRecordImpression = true
            activeRewardedSession = session
            analytics.rewardedAdImpression(
                entryPoint: session.entryPoint,
                requestId: session.adRequestId,
                adapterName: session.adapterName
            )
            recordDebugRewarded("rewarded_ad_impression")
        } else if ad === presentedAppOpenAd {
            presentedAppOpenRecordedImpression = true
            let count = frequencyStore.incrementAppOpenImpressionCount()
            analytics.appOpenAdImpression(
                requestId: presentedAppOpenRequestId ?? "unknown",
                dailyCount: count,
                adapterName: presentedAppOpenAdapter
            )
            recordDebugAppOpen("app_open_ad_impression")
        } else if ad === presentedInterstitialAd {
            presentedInterstitialRecordedImpression = true
            analytics.interstitialAdImpression(
                entryPoint: presentedInterstitialEntryPoint ?? AdPolicy.defaultInterstitialPlacement,
                requestId: presentedInterstitialRequestId ?? "unknown",
                adapterName: presentedInterstitialAdapter
            )
        }
    }

    func ad(_ ad: FullScreenPresentingAd, didFailToPresentFullScreenContentWithError error: Error) {
        let nsError = error as NSError
        if ad === presentedRewardedAd {
            let session = activeRewardedSession
            presentedRewardedAd = nil
            activeRewardedSession = nil
            rewardedState = .failed
            isFullScreenAdPresenting = presentedAppOpenAd != nil || presentedInterstitialAd != nil

            let entryPoint = session?.entryPoint ?? AdPolicy.defaultRewardedPlacement
            let reqId = session?.adRequestId ?? "unknown"
            analytics.rewardedAdShowFailed(
                entryPoint: entryPoint,
                requestId: reqId,
                errorCode: nsError.code,
                errorDomain: nsError.domain,
                reason: Self.classifyAdError(nsError)
            )
            recordDebugRewarded("rewarded_ad_show_failed:\(nsError.code)")
            rewardedUIState = .failed(entryPoint: entryPoint, reason: Self.classifyAdError(nsError))
        } else if ad === presentedAppOpenAd {
            let reqId = presentedAppOpenRequestId ?? "unknown"
            analytics.appOpenAdShowFailed(
                requestId: reqId,
                errorCode: nsError.code,
                errorDomain: nsError.domain,
                reason: Self.classifyAdError(nsError)
            )
            recordDebugAppOpen("app_open_ad_show_failed:\(nsError.code)")
            finishPresentedAppOpenAd(unexpectedCleanup: true)
        } else if ad === presentedInterstitialAd {
            let reqId = presentedInterstitialRequestId ?? "unknown"
            let entryPoint = presentedInterstitialEntryPoint ?? AdPolicy.defaultInterstitialPlacement
            analytics.interstitialAdShowFailed(
                entryPoint: entryPoint,
                requestId: reqId,
                errorCode: nsError.code,
                errorDomain: nsError.domain,
                reason: Self.classifyAdError(nsError)
            )
            finishPresentedInterstitialAd(unexpectedCleanup: true)
        }
    }

    func adDidDismissFullScreenContent(_ ad: FullScreenPresentingAd) {
        if ad === presentedRewardedAd {
            let now = Date()
            lastFullScreenAdDismissedAt = now
            frequencyStore.recordFullScreenAdDismissed(at: now)

            var finishedSession = activeRewardedSession
            finishedSession?.didDismiss = true
            finishedSession?.dismissedAt = now
            if let finishedSession {
                recentlyDismissedSessions[finishedSession.sessionToken] = finishedSession
                pruneOldDismissedSessions(now: now)
                analytics.rewardedAdDismissed(
                    entryPoint: finishedSession.entryPoint,
                    requestId: finishedSession.adRequestId,
                    earnedReward: finishedSession.didEarnReward,
                    impressionRecorded: finishedSession.didRecordImpression
                )
            }

            presentedRewardedAd = nil
            activeRewardedSession = nil
            isFullScreenAdPresenting = presentedAppOpenAd != nil || presentedInterstitialAd != nil
            rewardedState = .dismissed
            rewardedState = .idle
            recordDebugRewarded("rewarded_ad_dismissed")

            if let finishedSession, finishedSession.didEarnReward, let granted = finishedSession.grantResult {
                adPassGrantNotification = AdPassGrantNotification(
                    template: finishedSession.targetTemplate,
                    entryPoint: finishedSession.entryPoint,
                    isRenewal: granted.isRenewal,
                    expiresAt: granted.expiresAt,
                    restoredPreferences: granted.restoredPreferences
                )
            }
        } else if ad === presentedAppOpenAd {
            finishPresentedAppOpenAd(unexpectedCleanup: false)
        } else if ad === presentedInterstitialAd {
            finishPresentedInterstitialAd(unexpectedCleanup: false)
        }
    }
}
