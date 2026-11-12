import Foundation

// MARK: - Configuration

/// What tapping a photo on the Lock Screen does.
public enum PhotoQuickActionMode: String, Codable, Hashable, Sendable, CaseIterable {
    /// Every tap is logged with its time (and completes the linked todo once).
    case instantComplete
    /// Starts a timer; stopping it saves the elapsed time as a record.
    case timerRecord

    public init(fromStored value: String?) {
        self = PhotoQuickActionMode(rawValue: value ?? "") ?? .instantComplete
    }
}

/// One circular photo button on the Photo Quick Actions template.
///
/// The todo link keeps three ids on purpose. `linkedItemId` survives a
/// rollover split (the carried card gets a new id, the item keeps its own),
/// and `linkedSeriesId` finds today's occurrence of a repeating todo, whose
/// card and item ids change every day.
public struct PhotoQuickActionButton: Codable, Hashable, Identifiable, Sendable {
    public static let maxTitleLength = 12

    public var id: String
    public var title: String
    public var photoFileName: String?
    public var symbolName: String
    public var mode: PhotoQuickActionMode
    public var linkedCardId: String?
    public var linkedItemId: String?
    /// Set only when the linked todo repeats.
    public var linkedSeriesId: String?
    /// Last known text of the linked todo, shown when the todo is gone.
    public var linkedTodoText: String?
    /// Timer mode: complete the linked todo when the timer is stopped.
    public var autoCompleteOnStop: Bool
    /// Timer mode: show the check mark once today's work is recorded.
    public var showCheckWhenDone: Bool
    /// Optional daily target: taps for instant buttons, minutes for timers.
    public var dailyGoal: Int?
    /// Optional nudge this many minutes after the latest record.
    public var remindAfterMinutes: Int?

    public init(
        id: String = PhotoQuickActionButton.newIdentifier(),
        title: String,
        photoFileName: String? = nil,
        symbolName: String = PhotoQuickActionButton.defaultSymbols[0],
        mode: PhotoQuickActionMode = .instantComplete,
        linkedCardId: String? = nil,
        linkedItemId: String? = nil,
        linkedSeriesId: String? = nil,
        linkedTodoText: String? = nil,
        autoCompleteOnStop: Bool = true,
        showCheckWhenDone: Bool = true,
        dailyGoal: Int? = nil,
        remindAfterMinutes: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.photoFileName = photoFileName
        self.symbolName = symbolName
        self.mode = mode
        self.linkedCardId = linkedCardId
        self.linkedItemId = linkedItemId
        self.linkedSeriesId = linkedSeriesId
        self.linkedTodoText = linkedTodoText
        self.autoCompleteOnStop = autoCompleteOnStop
        self.showCheckWhenDone = showCheckWhenDone
        self.dailyGoal = dailyGoal
        self.remindAfterMinutes = remindAfterMinutes
    }

    public var hasTodoLink: Bool { linkedItemId != nil || linkedSeriesId != nil }

    public static let defaultSymbols = [
        "drop.fill", "book.fill", "figure.walk", "fork.knife",
        "bed.double.fill", "pills.fill", "dumbbell.fill", "leaf.fill",
        "cup.and.saucer.fill", "heart.fill", "star.fill", "checkmark.seal.fill",
    ]

    public static func newIdentifier() -> String {
        String(UUID().uuidString.prefix(8)).lowercased()
    }

    private enum CodingKeys: String, CodingKey {
        case id, title, photoFileName, symbolName, mode
        case linkedCardId, linkedItemId, linkedSeriesId, linkedTodoText
        case autoCompleteOnStop, showCheckWhenDone, dailyGoal, remindAfterMinutes
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = container.lenient(String.self, .id) ?? Self.newIdentifier()
        title = container.lenient(String.self, .title) ?? ""
        photoFileName = container.lenient(String.self, .photoFileName)
        symbolName = container.lenient(String.self, .symbolName) ?? Self.defaultSymbols[0]
        mode = PhotoQuickActionMode(fromStored: container.lenient(String.self, .mode))
        linkedCardId = container.lenient(String.self, .linkedCardId)
        linkedItemId = container.lenient(String.self, .linkedItemId)
        linkedSeriesId = container.lenient(String.self, .linkedSeriesId)
        linkedTodoText = container.lenient(String.self, .linkedTodoText)
        autoCompleteOnStop = container.lenient(Bool.self, .autoCompleteOnStop) ?? true
        showCheckWhenDone = container.lenient(Bool.self, .showCheckWhenDone) ?? true
        dailyGoal = container.lenient(Int.self, .dailyGoal).flatMap { $0 > 0 ? $0 : nil }
        remindAfterMinutes = container.lenient(Int.self, .remindAfterMinutes).flatMap { $0 > 0 ? $0 : nil }
    }
}

