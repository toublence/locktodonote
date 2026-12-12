import ActivityKit
import Foundation
import LockTodoNoteShared
import UIKit

/// Starts, refreshes, and ends the Lock Screen card.
///
/// This replaces the Flutter MethodChannel bridge: the snapshot no longer makes
/// a round trip through a `[String: Any]` dictionary, so the app and the
/// extension now share one typed model.
@MainActor
final class LiveActivityService: ObservableObject {
    /// ActivityKit keeps an activity active for at most eight hours.
    static let activityDuration: TimeInterval = 8 * 60 * 60

    @Published private(set) var state: ActivityState = .notStarted
    @Published private(set) var hasPendingStartRequest = false

    private let store: AppGroupStore
    private let applicationStateProvider: @MainActor () -> UIApplication.State
    private let activitiesEnabledProvider: @MainActor () -> Bool
    private var pendingStartRequest: (snapshot: DashboardSnapshot, isPro: Bool)?

    init(
        store: AppGroupStore = AppGroupStore(),
        applicationStateProvider: @escaping @MainActor () -> UIApplication.State = { UIApplication.shared.applicationState },
        activitiesEnabledProvider: (@MainActor () -> Bool)? = nil
    ) {
        self.store = store
        self.applicationStateProvider = applicationStateProvider
        self.activitiesEnabledProvider = activitiesEnabledProvider ?? {
            if #available(iOS 16.2, *) {
                return ActivityAuthorizationInfo().areActivitiesEnabled
            }
            return false
        }
        refreshState()
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil
        )
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    var isForegroundActive: Bool {
        applicationStateProvider() == .active
    }

    var isSupportedAndEnabled: Bool {
        guard #available(iOS 16.2, *) else { return false }
        return activitiesEnabledProvider()
    }

    enum ActivityState: Equatable {
        case notStarted
        case active(startedAt: Date)
        case possiblyExpired
        case ended
        case dismissed
        case missing
        case unsupported(reason: String)

        var isRunning: Bool {
            switch self {
            case .active: true
            case .possiblyExpired, .ended, .dismissed, .missing, .notStarted, .unsupported: false
            }
        }

        var recoveryRequired: Bool {
            switch self {
            case .possiblyExpired, .ended, .missing: true
            case .active, .dismissed, .notStarted, .unsupported: false
            }
        }

        var analyticsName: String {
            switch self {
            case .active: "running"
            case .possiblyExpired: "stale"
            case .ended: "ended"
            case .dismissed: "dismissed"
            case .missing: "missing"
            case .notStarted: "not_started"
            case .unsupported(let reason): "unsupported_\(reason)"
            }
        }
    }

    enum LiveActivityError: LocalizedError, Equatable {
        case unsupportedOSVersion
        case disabledInSettings
        case deferredUntilForeground
        case startFailed(String)

        var errorDescription: String? {
            switch self {
            case .unsupportedOSVersion:
                appString(localized: "liveActivity.unsupported",
                    defaultValue: "Live Activities need iOS 16.2 or later."
                )
            case .disabledInSettings:
                appString(localized: "liveActivity.disabled",
                    defaultValue: "Live Activities are turned off for LockTodoNote in Settings."
                )
            case .deferredUntilForeground:
                nil
            case .startFailed(let detail):
                detail
            }
        }

        /// Reason string for the analytics failure event.
        var analyticsReason: String {
            switch self {
            case .unsupportedOSVersion: "unsupported_os"
            case .disabledInSettings: "activities_disabled"
            case .deferredUntilForeground: "not_foreground"
            case .startFailed: "request_failed"
            }
        }

        var requiresWidgetFallback: Bool {
            switch self {
            case .unsupportedOSVersion, .disabledInSettings: true
            case .deferredUntilForeground, .startFailed: false
            }
        }
    }

    private func staleDate(now: Date = Date()) -> Date {
        let expiry = now.addingTimeInterval(Self.activityDuration)
        guard store.defaults?.object(forKey: FlutterPreferenceKeys.followToday) as? Bool ?? true else { return expiry }
        let midnight = Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: now)) ?? expiry
        return min(expiry, midnight)
    }

    // MARK: - Lifecycle

    /// Queues a start request to run automatically when the app returns to `.active`.
    func enqueuePendingStart(snapshot: DashboardSnapshot, isPro: Bool) {
        store.saveDashboardState(snapshot.dictionary(isPro: isPro))
        pendingStartRequest = (snapshot: snapshot, isPro: isPro)
        hasPendingStartRequest = true
    }

    @objc private func handleDidBecomeActive() {
        Task { [weak self] in
            await self?.flushPendingStartIfNeeded()
        }
    }

    /// Executes any deferred start request once the app is back in `.active`.
    func flushPendingStartIfNeeded() async {
        guard isForegroundActive, isSupportedAndEnabled, let pending = pendingStartRequest else { return }
        pendingStartRequest = nil
        hasPendingStartRequest = false
        try? await start(snapshot: pending.snapshot, isPro: pending.isPro)
    }

    /// Publishes the snapshot and updates an already-active Live Activity, or
    /// starts a fresh one when none is active and the app is in `.active`.
    func start(snapshot: DashboardSnapshot, isPro: Bool) async throws {
        guard #available(iOS 16.2, *) else {
            refreshState()
            throw LiveActivityError.unsupportedOSVersion
        }
        guard activitiesEnabledProvider() else {
            pendingStartRequest = nil
            hasPendingStartRequest = false
            refreshState()
            throw LiveActivityError.disabledInSettings
        }

        store.saveDashboardState(snapshot.dictionary(isPro: isPro))

        let sanitizedState = GlanceDashboardAttributes.ContentState(snapshot: snapshot).sanitizedForLiveActivity()
        let hasActiveActivity = Activity<GlanceDashboardAttributes>.activities
            .contains { $0.activityState == .active }
        if hasActiveActivity {
            store.defaults?.set(false, forKey: FlutterPreferenceKeys.explicitlyStoppedLiveActivity)
            pendingStartRequest = nil
            hasPendingStartRequest = false
            let content = ActivityContent(state: sanitizedState, staleDate: staleDate())
            // Read `activities` fresh per loop (as `endAll()` does): a non-Sendable
            // Activity held in a local array cannot be sent under Swift 6 checking.
            for activity in Activity<GlanceDashboardAttributes>.activities where activity.activityState == .active {
                await activity.update(content)
            }
            for stale in Activity<GlanceDashboardAttributes>.activities where stale.activityState != .active {
                await stale.end(nil, dismissalPolicy: .immediate)
            }
            refreshState()
            return
        }

        // ActivityKit rejects Activity.request when the app is not foreground `.active`.
        // Defer safely until didBecomeActive instead of failing with visibility errors.
        guard isForegroundActive else {
            enqueuePendingStart(snapshot: snapshot, isPro: isPro)
            throw LiveActivityError.deferredUntilForeground
        }

        pendingStartRequest = nil
        hasPendingStartRequest = false
        await endAll()
        store.defaults?.set(false, forKey: FlutterPreferenceKeys.explicitlyStoppedLiveActivity)
        store.defaults?.removeObject(forKey: AppGroupKeys.liveActivityStartedAt)

        do {
            _ = try Activity.request(
                attributes: GlanceDashboardAttributes(),
                content: ActivityContent(
                    state: sanitizedState,
                    staleDate: staleDate()
                ),
                pushType: nil
            )
            store.defaults?.set(
                Date().timeIntervalSince1970,
                forKey: AppGroupKeys.liveActivityStartedAt
            )
            store.defaults?.removeObject(forKey: AppGroupKeys.liveActivityStaleLogged)
            refreshState()
        } catch {
            refreshState()
            throw LiveActivityError.startFailed(error.localizedDescription)
        }
    }

    /// Pushes new content to the running activity, or starts one if the user
    /// has content but no activity — the Flutter bridge did the same.
    func update(snapshot: DashboardSnapshot, isPro: Bool) async {
        guard #available(iOS 16.2, *) else { return }
        store.saveDashboardState(snapshot.dictionary(isPro: isPro))
        guard activitiesEnabledProvider() else { return }

        let activities = Activity<GlanceDashboardAttributes>.activities
        guard !activities.isEmpty else { return }

        let content = ActivityContent(
            state: GlanceDashboardAttributes.ContentState(snapshot: snapshot).sanitizedForLiveActivity(),
            staleDate: staleDate()
        )
        for activity in activities {
            await activity.update(content)
        }
        refreshState()
    }

    func end(userInitiated: Bool = true) async {
        if userInitiated {
            store.defaults?.set(true, forKey: FlutterPreferenceKeys.explicitlyStoppedLiveActivity)
        }
        await endAll()
        store.defaults?.removeObject(forKey: AppGroupKeys.liveActivityStartedAt)
        refreshState()
    }

    private func endAll() async {
        guard #available(iOS 16.2, *) else { return }
        for activity in Activity<GlanceDashboardAttributes>.activities {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    // MARK: - State

    func refreshState() {
        guard #available(iOS 16.2, *) else {
            state = .unsupported(reason: "os")
            return
        }
        guard activitiesEnabledProvider() else {
            state = .unsupported(reason: "disabled")
            return
        }
        guard let activity = Activity<GlanceDashboardAttributes>.activities.first else {
            if store.defaults?.bool(forKey: FlutterPreferenceKeys.explicitlyStoppedLiveActivity) == true {
                state = .dismissed
            } else if store.defaults?.bool(forKey: FlutterPreferenceKeys.liveActivityStarted) == true {
                state = .missing
            } else {
                state = .notStarted
            }
            return
        }
        let storedStartedAt = store.defaults?.double(forKey: AppGroupKeys.liveActivityStartedAt) ?? 0
        let startedAt = storedStartedAt > 0
            ? Date(timeIntervalSince1970: storedStartedAt)
            : Date(timeIntervalSince1970: activity.content.state.updatedAt)
        switch activity.activityState {
        case .pending:
            state = .notStarted
        case .active:
            state = .active(startedAt: startedAt)
        case .stale:
            state = .possiblyExpired
        case .ended:
            state = .ended
        case .dismissed:
            state = .dismissed
            store.defaults?.set(true, forKey: FlutterPreferenceKeys.explicitlyStoppedLiveActivity)
        @unknown default:
            state = .missing
        }
    }
}
