import Foundation
#if canImport(UserNotifications)
import UserNotifications
#endif

/// "Remind me N hours after the last record": one pending local notification
/// per button, rebuilt from the records after every change so it always
/// counts from the latest tap or finished session.
public enum PhotoQuickReminderScheduler {
    public static let identifierPrefix = "photoquick.remind."

    public static func identifier(buttonId: String) -> String { identifierPrefix + buttonId }

    /// When this button's reminder should fire, or nil when none is due:
    /// no reminder set, nothing recorded yet, today's goal already met, its
    /// timer is running, or the time has already passed.
    public static func nextFireDate(
        for button: PhotoQuickActionButton,
        records: [PhotoQuickRecord],
        runningTimerButtonId: String?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Date? {
        guard let minutes = button.remindAfterMinutes, minutes > 0,
              runningTimerButtonId != button.id else { return nil }
        let mine = records.filter { $0.buttonId == button.id }
        guard let last = mine.map(\.endedAt).max() else { return nil }
        if let goal = button.dailyGoal {
            let todayKey = FlutterDate.dateKey(now, calendar: calendar)
            let today = mine.filter { $0.dateKey == todayKey }
            let progress = button.mode == .timerRecord
                ? Int(today.filter { $0.kind == .timer }.reduce(0) { $0 + $1.duration }) / 60
                : today.filter { $0.kind == .check }.count
            if progress >= goal { return nil }
        }
        let fire = last.addingTimeInterval(TimeInterval(minutes * 60))
        return fire > now.addingTimeInterval(5) ? fire : nil
    }

    /// "3시간", "1시간 30분", "45분" (or English).
    /// "1 hr 30 min" in the person's language: Korean and English as written,
    /// every other language through the system's duration formatter.
    public static func intervalText(minutes: Int, languageCode: String?) -> String {
        switch languageCode {
        case "ko": return intervalText(minutes: minutes, korean: true)
        case "en", nil: return intervalText(minutes: minutes, korean: false)
        default:
            let formatter = DateComponentsFormatter()
            formatter.allowedUnits = [.hour, .minute]
            formatter.unitsStyle = .short
            var calendar = Calendar(identifier: .gregorian)
            calendar.locale = Locale(identifier: languageCode ?? "en")
            formatter.calendar = calendar
            return formatter.string(from: TimeInterval(minutes * 60)) ?? intervalText(minutes: minutes, korean: false)
        }
    }

    public static func intervalText(minutes: Int, korean: Bool) -> String {
        let hours = minutes / 60, rest = minutes % 60
        if korean {
            if hours == 0 { return "\(rest)분" }
            return rest == 0 ? "\(hours)시간" : "\(hours)시간 \(rest)분"
        }
        if hours == 0 { return "\(rest) min" }
        return rest == 0 ? "\(hours) hr" : "\(hours) hr \(rest) min"
    }

    #if canImport(UserNotifications)
    /// Replaces every photo-button reminder with fresh ones. Safe to call often.
    @MainActor
    public static func reschedule(store: AppGroupStore = AppGroupStore(), now: Date = Date()) async {
        let center = UNUserNotificationCenter.current()
        let pending = await center.pendingNotificationRequests()
        center.removePendingNotificationRequests(
            withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(identifierPrefix) }
        )
        let status = await center.notificationSettings().authorizationStatus
        guard status == .authorized || status == .provisional else { return }
        guard SharedEntitlementResolver.resolve(from: store, now: now).canUsePhotoQuickActionsPro else { return }

        let quick = PhotoQuickActionStore(store: store)
        let config = quick.loadConfig()
        let records = quick.loadRecords()
        let runningId = quick.loadTimer()?.buttonId
        let language = preferredLanguage(store: store)

        for button in config.buttons {
            guard let fire = nextFireDate(for: button, records: records, runningTimerButtonId: runningId, now: now),
                  let minutes = button.remindAfterMinutes else { continue }
            let content = UNMutableNotificationContent()
            content.title = button.title
            let interval = intervalText(minutes: minutes, languageCode: language)
            content.body = (reminderBodies[language ?? "en"] ?? reminderBodies["en"]!)
                .replacingOccurrences(of: "%@", with: interval)
            content.sound = .default
            content.userInfo = ["reminder_kind": "photo_quick_action"]
            let request = UNNotificationRequest(
                identifier: identifier(buttonId: button.id),
                content: content,
                trigger: UNTimeIntervalNotificationTrigger(timeInterval: max(1, fire.timeIntervalSince(now)), repeats: false)
            )
            try? await center.add(request)
        }
    }
    #endif

    /// "%@" is the time since the last record.
    private static let reminderBodies: [String: String] = [
        "ko": "마지막 기록 후 %@이 지났어요. 잠금화면에서 사진을 눌러 기록하세요.",
        "en": "It's been %@ since the last one. Tap the photo on your Lock Screen to log it.",
        "ja": "前回の記録から%@が経ちました。ロック画面の写真をタップして記録しましょう。",
        "zh-Hans": "距上次记录已过去 %@。轻点锁屏上的照片即可记录。",
        "zh-Hant": "距上次記錄已過了 %@。點一下鎖定畫面上的照片即可記錄。",
        "de": "Seit dem letzten Mal sind %@ vergangen. Tippe auf das Foto auf dem Sperrbildschirm, um es zu erfassen.",
        "fr": "%@ se sont écoulées depuis la dernière fois. Touchez la photo sur l'écran verrouillé pour l'enregistrer.",
        "es": "Han pasado %@ desde la última vez. Toca la foto en la pantalla bloqueada para registrarlo.",
        "ar": "مرّ %@ منذ آخر مرة. المس الصورة على شاشة القفل لتسجيلها.",
        "hi": "पिछली बार से %@ हो गए। दर्ज करने के लिए लॉक स्क्रीन पर फ़ोटो टैप करें।",
    ]

    /// The app's language: the in-app override first, else the device's.
    /// Returns a catalog code such as "ko", "ja" or "zh-Hant".
    private static func preferredLanguage(store: AppGroupStore) -> String? {
        let raw: String
        if let override = store.defaults?.string(forKey: "app.languageOverride"), !override.isEmpty, override != "system" {
            raw = override
        } else {
            raw = Locale.preferredLanguages.first ?? "en"
        }
        if raw.hasPrefix("zh") {
            return raw.contains("Hant") || raw.hasSuffix("TW") || raw.hasSuffix("HK") ? "zh-Hant" : "zh-Hans"
        }
        let code = String(raw.prefix { $0 != "-" && $0 != "_" })
        return reminderBodies[code] == nil ? "en" : code
    }
}
