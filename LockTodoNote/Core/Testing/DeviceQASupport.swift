#if DEBUG
import Foundation
import SwiftUI
import EventKit
import LockTodoNoteShared

/// Explicit launch arguments only. No entitlement override or QA controls exist in Release.
@MainActor
enum DeviceQASupport {
    static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains("-device-qa") }
    static var dayOffset = 0
    static var now: Date {
        let arguments = ProcessInfo.processInfo.arguments
        if isEnabled, let index = arguments.firstIndex(of: "-qa-now"), arguments.indices.contains(index + 1),
           let date = FlutterDate.parse(arguments[index + 1]) {
            return Calendar.current.date(byAdding: .day, value: dayOffset, to: date) ?? date
        }
        return Date()
    }
    static var widgetTimelines: String {
        guard let defaults = AppGroupStore().defaults else { return "{}" }
        defaults.synchronize()
        let entries = defaults.dictionaryRepresentation().filter { $0.key.hasPrefix("qa.widget.timeline.") }
        return (try? JSONSerialization.data(withJSONObject: entries)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    enum EntitlementOverride: String {
        case free
        case pro
        case adPass = "adpass"
        case starterTrial = "starter"
    }

    static var entitlementOverride: EntitlementOverride? {
        guard isEnabled, let index = ProcessInfo.processInfo.arguments.firstIndex(of: "-qa-entitlement"),
              ProcessInfo.processInfo.arguments.indices.contains(index + 1) else { return nil }
        return EntitlementOverride(rawValue: ProcessInfo.processInfo.arguments[index + 1].lowercased())
    }

    static var proOverride: Bool? {
        switch entitlementOverride {
        case .pro: true
        case .free: false
        case .adPass, .starterTrial, nil: nil
        }
    }
    private static let files = ["Data/cards.json", SmartLockScreenSchedule.profilesFileName, SmartLockScreenSchedule.fileName]
    private struct Archive: Codable { let preferences: Data; let files: [String: Data] }

    static func prepare(store: AppGroupStore) {
        guard isEnabled, let root = store.containerURL, let defaults = store.defaults else { return }
        let backup = root.appendingPathComponent("device-qa-backup-v1.json")
        do {
            if ProcessInfo.processInfo.arguments.contains("-device-qa-restore") {
                try cleanupReminders()
                let archive = try JSONDecoder().decode(Archive.self, from: Data(contentsOf: backup))
                let preferences = try PropertyListSerialization.propertyList(from: archive.preferences, format: nil) as! [String: Any]
                for key in (defaults.persistentDomain(forName: store.suiteName) ?? [:]).keys { defaults.removeObject(forKey: key) }
                for (key, value) in preferences { defaults.set(value, forKey: key) }
                for name in files {
                    let url = root.appendingPathComponent(name)
                    if let data = archive.files[name] { try data.write(to: url, options: .atomic) }
                    else if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
                }
                defaults.synchronize()
                try FileManager.default.removeItem(at: backup)
                return
            }
            if !FileManager.default.fileExists(atPath: backup.path) {
                let preferences = try PropertyListSerialization.data(
                    fromPropertyList: defaults.persistentDomain(forName: store.suiteName) ?? [:], format: .binary, options: 0
                )
                var contents: [String: Data] = [:]
                for name in files {
                    let url = root.appendingPathComponent(name)
                    if FileManager.default.fileExists(atPath: url.path) { contents[name] = try Data(contentsOf: url) }
                }
                try JSONEncoder().encode(Archive(preferences: preferences, files: contents)).write(to: backup, options: .atomic)
            }
            if ProcessInfo.processInfo.arguments.contains("-uitest-reset") {
                for name in files where FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path) {
                    try FileManager.default.removeItem(at: root.appendingPathComponent(name))
                }
            }
        } catch { fatalError("Device QA backup/restore failed: \(error)") }
    }

    static func seedIfRequested(store: AppGroupStore) {
        guard isEnabled else { return }
        if ProcessInfo.processInfo.arguments.contains("-store-shot-seed") {
            seedStoreShots(store: store)
            return
        }
        guard ProcessInfo.processInfo.arguments.contains("-device-qa-seed"), let root = store.containerURL else { return }
        store.defaults?.set(true, forKey: "qa.widget.diagnostics.enabled")
        let now = Self.now
        let personal = Card(id: "qa-personal", title: "QA Personal", type: .checklist,
                            checklistItems: [ChecklistItem(id: "qa-personal-item", text: "QA Personal")],
                            targetDateTime: now, createdAt: now, updatedAt: now)
        let work = Card(id: "qa-work", title: "QA Work", type: .checklist,
                        checklistItems: [ChecklistItem(id: "qa-work-item", text: "QA Work")],
                        targetDateTime: now, createdAt: now, updatedAt: now)
        do {
            guard let cardURL = store.cardStoreURL else { return }
            try FileManager.default.createDirectory(at: cardURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            var seed = [personal, work]
            if ProcessInfo.processInfo.arguments.contains("-qa-review-seed") {
                var dog = personal
                dog.id = "qa-dog"
                dog.title = "Walk my dog"
                dog.checklistItems = [ChecklistItem(id: "qa-dog-item", text: "Walk my dog", recurrence: .daily),
                                      ChecklistItem(id: "qa-sibling", text: "Keep this task")]
                seed = [dog]
            }
            try JSONEncoder().encode(seed).write(to: cardURL, options: .atomic)
            if ProcessInfo.processInfo.arguments.contains("-device-qa-timed") {
                let first = LayoutProfile(id: UUID(), name: "QA Morning", settings: LockScreenSettings(), colorTheme: "default")
                let second = LayoutProfile(id: UUID(), name: "QA Work", settings: LockScreenSettings(template: .dateTodo), colorTheme: "default")
                try JSONEncoder().encode([first, second]).write(to: root.appendingPathComponent(SmartLockScreenSchedule.profilesFileName), options: .atomic)
                let calendar = Calendar.current
                let minute = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
                let boundary = (minute + 2) % 1440
                let rules = [
                    SmartLockScreenRule(name: "QA Before", profileID: first.id, weekdays: [1,2,3,4,5,6,7],
                                        startMinute: (boundary + 1430) % 1440, endMinute: boundary,
                                        todoSeriesIDs: ["qa-personal-item"], memoCardIDs: []),
                    SmartLockScreenRule(name: "QA After", profileID: second.id, weekdays: [1,2,3,4,5,6,7],
                                        startMinute: boundary, endMinute: (boundary + 1) % 1440,
                                        todoSeriesIDs: ["qa-work-item"], memoCardIDs: [])
                ]
                try JSONEncoder().encode(SmartLockScreenSchedule(isEnabled: true, rules: rules))
                    .write(to: root.appendingPathComponent(SmartLockScreenSchedule.fileName), options: .atomic)
            }
        } catch { fatalError("Device QA seed failed: \(error)") }
    }
}

struct DeviceQADiagnosticsView: View {
    @EnvironmentObject private var purchases: PurchaseService
    @EnvironmentObject private var dashboard: DashboardCoordinator
    @EnvironmentObject private var cards: CardStore
    @EnvironmentObject private var activity: LiveActivityService
    @EnvironmentObject private var ads: AdService
    @EnvironmentObject private var environment: AppEnvironment
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
        Text("QA \(purchases.hasPaidEntitlement ? "PRO" : (purchases.hasAdPass ? "ADPASS" : (purchases.hasStarterTrial ? "STARTER" : "FREE"))) · \(dashboard.snapshot?.lockScreenLayout ?? "pending") · "
             + (dashboard.snapshot?.todoItems.map(\.text).joined(separator: " | ") ?? ""))
            .font(.system(size: 10)).padding(4).background(.regularMaterial)
            .accessibilityIdentifier("qa.dashboard")
        Text("QA Ads: eligible=\(ads.isEligible) ready=\(ads.isReady) rewarded=\(ads.rewardedState.rawValue) sdk=\(ads.sdkInitializationSummary) event=\(ads.qaLastEvent) rEvent=\(ads.qaLastRewardedEvent) units=\(AdPolicy.isTest ? "test" : "production") verified=\(AdPolicy.qaTestDeviceVerified) pSkip=\(ads.qaPreloadSkip) rUnit=\(AdPolicy.rewardedUnitID ?? "none")")
            .font(.system(size: 9)).accessibilityIdentifier("qa.ads")
        Text("QA Activity: \(activity.state.analyticsName)")
            .font(.system(size: 9)).accessibilityIdentifier("qa.activity")
        Text("QA Widget: known=\(environment.widgetConfigurationKnown) any=\(environment.isWidgetInstalled) lock=\(environment.isLockScreenWidgetInstalled)")
            .font(.system(size: 9)).accessibilityIdentifier("qa.widget")
            .accessibilityValue(dashboard.snapshot?.todoItems.first(where: { !$0.isDone })?.text ?? "")
        Text("QA Date: \(dashboard.dateSelectionMode == .followToday ? "auto" : "pinned") \(dashboard.snapshot?.selectedDate.map { FlutterDate.dateKey($0) } ?? "pending")")
            .font(.system(size: 9)).accessibilityIdentifier("qa.date")
        Text("QA Widget Timelines")
            .font(.system(size: 9)).accessibilityIdentifier("qa.timelines")
            .accessibilityValue(DeviceQASupport.widgetTimelines)
        Text("QA storage: \(cards.cards.count) cards")
            .font(.system(size: 9))
            .accessibilityIdentifier("qa.storage")
            .accessibilityValue((try? JSONEncoder().encode(cards.cards)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]")
        Button("QA Open System Settings") {
            if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        }.accessibilityIdentifier("qa.settings.open")
        Button("QA Stop Activity") {
            Task { await dashboard.stopLiveActivity() }
        }.accessibilityIdentifier("qa.activity.stop")
        Button("QA Ad Inspector") {
            Task { _ = await ads.presentAdInspector() }
        }.accessibilityIdentifier("qa.ads.inspector")
        if ProcessInfo.processInfo.arguments.contains("-qa-now") {
            Button("QA Advance Day") {
                DeviceQASupport.dayOffset += 1
                dashboard.refreshForDateBoundary()
            }.accessibilityIdentifier("qa.advanceDay")
        }
        }
    }
}
#endif

