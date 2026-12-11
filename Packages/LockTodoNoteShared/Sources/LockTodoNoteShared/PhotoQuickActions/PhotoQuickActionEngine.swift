import Foundation
#if canImport(Darwin)
import Darwin
#endif

// MARK: - Todo resolution (pure)

public struct ResolvedQuickTodo: Hashable, Sendable {
    public var cardId: String
    public var itemId: String
    public var text: String
    public var isDone: Bool
    /// Completion time, only when it happened on the resolved day.
    public var completedToday: Date?

    /// The `cardId:itemId` form the completion queue and dashboard use.
    public var compositeId: String { "\(cardId):\(itemId)" }
}

public enum QuickTodoResolution: Hashable, Sendable {
    case found(ResolvedQuickTodo)
    /// The repeating series exists but today's occurrence has not been written yet.
    case needsMaterialization
    /// No link, or the linked todo was deleted / is not due today.
    case missing

    public var todo: ResolvedQuickTodo? {
        if case .found(let todo) = self { return todo }
        return nil
    }
}

public enum PhotoQuickActionResolver {
    public static func resolve(
        _ button: PhotoQuickActionButton,
        in cards: [Card],
        pending: [PendingCompletedTodo],
        now: Date,
        calendar: Calendar = .current
    ) -> QuickTodoResolution {
        let todayKey = FlutterDate.dateKey(now, calendar: calendar)
        let pendingById = Dictionary(pending.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })

        func resolved(_ card: Card, _ item: ChecklistItem) -> ResolvedQuickTodo {
            let composite = "\(card.id):\(item.id)"
            let queued = pendingById[composite]
            let doneAt = item.isDone ? item.completedAt : queued?.completedAt
            let isToday = doneAt.map { FlutterDate.dateKey($0, calendar: calendar) == todayKey } ?? false
            return ResolvedQuickTodo(
                cardId: card.id,
                itemId: item.id,
                text: item.text,
                isDone: item.isDone || queued != nil,
                completedToday: isToday ? doneAt : nil
            )
        }

        if let seriesId = button.linkedSeriesId {
            for card in cards where card.type == .checklist && card.dayKey(calendar: calendar) == todayKey {
                if let item = card.checklistItems.first(where: {
                    $0.hasRecurrence && $0.effectiveRecurrenceId == seriesId
                }) {
                    return .found(resolved(card, item))
                }
            }
            let seriesExists = cards.contains { card in
                (card.checklistItems + card.recurrenceRules).contains {
                    $0.hasRecurrence && $0.effectiveRecurrenceId == seriesId
                }
            }
            return seriesExists ? .needsMaterialization : .missing
        }

