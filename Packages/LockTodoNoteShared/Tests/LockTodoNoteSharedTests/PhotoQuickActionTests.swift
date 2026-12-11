import Foundation
import Testing
@testable import LockTodoNoteShared

struct PhotoQuickActionTests {
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul")!
        return calendar
    }()

    private func date(_ day: Int, _ hour: Int = 9, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    private func todoCard(id: String, itemId: String, day: Int, text: String = "Read",
                          isDone: Bool = false, recurrence: TodoRecurrence = .none,
                          recurrenceId: String? = nil) -> Card {
        var item = ChecklistItem(id: itemId, text: text, isDone: isDone, recurrence: recurrence, recurrenceId: recurrenceId)
        if isDone { item = item.markingDone(at: date(day, 8), source: "app", calendar: calendar) }
        return Card(id: id, title: text, type: .checklist, checklistItems: [item],
                    targetDateTime: date(day, 0), createdAt: date(day, 0), updatedAt: date(day, 0))
    }

    @Test func resolvesPlainTodoByItemIdAfterRolloverSplit() {
        let button = PhotoQuickActionButton(title: "Read", linkedCardId: "old", linkedItemId: "item-1")
        let carried = todoCard(id: "carried", itemId: "item-1", day: 11)
        let resolution = PhotoQuickActionResolver.resolve(button, in: [carried], pending: [], now: date(11), calendar: calendar)
        #expect(resolution.todo?.compositeId == "carried:item-1")
        #expect(resolution.todo?.isDone == false)
    }

    @Test func pendingCompletionCountsAsDone() {
        let button = PhotoQuickActionButton(title: "Read", linkedCardId: "c", linkedItemId: "i")
        let pending = [PendingCompletedTodo(id: "c:i", completedAt: date(11, 10), source: "photo_quick_action")]
        let resolution = PhotoQuickActionResolver.resolve(
            button, in: [todoCard(id: "c", itemId: "i", day: 11)], pending: pending, now: date(11, 12), calendar: calendar
        )
        #expect(resolution.todo?.isDone == true)
        #expect(resolution.todo?.completedToday == date(11, 10))
    }

    @Test func repeatingTodoResolvesTodaysOccurrenceOnly() {
        let button = PhotoQuickActionButton(title: "Walk", linkedSeriesId: "series")
        let yesterday = todoCard(id: "y", itemId: "y-item-0", day: 10, isDone: true, recurrence: .daily, recurrenceId: "series")
        let unresolved = PhotoQuickActionResolver.resolve(button, in: [yesterday], pending: [], now: date(11), calendar: calendar)
        #expect(unresolved == .needsMaterialization)

        let today = todoCard(id: "t", itemId: "t-item-0", day: 11, recurrence: .daily, recurrenceId: "series")
        let resolved = PhotoQuickActionResolver.resolve(button, in: [yesterday, today], pending: [], now: date(11), calendar: calendar)
        #expect(resolved.todo?.compositeId == "t:t-item-0")
        #expect(resolved.todo?.isDone == false)
    }

    @Test func deletedTodoIsMissing() {
        let button = PhotoQuickActionButton(title: "Gone", linkedCardId: "c", linkedItemId: "i")
        #expect(PhotoQuickActionResolver.resolve(button, in: [], pending: [], now: date(11), calendar: calendar) == .missing)
    }

    @Test func timerElapsedIgnoresPausedTime() {
        var timer = PhotoQuickTimerState(buttonId: "b", startedAt: date(11, 9), segmentStartedAt: date(11, 9))
        #expect(timer.elapsed(at: date(11, 9, 10)) == 600)
        // Pause at 9:10, resume at 9:30, read at 9:35 → 15 minutes.
        timer.accumulated = 600
        timer.segmentStartedAt = nil
        #expect(timer.elapsed(at: date(11, 9, 30)) == 600)
        timer.segmentStartedAt = date(11, 9, 30)
        #expect(timer.elapsed(at: date(11, 9, 35)) == 900)
        #expect(timer.displayStartDate(at: date(11, 9, 35)) == date(11, 9, 20))
    }

    @Test func activityStateMarksDoneButtonsAndTimer() {
        let instant = PhotoQuickActionButton(id: "a", title: "Feed", mode: .instantComplete, linkedCardId: "c", linkedItemId: "i")
        let unlinked = PhotoQuickActionButton(id: "b", title: "Nap", mode: .instantComplete)
        let timerButton = PhotoQuickActionButton(id: "t", title: "Read", mode: .timerRecord)
        let config = PhotoQuickActionConfig(buttons: [instant, unlinked, timerButton])
        let records = [
            PhotoQuickRecord(id: "check-b-2026-11-11", buttonId: "b", title: "Nap", kind: .check,
                             startedAt: date(11, 8), endedAt: date(11, 8), duration: 0, dateKey: "2026-11-11"),
            PhotoQuickRecord(id: "s1", buttonId: "t", title: "Read", kind: .timer,
                             startedAt: date(11, 7), endedAt: date(11, 7, 30), duration: 1800, dateKey: "2026-11-11"),
            PhotoQuickRecord(id: "s0", buttonId: "t", title: "Read", kind: .timer,
                             startedAt: date(10, 7), endedAt: date(10, 7, 30), duration: 1800, dateKey: "2026-11-10"),
        ]
        let timer = PhotoQuickTimerState(buttonId: "t", startedAt: date(11, 9), segmentStartedAt: date(11, 9))
        let state = PhotoQuickActionResolver.activityState(
            config: config, cards: [todoCard(id: "c", itemId: "i", day: 11)], pending: [],
            timer: timer, records: records, now: date(11, 9, 5), calendar: calendar
        )
        #expect(state.buttons.map(\.isDone) == [false, true, true])
        #expect(state.buttons[2].todaySeconds == 1800)
        #expect(state.doneCount == 2)
        #expect(state.timer?.runningSince == date(11, 9).timeIntervalSince1970)
        #expect(state.timer?.pausedElapsed == nil)
    }

    @Test func everyTapIsCountedAndYesterdayIsIgnored() {
        let button = PhotoQuickActionButton(id: "f", title: "Feed", mode: .instantComplete)
        func tap(_ id: String, _ day: Int, _ hour: Int) -> PhotoQuickRecord {
            PhotoQuickRecord(id: id, buttonId: "f", title: "Feed", kind: .check, startedAt: date(day, hour),
                             endedAt: date(day, hour), duration: 0, dateKey: "2026-11-\(day)")
        }
        let state = PhotoQuickActionResolver.activityState(
            config: PhotoQuickActionConfig(buttons: [button]), cards: [], pending: [], timer: nil,
            records: [tap("y", 10, 22), tap("a", 11, 7), tap("b", 11, 10), tap("c", 11, 13)],
            now: date(11, 14), calendar: calendar
        )
        #expect(state.buttons[0].todayCount == 3)
        #expect(state.buttons[0].doneAt == date(11, 13).timeIntervalSince1970)
        #expect(state.doneCount == 3)
    }

    @Test func headerShowsTitleAndDayCount() {
        let anchor = date(1).addingTimeInterval(-287 * 86_400) // 287 days before Nov 1
        func header(_ title: String?, _ anchorDate: Date?) -> String? {
            PhotoQuickActionsActivityState(buttons: [], timer: nil, doneCount: 0, dateKey: "",
                                           title: title, anchorDate: anchorDate?.timeIntervalSince1970)
                .headerText(now: date(1, 12), calendar: calendar)
        }
        #expect(header("민지", anchor) == "민지 D+287")
        #expect(header("민지", nil) == "민지")
        #expect(header("  ", anchor) == "D+287")
        #expect(header(nil, nil) == nil)
        #expect(PhotoQuickActionConfig.dayCountText(anchor: date(1), now: date(1, 23), calendar: calendar) == "D-Day")
    }

    @Test func goalProgressShowsTapsOrMinutes() {
        let taps = PhotoQuickButtonActivityState(id: "a", title: "Water", photoFileName: nil, symbolName: "drop",
            mode: "instantComplete", isDone: true, todayCount: 3, dailyGoal: 8)
        #expect(taps.progressText(minutesSuffix: "분") == "3/8")
        #expect(!taps.goalReached)
        let timer = PhotoQuickButtonActivityState(id: "b", title: "Read", photoFileName: nil, symbolName: "book",
            mode: "timerRecord", isDone: true, todaySeconds: 1830, todayCount: 1, dailyGoal: 30)
        #expect(timer.progressText(minutesSuffix: "분") == "✓30분")
        let over = PhotoQuickButtonActivityState(id: "d", title: "Wash", photoFileName: nil, symbolName: "x",
            mode: "instantComplete", isDone: true, todayCount: 10, dailyGoal: 5)
        #expect(over.progressText(minutesSuffix: "분") == "✓10")
        #expect(timer.goalReached)
        let plain = PhotoQuickButtonActivityState(id: "c", title: "X", photoFileName: nil, symbolName: "x",
            mode: "instantComplete", isDone: false)
        #expect(plain.progressText(minutesSuffix: "분") == nil)
    }

    @Test func reminderCountsFromLastRecordAndStopsAtGoal() {
        let button = PhotoQuickActionButton(id: "w", title: "Water", dailyGoal: 2, remindAfterMinutes: 180)
        func tap(_ id: String, _ hour: Int) -> PhotoQuickRecord {
            PhotoQuickRecord(id: id, buttonId: "w", title: "Water", kind: .check, startedAt: date(11, hour),
                             endedAt: date(11, hour), duration: 0, dateKey: "2026-11-11")
        }
        let one = PhotoQuickReminderScheduler.nextFireDate(
            for: button, records: [tap("a", 9)], runningTimerButtonId: nil, now: date(11, 10), calendar: calendar)
        #expect(one == date(11, 12))
        let met = PhotoQuickReminderScheduler.nextFireDate(
            for: button, records: [tap("a", 9), tap("b", 10)], runningTimerButtonId: nil, now: date(11, 10), calendar: calendar)
        #expect(met == nil)
        let passed = PhotoQuickReminderScheduler.nextFireDate(
            for: button, records: [tap("a", 9)], runningTimerButtonId: nil, now: date(11, 13), calendar: calendar)
        #expect(passed == nil)
        #expect(PhotoQuickReminderScheduler.intervalText(minutes: 90, korean: true) == "1시간 30분")
    }

    @Test func undoOffersTodaysLatestRecordOnly() {
        let button = PhotoQuickActionButton(id: "f", title: "Wash", mode: .instantComplete)
        func tap(_ id: String, _ day: Int, _ hour: Int) -> PhotoQuickRecord {
            PhotoQuickRecord(id: id, buttonId: "f", title: "Wash", kind: .check, startedAt: date(day, hour),
                             endedAt: date(day, hour), duration: 0, dateKey: "2026-11-\(day)")
        }
        func state(_ records: [PhotoQuickRecord], secondsAfter: TimeInterval) -> PhotoQuickActionsActivityState {
            PhotoQuickActionResolver.activityState(config: PhotoQuickActionConfig(buttons: [button]), cards: [],
                pending: [], timer: nil, records: records, now: date(11, 13).addingTimeInterval(secondsAfter),
                calendar: calendar)
        }
        let records = [tap("a", 11, 7), tap("b", 11, 13), tap("c", 11, 9)]
        // Right after the tap: offered for the newest record.
        #expect(state(records, secondsAfter: 1).undoRecordId == "b")
        #expect(state(records, secondsAfter: 1).undoTitle == "Wash")
        // A few seconds later it is gone again.
        #expect(state(records, secondsAfter: 4).undoRecordId == nil)
    }

    @Test func contentStateDecodesPayloadsWithoutNewField() throws {
        let legacy = try JSONEncoder().encode(DashboardActivityState(doneCount: 1, totalCount: 2))
        var json = try JSONSerialization.jsonObject(with: legacy) as! [String: Any]
        json.removeValue(forKey: "photoQuickActions")
        let decoded = try JSONDecoder().decode(
            DashboardActivityState.self, from: JSONSerialization.data(withJSONObject: json)
        )
        #expect(decoded.photoQuickActions == nil)
        #expect(decoded.doneCount == 1)
    }

    @Test func configDecodesLenientlyAndCapsAtFour() throws {
        let json = #"{"buttons":[{"id":"a","title":"A"},{"id":"b","title":"B","mode":"timerRecord"}]}"#
        let config = try JSONDecoder().decode(PhotoQuickActionConfig.self, from: Data(json.utf8))
        #expect(config.buttons[0].mode == .instantComplete)
        #expect(config.buttons[1].mode == .timerRecord)
        #expect(config.buttons[1].autoCompleteOnStop)
        let five = PhotoQuickActionConfig(buttons: (0..<5).map { PhotoQuickActionButton(title: "\($0)") })
        #expect(five.buttons.count == 4)
    }

    @Test func templateIsProAndGatesExpandedFeaturesToPro() {
        let settings = LockScreenSettings(template: .photoQuickActions)
        // Photo Quick Actions is a Pro template like the others: locked for free
        // users, unlocked by Pro or its own 24-hour ad pass.
        #expect(LockScreenTemplate.photoQuickActions.proFeature == .photoQuickActionsTemplate)
        var entitlement = Entitlement.none
        #expect(!entitlement.canUse(template: .photoQuickActions))
        #expect(!entitlement.canUse(.photoQuickActionsTemplate))
        #expect(!entitlement.canUse(.photoQuickMultipleButtons))
        #expect(!entitlement.canUse(.photoQuickTimerMode))
        #expect(!entitlement.canUse(.photoQuickDailyGoal))
        #expect(!entitlement.canUse(.photoQuickReminder))
        #expect(!entitlement.canUse(.photoQuickHeader))
        // Ad Pass and remaining starter trial unlock all Pro features.
        entitlement.adPassActive = true
        #expect(ProFeature.allCases.allSatisfy { entitlement.canUse($0) })
        #expect(settings.resolveShortcutTarget() == .todo)
        #expect(LockScreenTemplate(fromStored: "photoQuickActions") == .photoQuickActions)
    }
}