#if DEBUG
@MainActor
private struct StoreShotText {
    let todos: [String]
    let memo: String
    let buttons: [String]
    let name: String

    static let all: [String: StoreShotText] = [
        "ko": .init(todos: ["약국 들러 영양제 사기", "헬스장 PT", "엄마 생신 선물 주문", "은행 서류 제출", "팀 주간 회의", "아침 스트레칭 10분", "치과 예약", "관리비 납부", "친구 결혼식"],
                    memo: "주말엔 캠핑 짐 미리 챙기기", buttons: ["분유", "물 마시기", "영양제", "독서"], name: "민지"),
        "en": .init(todos: ["Pick up vitamins", "Gym PT session", "Order Mom's birthday gift", "Submit bank documents", "Weekly team meeting", "Morning stretch 10 min", "Dentist appointment", "Pay utility bill", "Friend's wedding"],
                    memo: "Pack camping gear for the weekend", buttons: ["Formula", "Water", "Vitamins", "Reading"], name: "Mia"),
        "ja": .init(todos: ["薬局でビタミンを買う", "ジムでパーソナル", "母の誕生日プレゼントを注文", "銀行の書類を提出", "週次チームミーティング", "朝のストレッチ10分", "歯医者の予約", "公共料金の支払い", "友人の結婚式"],
                    memo: "週末のキャンプ用品を準備", buttons: ["ミルク", "水分補給", "サプリ", "読書"], name: "ゆい"),
        "zh-Hans": .init(todos: ["去药店买维生素", "健身房私教课", "给妈妈订生日礼物", "提交银行材料", "每周团队会议", "晨间拉伸10分钟", "牙医预约", "缴纳物业费", "朋友的婚礼"],
                    memo: "周末露营装备提前准备", buttons: ["喂奶", "喝水", "维生素", "阅读"], name: "朵朵"),
        "zh-Hant": .init(todos: ["去藥局買維他命", "健身房私人教練", "幫媽媽訂生日禮物", "繳交銀行文件", "每週團隊會議", "晨間伸展10分鐘", "牙醫預約", "繳管理費", "朋友的婚禮"],
                    memo: "週末露營裝備提前準備", buttons: ["喝奶", "喝水", "維他命", "閱讀"], name: "朵朵"),
        "de": .init(todos: ["Vitamine aus der Apotheke", "Personal Training", "Geschenk für Mama bestellen", "Bankunterlagen einreichen", "Wöchentliches Teammeeting", "10 Min. Dehnen", "Zahnarzttermin", "Nebenkosten zahlen", "Hochzeit von Freunden"],
                    memo: "Campingsachen fürs Wochenende packen", buttons: ["Fläschchen", "Wasser", "Vitamine", "Lesen"], name: "Mia"),
        "fr": .init(todos: ["Acheter des vitamines", "Séance de sport", "Commander le cadeau de maman", "Papiers pour la banque", "Réunion d'équipe", "Étirements 10 min", "Rendez-vous dentiste", "Payer les charges", "Mariage d'amis"],
                    memo: "Préparer le matériel de camping", buttons: ["Biberon", "Eau", "Vitamines", "Lecture"], name: "Léa"),
        "es": .init(todos: ["Comprar vitaminas", "Entrenamiento personal", "Pedir el regalo de mamá", "Papeles del banco", "Reunión de equipo", "Estiramientos 10 min", "Cita con el dentista", "Pagar la luz", "Boda de amigos"],
                    memo: "Preparar el equipo de camping", buttons: ["Biberón", "Agua", "Vitaminas", "Lectura"], name: "Lucía"),
        "ar": .init(todos: ["شراء فيتامينات من الصيدلية", "تمرين شخصي في النادي", "طلب هدية عيد ميلاد أمي", "تسليم أوراق البنك", "اجتماع الفريق الأسبوعي", "تمارين تمدد 10 دقائق", "موعد طبيب الأسنان", "دفع فاتورة الكهرباء", "حفل زفاف صديق"],
                    memo: "تجهيز معدات التخييم للعطلة", buttons: ["الحليب", "الماء", "الفيتامينات", "القراءة"], name: "ليان"),
    ]
}