        if let itemId = button.linkedItemId {
            // Prefer the stored card, then any card holding the item (rollover splits).
            let ordered = cards.filter { $0.id == button.linkedCardId } + cards.filter { $0.id != button.linkedCardId }
            for card in ordered where card.type == .checklist {
                if let item = card.checklistItems.first(where: { $0.id == itemId }) {
                    return .found(resolved(card, item))
                }
            }
        }
        return .missing
    }

    /// Undo is offered only for a moment right after a record is made.
    public static let undoWindow: TimeInterval = 3

    private static func recentUndo(_ records: [PhotoQuickRecord], now: Date) -> PhotoQuickRecord? {
        guard let latest = records.max(by: { $0.endedAt < $1.endedAt }) else { return nil }
        let age = now.timeIntervalSince(latest.endedAt)
        return age >= -1 && age <= undoWindow ? latest : nil
    }

    /// Free users may actively use 1 instant-tap photo quick action button on the
    /// Lock Screen while preserving all stored buttons and Pro settings on disk.
    public static let freeMaxButtons = 1

    /// Builds the activity payload slice from durable state.
    public static func activityState(
        config: PhotoQuickActionConfig,
        cards: [Card],
        pending: [PendingCompletedTodo],
        timer: PhotoQuickTimerState?,
        records: [PhotoQuickRecord],
        now: Date,
        calendar: Calendar = .current,
        hasProFeatures: Bool = true
    ) -> PhotoQuickActionsActivityState {
        let todayKey = FlutterDate.dateKey(now, calendar: calendar)
        let todayRecords = records.filter { $0.dateKey == todayKey }
        let visibleConfigButtons = hasProFeatures ? config.buttons : Array(config.buttons.prefix(freeMaxButtons))

        // Today's state comes from the records alone: one row per tap or session.
        let buttons = visibleConfigButtons.map { button -> PhotoQuickButtonActivityState in
            let mine = todayRecords.filter { $0.buttonId == button.id }
            let last = mine.max { $0.endedAt < $1.endedAt }
            let effectiveMode: PhotoQuickActionMode = hasProFeatures ? button.mode : .instantComplete
            let effectiveGoal: Int? = hasProFeatures ? button.dailyGoal : nil
            switch effectiveMode {
            case .instantComplete:
                let taps = mine.filter { $0.kind == .check }
                return PhotoQuickButtonActivityState(
                    id: button.id, title: button.title, photoFileName: button.photoFileName,
                    symbolName: button.symbolName, mode: PhotoQuickActionMode.instantComplete.rawValue,
                    isDone: !taps.isEmpty, doneAt: last?.endedAt.timeIntervalSince1970,
                    todayCount: taps.isEmpty ? nil : taps.count,
                    dailyGoal: effectiveGoal
                )
            case .timerRecord:
                let sessions = mine.filter { $0.kind == .timer }
                let seconds = Int(sessions.reduce(0) { $0 + $1.duration })
                return PhotoQuickButtonActivityState(
                    id: button.id, title: button.title, photoFileName: button.photoFileName,
                    symbolName: button.symbolName, mode: button.mode.rawValue,
                    isDone: button.showCheckWhenDone && !sessions.isEmpty,
                    doneAt: last?.endedAt.timeIntervalSince1970,
                    todaySeconds: sessions.isEmpty ? nil : seconds,
                    todayCount: sessions.isEmpty ? nil : sessions.count,
                    dailyGoal: effectiveGoal
                )
            }
        }

        var timerState: PhotoQuickTimerActivityState?
        if let timer {
            let button = config.button(id: timer.buttonId)
            let linked = button.flatMap { resolve($0, in: cards, pending: pending, now: now, calendar: calendar).todo }
            timerState = PhotoQuickTimerActivityState(
                sessionId: timer.sessionId,
                buttonId: timer.buttonId,
                title: button?.title ?? timer.title ?? "",
                photoFileName: button?.photoFileName,
                symbolName: button?.symbolName ?? "timer",
                runningSince: timer.isPaused ? nil : timer.displayStartDate(at: now).timeIntervalSince1970,
                pausedElapsed: timer.isPaused ? timer.elapsed(at: now) : nil,
                linkedTodoText: linked?.text ?? button?.linkedTodoText
            )
        }

        return PhotoQuickActionsActivityState(
            buttons: buttons,
            timer: timerState,
            doneCount: todayRecords.count,
            dateKey: todayKey,
            title: hasProFeatures ? config.title : nil,
            anchorDate: hasProFeatures ? config.anchorDate?.timeIntervalSince1970 : nil,
            undoRecordId: recentUndo(todayRecords, now: now)?.id,
            undoTitle: recentUndo(todayRecords, now: now)?.title
        )
    }
}

// MARK: - Persistence

/// Config, the running timer and the time records, all in the App Group so the
/// app and the Live Activity intents read the same state.
public struct PhotoQuickActionStore: Sendable {
    public static let configKey = "locktodonote.photo_quick_actions.config.v1"
    public static let timerKey = "locktodonote.photo_quick_actions.timer.v1"
    public static let recordsFileName = "photo_quick_records.json"
    /// Oldest records are trimmed past this many so the file stays small.
    public static let recordLimit = 3000

    public let store: AppGroupStore

