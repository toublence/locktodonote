import ActivityKit
import AppIntents
import Foundation
import LockTodoNoteShared

// Photo Quick Actions buttons. Like the other Live Activity intents these are
// compiled into both the app and the widget extension; as `LiveActivityIntent`s
// iOS runs them in the app's process, so the state change happens without
// opening the app. All rules live in `PhotoQuickActionEngine` (shared package)
// so the in-app controls behave identically.

/// Tapping a photo: completes its todo, or starts its timer.
@available(iOS 16.2, iOSApplicationExtension 16.2, *)
struct PhotoQuickTapIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Photo quick action"
    static let isDiscoverable: Bool = false
    static let openAppWhenRun = false

    @Parameter(title: "Button ID") var buttonId: String

    init() {}
    init(buttonId: String) { self.buttonId = buttonId }

    func perform() async throws -> some IntentResult {
        let outcome = PhotoQuickActionEngine().tap(buttonId: buttonId)
        await PhotoQuickActionSupport.finish(outcome, action: "tap")
        return .result()
    }
}

@available(iOS 16.2, iOSApplicationExtension 16.2, *)
struct PhotoQuickTimerControlIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Photo quick timer"
    static let isDiscoverable: Bool = false
    static let openAppWhenRun = false

    /// `pause`, `resume` or `stop`.
    @Parameter(title: "Action") var action: String
    /// Ties the button to the timer it was drawn for, so a stale tap is ignored.
    @Parameter(title: "Session ID") var sessionId: String

    init() {}
    init(action: String, sessionId: String) {
        self.action = action
        self.sessionId = sessionId
    }

    func perform() async throws -> some IntentResult {
        let engine = PhotoQuickActionEngine()
        let outcome: PhotoQuickActionEngine.Outcome
        switch action {
        case "pause": outcome = engine.pauseTimer(sessionId: sessionId)
        case "resume": outcome = engine.resumeTimer(sessionId: sessionId)
        case "stop": outcome = engine.stopTimer(sessionId: sessionId)
        default: outcome = .noChange
        }
        await PhotoQuickActionSupport.finish(outcome, action: action)
        return .result()
    }
}

/// "↶ Undo": removes the record the button was drawn for.
@available(iOS 16.2, iOSApplicationExtension 16.2, *)
struct PhotoQuickUndoIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Undo photo quick record"
    static let isDiscoverable: Bool = false
    static let openAppWhenRun = false

    @Parameter(title: "Record ID") var recordId: String

    init() {}
    init(recordId: String) { self.recordId = recordId }

    func perform() async throws -> some IntentResult {
        let outcome = PhotoQuickActionEngine().undo(recordId: recordId)
        await PhotoQuickActionSupport.finish(outcome, action: "undo")
        return .result()
    }
}

@available(iOS 16.2, iOSApplicationExtension 16.2, *)
enum PhotoQuickActionSupport {
    /// Mirrors the side effects of `ToggleTodoIntent` for a completed todo, then
    /// pushes the new state to the Lock Screen and tells a running app to reload.
    static func finish(_ outcome: PhotoQuickActionEngine.Outcome, action: String) async {
        let store = AppGroupStore()
        var completedTodoId: String?
        switch outcome {
        case .completed(let todoId): completedTodoId = todoId
        case .timerStopped(_, let todoId): completedTodoId = todoId
        default: break
        }

        if let completedTodoId,
           let cardID = completedTodoId.split(separator: ":", maxSplits: 1).first,
           let identifier = AppleReminderMirror.reminderID(from: String(cardID)) {
            try? await MainActor.run {
                try AppleRemindersClient.setCompleted(identifier: identifier, isCompleted: true, store: store)
            }
        }

        // Even a no-op refreshes: the tap may come from a card drawn before a
        // change made elsewhere, and redrawing shows the real state.
        await pushToLockScreen(store: store)
        if outcome.changedState {
            store.postDataChangedNotification()
            // Count the "N hours since the last one" reminder from this record.
            await PhotoQuickReminderScheduler.reschedule(store: store)
        }
        if completedTodoId != nil {
            ReviewEligibilityRecorder(store: store).record(
                .todoCompleted(lockScreenInteraction: true),
                trigger: "photo_quick_action_completed"
            )
        }
        // The undo button shows only for a moment after a new record. A Live
        // Activity cannot redraw itself, so push once more when the window ends.
        switch outcome {
        case .completed, .timerStopped:
            try? await Task.sleep(nanoseconds: UInt64((PhotoQuickActionResolver.undoWindow + 0.3) * 1_000_000_000))
            await pushToLockScreen(store: store)
        default:
            break
        }

        store.enqueueAnalyticsEvent(
            name: "photo_quick_action",
            parameters: [
                "source": "live_activity",
                "action": action,
                "result": analyticsResult(outcome),
                "completed_todo": completedTodoId != nil,
            ]
        )
        if outcome.changedState {
            store.enqueueAnalyticsEvent(
                name: "photo_quick_action_used",
                parameters: [
                    "source": "live_activity",
                    "action": action,
                    "result": analyticsResult(outcome),
                ]
            )
        }
    }

    private static func pushToLockScreen(store: AppGroupStore) async {
        let scheduled = (try? SmartLockScreenSchedule.load(store: store))?.isEnabled == true
        if let payload = ShortcutSupport.rebuiltDashboardPayload(store: store, previewOnly: scheduled)
            ?? store.dashboardState() {
            store.saveDashboardState(payload, reloadWidget: false)
            await ShortcutSupport.updateActivities(with: payload)
        }
    }

    private static func analyticsResult(_ outcome: PhotoQuickActionEngine.Outcome) -> String {
        switch outcome {
        case .completed: "completed"
        case .alreadyDone: "already_done"
        case .timerStarted: "timer_started"
        case .timerBusy: "timer_busy"
        case .timerPaused: "timer_paused"
        case .timerResumed: "timer_resumed"
        case .timerStopped: "timer_stopped"
        case .undone: "undone"
        case .noChange: "no_change"
        case .buttonNotFound: "button_not_found"
        case .failed: "failed"
        }
    }
}