// MARK: - App Store screenshots (-device-qa -store-shot-seed -store-shot-template photo|calendar)

extension DeviceQASupport {
    static func seedStoreShots(store: AppGroupStore) {
        guard let defaults = store.defaults, let cardURL = store.cardStoreURL else { return }
        let arguments = ProcessInfo.processInfo.arguments
        let templateName = arguments.firstIndex(of: "-store-shot-template")
            .flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil } ?? "calendar"
        let calendar = Calendar.current
        let now = Self.now
        let today = calendar.startOfDay(for: now)
        func at(_ dayOffset: Int, _ hour: Int, _ minute: Int = 0) -> Date {
            let day = calendar.date(byAdding: .day, value: dayOffset, to: today) ?? today
            return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: day) ?? day
        }
        var index = 0
        func todo(_ text: String, day: Int, hour: Int, minute: Int = 0, done: Bool = false, timed: Bool = true) -> Card {
            index += 1
            let date = at(day, hour, minute)
            let item = ChecklistItem(id: "shot-item-\(index)", text: text, isDone: done,
                                     completedAt: done ? date : nil, dueDate: date, hasDueTime: timed)
            return Card(id: "shot-card-\(index)", title: text, type: .checklist, checklistItems: [item],
                        showOnLockScreen: true, targetDateTime: date, createdAt: date, updatedAt: date)
        }
        func memo(_ text: String, day: Int) -> Card {
            index += 1
            let date = at(day, 8)
            return Card(id: "shot-memo-\(index)", title: text, body: text, type: .quickNote,
                        showOnLockScreen: true, targetDateTime: date, createdAt: date, updatedAt: date)
        }
        let lang = arguments.firstIndex(of: "-store-shot-lang")
            .flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil } ?? "ko"
        let text = StoreShotText.all[lang] ?? StoreShotText.all["ko"]!
        let t = text.todos
        let cards = [
            todo(t[0], day: 0, hour: 19, minute: 30),
            todo(t[1], day: 0, hour: 21),
            todo(t[2], day: 0, hour: 18),
            todo(t[3], day: 0, hour: 14),
            todo(t[4], day: 0, hour: 10),
            todo(t[5], day: 1, hour: 7),
            todo(t[6], day: 2, hour: 11),
            todo(t[7], day: 3, hour: 9, timed: false),
            todo(t[8], day: 5, hour: 12),
            memo(text.memo, day: 0),
        ]
        do {
            try FileManager.default.createDirectory(at: cardURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(cards).write(to: cardURL, options: .atomic)
        } catch { fatalError("Store shot seed failed: \(error)") }

        // Photo buttons: soft colour + emoji, saved like a picked photo.
        func photo(_ emoji: String, _ color: UIColor) -> String? {
            guard let directory = store.lockScreenImageDirectory else { return nil }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let size = CGSize(width: 160, height: 160)
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            let data = UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 0.9) { context in
                color.setFill()
                context.fill(CGRect(origin: .zero, size: size))
                let text = emoji as NSString
                let font = UIFont.systemFont(ofSize: 96)
                let bounds = text.size(withAttributes: [.font: font])
                text.draw(at: CGPoint(x: (size.width - bounds.width) / 2, y: (size.height - bounds.height) / 2),
                          withAttributes: [.font: font])
            }
            let name = "quick-shot-\(emoji.unicodeScalars.first?.value ?? 0).jpg"
            guard let url = store.lockScreenImageURL(fileName: name) else { return nil }
            try? data.write(to: url, options: .atomic)
            store.relaxFileProtection(at: url)
            return name
        }
        let buttons = [
            PhotoQuickActionButton(id: "shot-baby", title: text.buttons[0], photoFileName: photo("🍼", UIColor(red: 1, green: 0.88, blue: 0.86, alpha: 1)),
                                   dailyGoal: 8, remindAfterMinutes: 180),
            PhotoQuickActionButton(id: "shot-water", title: text.buttons[1], photoFileName: photo("💧", UIColor(red: 0.84, green: 0.93, blue: 1, alpha: 1)),
                                   dailyGoal: 8),
            PhotoQuickActionButton(id: "shot-pill", title: text.buttons[2], photoFileName: photo("💊", UIColor(red: 0.9, green: 0.96, blue: 0.86, alpha: 1))),
            PhotoQuickActionButton(id: "shot-book", title: text.buttons[3], photoFileName: photo("📖", UIColor(red: 1, green: 0.96, blue: 0.82, alpha: 1)),
                                   mode: .timerRecord, dailyGoal: 30),
        ]
        let anchor = calendar.date(byAdding: .day, value: -288, to: today)
        let quick = PhotoQuickActionStore(store: store)
        quick.saveConfig(PhotoQuickActionConfig(buttons: buttons, title: text.name, anchorDate: anchor))
        let key = FlutterDate.dateKey(now)
        var records: [PhotoQuickRecord] = []
        func tap(_ button: String, _ title: String, minutesAgo: Int) {
            let time = now.addingTimeInterval(TimeInterval(-minutesAgo * 60))
            records.append(PhotoQuickRecord(id: "shot-\(records.count)", buttonId: button, title: title, kind: .check,
                                            startedAt: time, endedAt: time, duration: 0, dateKey: key))
        }
        for minutes in [400, 300, 200, 95] { tap("shot-baby", text.buttons[0], minutesAgo: minutes) }
        for minutes in [420, 260, 140] { tap("shot-water", text.buttons[1], minutesAgo: minutes) }
        tap("shot-pill", text.buttons[2], minutesAgo: 330)
        let readEnd = now.addingTimeInterval(-50 * 60)
        records.append(PhotoQuickRecord(id: "shot-read", buttonId: "shot-book", title: text.buttons[3], kind: .timer,
                                        startedAt: readEnd.addingTimeInterval(-32 * 60), endedAt: readEnd,
                                        duration: 32 * 60, dateKey: key))
        if let url = quick.recordsURL {
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .secondsSince1970
            try? encoder.encode(records.sorted { $0.startedAt < $1.startedAt }).write(to: url, options: .atomic)
        }

        var settings = LockScreenSettings.load(from: defaults)
        settings.template = templateName == "photo" ? .photoQuickActions : .calendarItems
        settings.save(to: defaults)
        store.isQuickAddTipDismissed = true
        defaults.removeObject(forKey: AppLanguagePreference.selectionKey)
        defaults.set(true, forKey: FlutterPreferenceKeys.hasCompletedOnboarding)
    }
}