    public init(store: AppGroupStore = AppGroupStore()) {
        self.store = store
    }

    private static let processLock = NSLock()

    /// Serialises read-modify-write across the app and extension processes.
    func withLock<T>(_ body: () -> T) -> T {
        Self.processLock.lock()
        defer { Self.processLock.unlock() }
        #if canImport(Darwin)
        let directory = store.containerURL ?? FileManager.default.temporaryDirectory
        let url = directory.appendingPathComponent("\(store.suiteName).photoquick.lock")
        let descriptor = open(url.path, O_CREAT | O_RDWR, S_IRUSR | S_IWUSR)
        let locked = descriptor >= 0 && flock(descriptor, LOCK_EX) == 0
        defer {
            if locked { _ = flock(descriptor, LOCK_UN) }
            if descriptor >= 0 { close(descriptor) }
        }
        #endif
        store.defaults?.synchronize()
        defer { store.defaults?.synchronize() }
        return body()
    }

    // Config

    public func loadConfig() -> PhotoQuickActionConfig {
        guard let data = store.defaults?.data(forKey: Self.configKey),
              let config = try? JSONDecoder().decode(PhotoQuickActionConfig.self, from: data)
        else { return PhotoQuickActionConfig() }
        return config
    }

    public func saveConfig(_ config: PhotoQuickActionConfig) {
        let capped = PhotoQuickActionConfig(buttons: config.buttons, title: config.title, anchorDate: config.anchorDate)
        guard let data = try? JSONEncoder().encode(capped) else { return }
        withLock { store.defaults?.set(data, forKey: Self.configKey) }
    }

    // Timer

    public func loadTimer() -> PhotoQuickTimerState? {
        guard let data = store.defaults?.data(forKey: Self.timerKey) else { return nil }
        return try? JSONDecoder().decode(PhotoQuickTimerState.self, from: data)
    }

    /// Drops the running timer without logging it, e.g. when its button is deleted.
    public func clearTimer() {
        withLock { saveTimer(nil) }
    }

    func saveTimer(_ timer: PhotoQuickTimerState?) {
        if let timer, let data = try? JSONEncoder().encode(timer) {
            store.defaults?.set(data, forKey: Self.timerKey)
        } else {
            store.defaults?.removeObject(forKey: Self.timerKey)
        }
    }

    // Records

    public var recordsURL: URL? {
        store.containerURL?
            .appendingPathComponent(AppGroupKeys.dataDirectory, isDirectory: true)
            .appendingPathComponent(Self.recordsFileName)
    }

    public func loadRecords() -> [PhotoQuickRecord] {
        guard let url = recordsURL, let data = try? Data(contentsOf: url), !data.isEmpty else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return (try? decoder.decode([PhotoQuickRecord].self, from: data)) ?? []
    }

    /// Returns false when nothing was written: the id exists, or the file failed.
    @discardableResult
    func appendRecord(_ record: PhotoQuickRecord) -> Bool {
        var records = loadRecords()
        guard !records.contains(where: { $0.id == record.id }) else { return false }
        records.append(record)
        if records.count > Self.recordLimit {
            records.removeFirst(records.count - Self.recordLimit)
        }
        return writeRecords(records)
    }

    @discardableResult
    public func deleteRecord(id: String) -> Bool {
        withLock {
            let records = loadRecords()
            let remaining = records.filter { $0.id != id }
            guard remaining.count != records.count else { return false }
            return writeRecords(remaining)
        }
    }