public struct PhotoQuickActionConfig: Codable, Hashable, Sendable {
    public static let maxButtons = 4

    public var buttons: [PhotoQuickActionButton]
    /// Optional line at the top of the card, e.g. a child's name.
    public var title: String?
    /// Optional date counted from, shown as "D+288" next to the title.
    public var anchorDate: Date?

    public init(buttons: [PhotoQuickActionButton] = [], title: String? = nil, anchorDate: Date? = nil) {
        self.buttons = Array(buttons.prefix(Self.maxButtons))
        self.title = title
        self.anchorDate = anchorDate
    }

    /// Same rule as the D-Day template: the date itself is "D-Day", after it "D+N".
    public static func dayCountText(anchor: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: anchor), to: calendar.startOfDay(for: now)
        ).day ?? 0
        if days == 0 { return "D-Day" }
        return days > 0 ? "D+\(days)" : "D-\(-days)"
    }

    public func button(id: String) -> PhotoQuickActionButton? {
        buttons.first { $0.id == id }
    }

    public var photoFileNames: Set<String> {
        Set(buttons.compactMap(\.photoFileName))
    }
}

// MARK: - Timer and records

/// The one quick-action timer that may run at a time.
///
/// Elapsed time is never counted by a ticking process: it is derived from the
/// saved timestamps, so it survives backgrounding, suspension and relaunch.
public struct PhotoQuickTimerState: Codable, Hashable, Sendable {
    public var sessionId: String
    public var buttonId: String
    /// Captured at start so a stop still has a name if the button is removed.
    public var title: String?
    public var startedAt: Date
    /// Start of the current running segment; nil while paused.
    public var segmentStartedAt: Date?
    /// Time banked by earlier segments.
    public var accumulated: TimeInterval

    public init(
        sessionId: String = UUID().uuidString,
        buttonId: String,
        title: String? = nil,
        startedAt: Date,
        segmentStartedAt: Date?,
        accumulated: TimeInterval = 0
    ) {
        self.sessionId = sessionId
        self.buttonId = buttonId
        self.title = title
        self.startedAt = startedAt
        self.segmentStartedAt = segmentStartedAt
        self.accumulated = accumulated
    }

    public var isPaused: Bool { segmentStartedAt == nil }

    public func elapsed(at now: Date) -> TimeInterval {
        let running = segmentStartedAt.map { max(0, now.timeIntervalSince($0)) } ?? 0
        return max(0, accumulated + running)
    }

    /// The reference date a counting-up `Text(_:style: .timer)` needs.
    public func displayStartDate(at now: Date) -> Date {
        now.addingTimeInterval(-elapsed(at: now))
    }
}

public struct PhotoQuickRecord: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case timer
        /// One tap on an instant button. A button can be tapped many times a day.
        case check
    }

    /// The timer session id, or a unique id per tap.
    public var id: String
    public var buttonId: String
    public var title: String
    public var kind: Kind
    public var startedAt: Date
    public var endedAt: Date
    public var duration: TimeInterval
    public var todoId: String?
    public var dateKey: String

    public init(
        id: String,
        buttonId: String,
        title: String,
        kind: Kind,
        startedAt: Date,
        endedAt: Date,
        duration: TimeInterval,
        todoId: String? = nil,
        dateKey: String
    ) {
        self.id = id
        self.buttonId = buttonId
        self.title = title
        self.kind = kind
        self.startedAt = startedAt
        self.endedAt = endedAt
        self.duration = duration
        self.todoId = todoId
        self.dateKey = dateKey
    }
}

// MARK: - Live Activity payload

/// The slice of the activity payload this template needs. Only file names
/// travel — never image bytes — so four buttons stay well under the budget.
public struct PhotoQuickActionsActivityState: Codable, Hashable, Sendable {
    public var buttons: [PhotoQuickButtonActivityState]
    public var timer: PhotoQuickTimerActivityState?
    /// Everything recorded today: taps plus finished timer sessions.
    public var doneCount: Int
    public var dateKey: String
    /// Header line set by the user; nil shows the default header.
    public var title: String?
    public var anchorDate: Double?
    /// Today's latest record, offered as "undo" on the Lock Screen.
    public var undoRecordId: String?
    public var undoTitle: String?