extension DeviceQASupport {
    struct ReminderRecord: Codable { let calendarID: String; let reminderID: String }
    static var reminderRecordsURL: URL? { AppGroupStore().containerURL?.appendingPathComponent("device-qa-reminders.json") }

    static func createReminder() async throws -> ReminderRecord {
        guard try await AppleRemindersClient().requestAccess() else { throw AppleRemindersClient.SyncError.accessRequired }
        let events = EKEventStore()
        guard let source = events.defaultCalendarForNewReminders()?.source
            ?? events.sources.first(where: { $0.sourceType == .local }) else { throw AppleRemindersClient.SyncError.listUnavailable }
        let calendar = EKCalendar(for: .reminder, eventStore: events)
        calendar.title = "[LockTodoNote QA] \(UUID().uuidString.prefix(8))"
        calendar.source = source
        try events.saveCalendar(calendar, commit: true)
        let reminder = EKReminder(eventStore: events)
        reminder.title = "QA Apple Reminder"
        reminder.calendar = calendar
        reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        try events.save(reminder, commit: true)
        let record = ReminderRecord(calendarID: calendar.calendarIdentifier, reminderID: reminder.calendarItemIdentifier)
        if let url = reminderRecordsURL {
            var records = (try? JSONDecoder().decode([ReminderRecord].self, from: Data(contentsOf: url))) ?? []
            records.append(record)
            try JSONEncoder().encode(records).write(to: url, options: .atomic)
        }
        return record
    }