    private func writeRecords(_ records: [PhotoQuickRecord]) -> Bool {
        guard let url = recordsURL else { return false }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(records).write(to: url, options: .atomic)
            store.relaxFileProtection(at: url)
            return true
        } catch {
            return false
        }
    }

    // Cards (read-only except for materialising today's repeating occurrence)

    enum CardReadResult {
        case cards([Card])
        case unreadable
    }

    func readCards() -> CardReadResult {
        guard let url = store.cardStoreURL else { return .unreadable }
        guard FileManager.default.fileExists(atPath: url.path) else { return .cards([]) }
        guard let data = try? Data(contentsOf: url) else { return .unreadable }
        guard !data.isEmpty else { return .cards([]) }
        guard let cards = try? JSONDecoder().decode([Card].self, from: data) else { return .unreadable }
        return .cards(cards)
    }

    /// Same encoding as the app's `CardRepository`, so the file stays identical in shape.
    func writeCards(_ cards: [Card]) -> Bool {
        guard let url = store.cardStoreURL else { return false }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(CardMutations.sorted(cards)).write(to: url, options: .atomic)
            store.relaxFileProtection(at: url)
            return true
        } catch {
            return false
        }
    }

    public func activityState(
        now: Date = Date(),
        calendar: Calendar = .current,
        hasProFeatures: Bool? = nil
    ) -> PhotoQuickActionsActivityState {
        let cards: [Card]
        if case .cards(let loaded) = readCards() { cards = loaded } else { cards = [] }
        let pro = hasProFeatures ?? SharedEntitlementResolver.resolve(from: store, now: now).canUsePhotoQuickActionsPro
        return PhotoQuickActionResolver.activityState(
            config: loadConfig(),
            cards: cards,
            pending: store.pendingCompletedTodos(),
            timer: loadTimer(),
            records: loadRecords(),
            now: now,
            calendar: calendar,
            hasProFeatures: pro
        )
    }
}

// MARK: - Actions

/// Every state change the photo buttons can make. Shared by the Live Activity
/// intents and the in-app controls so both follow exactly the same rules.
public struct PhotoQuickActionEngine: Sendable {
    public enum Outcome: Equatable, Sendable {
        case completed(todoId: String?)
        case alreadyDone
        case timerStarted
        /// Another button's timer is running; it is never ended implicitly.
        case timerBusy(runningButtonId: String)
        case timerPaused
        case timerResumed
        case timerStopped(seconds: Int, completedTodoId: String?)
        /// A mistaken record was removed.
        case undone
        case noChange
        case buttonNotFound
        case failed

        public var changedState: Bool {
            switch self {
            case .completed, .timerStarted, .timerPaused, .timerResumed, .timerStopped, .undone: true
            case .alreadyDone, .timerBusy, .noChange, .buttonNotFound, .failed: false
            }
        }
    }

    public static let completionSource = "photo_quick_action"

    public let quickStore: PhotoQuickActionStore
    private let calendar: Calendar

    public init(store: AppGroupStore = AppGroupStore(), calendar: Calendar = .current) {
        self.quickStore = PhotoQuickActionStore(store: store)
        self.calendar = calendar
    }

    private var appGroup: AppGroupStore { quickStore.store }

    /// What a tap on the photo does, by the button's mode and current entitlement.
    public func tap(buttonId: String, now: Date = Date(), hasProFeatures: Bool? = nil) -> Outcome {
        let config = quickStore.loadConfig()
        guard let button = config.button(id: buttonId) else { return .buttonNotFound }
        let pro = hasProFeatures ?? SharedEntitlementResolver.resolve(from: appGroup, now: now).canUsePhotoQuickActionsPro
        if !pro {
            guard config.buttons.first?.id == buttonId else { return .noChange }
            return complete(buttonId: buttonId, now: now)
        }
        switch button.mode {
        case .instantComplete: return complete(buttonId: buttonId, now: now)
        case .timerRecord: return startTimer(buttonId: buttonId, now: now)
        }
    }

    /// Taps closer together than this count once (a double tap, or the
    /// Lock Screen re-sending a tap).
    public static let duplicateTapWindow: TimeInterval = 2