    public init(
        buttons: [PhotoQuickButtonActivityState],
        timer: PhotoQuickTimerActivityState?,
        doneCount: Int,
        dateKey: String,
        title: String? = nil,
        anchorDate: Double? = nil,
        undoRecordId: String? = nil,
        undoTitle: String? = nil
    ) {
        self.buttons = buttons
        self.timer = timer
        self.doneCount = doneCount
        self.dateKey = dateKey
        self.title = title
        self.anchorDate = anchorDate
        self.undoRecordId = undoRecordId
        self.undoTitle = undoTitle
    }

    /// "민지 D+288", "민지", "D+288", or nil when neither is set.
    public func headerText(now: Date = Date(), calendar: Calendar = .current) -> String? {
        let name = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let count = anchorDate.map {
            PhotoQuickActionConfig.dayCountText(anchor: Date(timeIntervalSince1970: $0), now: now, calendar: calendar)
        }
        let parts = [name.isEmpty ? nil : name, count].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

public struct PhotoQuickButtonActivityState: Codable, Hashable, Identifiable, Sendable {
    public var id: String
    public var title: String
    public var photoFileName: String?
    public var symbolName: String
    public var mode: String
    /// Something was recorded for this button today.
    public var isDone: Bool
    /// Time of today's latest tap or finished session.
    public var doneAt: Double?
    /// Seconds recorded today (timer buttons).
    public var todaySeconds: Int?
    /// Taps (instant) or finished sessions (timer) today. Optional so older payloads decode.
    public var todayCount: Int?
    /// Daily target: taps for instant buttons, minutes for timers.
    public var dailyGoal: Int?

    public init(
        id: String, title: String, photoFileName: String?, symbolName: String,
        mode: String, isDone: Bool, doneAt: Double? = nil, todaySeconds: Int? = nil, todayCount: Int? = nil,
        dailyGoal: Int? = nil
    ) {
        self.id = id
        self.title = title
        self.photoFileName = photoFileName
        self.symbolName = symbolName
        self.mode = mode
        self.isDone = isDone
        self.doneAt = doneAt
        self.todaySeconds = todaySeconds
        self.todayCount = todayCount
        self.dailyGoal = dailyGoal
    }

    public var isTimer: Bool { mode == PhotoQuickActionMode.timerRecord.rawValue }

    /// Today's progress in the goal's unit: taps, or whole minutes for timers.
    public var progress: Int {
        isTimer ? (todaySeconds ?? 0) / 60 : (todayCount ?? 0)
    }

    public var goalReached: Bool {
        guard let dailyGoal else { return false }
        return progress >= dailyGoal
    }

    /// "3/8" before the goal, "✓10" once it is reached (never "10/8"),
    /// or just the count when there is no goal.
    public func progressText(minutesSuffix: String) -> String? {
        if let dailyGoal {
            let unit = isTimer ? minutesSuffix : ""
            return goalReached ? "✓\(progress)\(unit)" : "\(progress)/\(dailyGoal)\(unit)"
        }
        guard let todayCount, todayCount > 0 else { return nil }
        return "\(todayCount)"
    }
}

public struct PhotoQuickTimerActivityState: Codable, Hashable, Sendable {
    public var sessionId: String
    public var buttonId: String
    public var title: String
    public var photoFileName: String?
    public var symbolName: String
    /// Set while running: count up from here.
    public var runningSince: Double?
    /// Set while paused: the frozen elapsed seconds.
    public var pausedElapsed: Double?
    public var linkedTodoText: String?

    public init(
        sessionId: String, buttonId: String, title: String, photoFileName: String?,
        symbolName: String, runningSince: Double?, pausedElapsed: Double?, linkedTodoText: String?
    ) {
        self.sessionId = sessionId
        self.buttonId = buttonId
        self.title = title
        self.photoFileName = photoFileName
        self.symbolName = symbolName
        self.runningSince = runningSince
        self.pausedElapsed = pausedElapsed
        self.linkedTodoText = linkedTodoText
    }

    public var isPaused: Bool { runningSince == nil }
}