    static func cleanupReminders() throws {
        guard let url = reminderRecordsURL, FileManager.default.fileExists(atPath: url.path) else { return }
        let records = try JSONDecoder().decode([ReminderRecord].self, from: Data(contentsOf: url))
        let events = EKEventStore()
        for record in records {
            if let calendar = events.calendar(withIdentifier: record.calendarID), calendar.title.hasPrefix("[LockTodoNote QA]") {
                try events.removeCalendar(calendar, commit: true)
            }
        }
        try FileManager.default.removeItem(at: url)
    }
}

struct DeviceQAReminderControls: View {
    @EnvironmentObject private var sync: ReminderSyncService
    @State private var record: DeviceQASupport.ReminderRecord?
    @State private var status = "QA ready"
    var body: some View {
        Section("Device QA — real EventKit") {
            Button("QA Create Apple Reminder") {
                Task {
                    do {
                        let value = try await DeviceQASupport.createReminder()
                        record = value
                        await sync.connect()
                        for identifier in sync.selectedListIDs where identifier != value.calendarID {
                            await sync.setList(identifier, selected: false)
                        }
                        sync.refreshLists()
                        await sync.setList(value.calendarID, selected: true)
                        status = "QA imported"
                    } catch { status = "QA error: \(error.localizedDescription)" }
                }
            }.accessibilityIdentifier("qa.reminder.create")
            Button("QA Verify Apple Source") {
                let saved = DeviceQASupport.reminderRecordsURL.flatMap { try? Data(contentsOf: $0) }
                    .flatMap { try? JSONDecoder().decode([DeviceQASupport.ReminderRecord].self, from: $0) }?.last
                guard let record = record ?? saved,
                      let reminder = EKEventStore().calendarItem(withIdentifier: record.reminderID) as? EKReminder else {
                    status = "QA missing source"; return
                }
                status = reminder.isCompleted ? "QA source completed" : "QA source pending"
            }.accessibilityIdentifier("qa.reminder.verify")
            Text(status).accessibilityIdentifier("qa.reminder.status")
        }
    }
}
#endif