    /// Logs one tap with its time. Taps only ever add records; the todo list
    /// is not touched.
    public func complete(buttonId: String, now: Date = Date()) -> Outcome {
        quickStore.withLock {
            guard let button = quickStore.loadConfig().button(id: buttonId) else { return .buttonNotFound }
            let records = quickStore.loadRecords()
            if let last = records.last(where: { $0.buttonId == button.id && $0.kind == .check }),
               abs(now.timeIntervalSince(last.endedAt)) < Self.duplicateTapWindow {
                return .alreadyDone
            }
            let record = PhotoQuickRecord(
                id: "tap-\(UUID().uuidString)",
                buttonId: button.id,
                title: button.title,
                kind: .check,
                startedAt: now,
                endedAt: now,
                duration: 0,
                dateKey: FlutterDate.dateKey(now, calendar: calendar)
            )
            return quickStore.appendRecord(record) ? .completed(todoId: nil) : .failed
        }
    }

    public func startTimer(buttonId: String, now: Date = Date()) -> Outcome {
        quickStore.withLock {
            guard let button = quickStore.loadConfig().button(id: buttonId) else { return .buttonNotFound }
            if let running = quickStore.loadTimer() {
                return running.buttonId == button.id ? .noChange : .timerBusy(runningButtonId: running.buttonId)
            }
            quickStore.saveTimer(PhotoQuickTimerState(
                buttonId: button.id, title: button.title, startedAt: now, segmentStartedAt: now
            ))
            return .timerStarted
        }
    }

    /// `sessionId` guards against a stale Lock Screen button acting on a newer timer.
    public func pauseTimer(sessionId: String? = nil, now: Date = Date()) -> Outcome {
        quickStore.withLock {
            guard var timer = quickStore.loadTimer(), sessionId == nil || timer.sessionId == sessionId,
                  let segment = timer.segmentStartedAt else { return .noChange }
            timer.accumulated += max(0, now.timeIntervalSince(segment))
            timer.segmentStartedAt = nil
            quickStore.saveTimer(timer)
            return .timerPaused
        }
    }

    public func resumeTimer(sessionId: String? = nil, now: Date = Date()) -> Outcome {
        quickStore.withLock {
            guard var timer = quickStore.loadTimer(), sessionId == nil || timer.sessionId == sessionId,
                  timer.isPaused else { return .noChange }
            timer.segmentStartedAt = now
            quickStore.saveTimer(timer)
            return .timerResumed
        }
    }

    public func stopTimer(sessionId: String? = nil, now: Date = Date()) -> Outcome {
        quickStore.withLock {
            guard let timer = quickStore.loadTimer(), sessionId == nil || timer.sessionId == sessionId else {
                return .noChange
            }
            let button = quickStore.loadConfig().button(id: timer.buttonId)
            let seconds = timer.elapsed(at: now)
            // Write the record before clearing the timer: a crash in between
            // leaves a timer whose next stop is deduplicated by the session id.
            let completedTodoId: String? = nil
            let record = PhotoQuickRecord(
                id: timer.sessionId,
                buttonId: timer.buttonId,
                title: button?.title ?? timer.title ?? "",
                kind: .timer,
                startedAt: timer.startedAt,
                endedAt: now,
                duration: seconds,
                todoId: completedTodoId,
                dateKey: FlutterDate.dateKey(timer.startedAt, calendar: calendar)
            )
            let written = quickStore.appendRecord(record)
            let alreadySaved = quickStore.loadRecords().contains { $0.id == record.id }
            // Keep the timer if the record could not be saved, so no time is lost.
            guard written || alreadySaved else { return .failed }
            quickStore.saveTimer(nil)
            return .timerStopped(seconds: Int(seconds.rounded()), completedTodoId: completedTodoId)
        }
    }

    public func activityState(now: Date = Date()) -> PhotoQuickActionsActivityState {
        quickStore.activityState(now: now, calendar: calendar)
    }

    /// Removes one record, by id, so a stale Lock Screen button can never
    /// delete a newer one. Tapping undo twice removes it only once.
    public func undo(recordId: String) -> Outcome {
        quickStore.deleteRecord(id: recordId) ? .undone : .noChange
    }

    // MARK: Completion
}
