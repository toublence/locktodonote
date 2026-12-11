import SwiftUI
import LockTodoNoteShared

/// What someone sees when they tap the locked Photo template: a live-looking
/// Lock Screen sample and every thing the template does, in plain words.
struct PhotoQuickActionsPromoView: View {
    /// Set once the starter trial has ended, to explain why it is locked.
    var freeDayUsed = false

    @Environment(\.palette) private var palette

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(bilingualString(
                    korean: "잠금화면에서 사진만 누르면 기록 끝",
                    english: "Tap a photo on your Lock Screen. That's it."
                ))
                .font(.title3.weight(.bold))
                .foregroundStyle(palette.textPrimary)
                Text(bilingualString(
                    korean: "앱을 열지 않아도 언제 했는지, 몇 번 했는지, 얼마나 했는지 남아요.",
                    english: "When, how often and how long — logged without opening the app."
                ))
                .font(.subheadline)
                .foregroundStyle(palette.textSecondary)
            }

            sampleCard(Self.sampleButtons)
            sampleCard(Self.sampleTimer)

            Text(bilingualString(
                korean: "육아 기록 · 물 마시기 · 약 챙기기 · 독서 · 운동 · 공부",
                english: "Baby care · Water · Medicine · Reading · Workout · Study"
            ))
            .font(.caption.weight(.semibold))
            .foregroundStyle(palette.accent)
            .frame(maxWidth: .infinity)

            VStack(alignment: .leading, spacing: 14) {
                benefit("hand.tap.fill",
                        bilingualString(korean: "누르면 바로 기록", english: "One tap to log"),
                        bilingualString(korean: "잠금화면에서 사진을 누르면 시각이 기록되고, 사진 아래에 '12분 전'처럼 지난 시간이 보여요.",
                                        english: "Tap a photo and the time is saved; below it you see how long ago, like '12 min ago'."))
                benefit("timer",
                        bilingualString(korean: "타이머", english: "Timer"),
                        bilingualString(korean: "누르면 시간을 재기 시작하고, 잠금화면에서 일시정지·종료까지 할 수 있어요.",
                                        english: "Start timing with a tap; pause and stop right on the Lock Screen."))
                benefit("target",
                        bilingualString(korean: "하루 목표", english: "Daily goals"),
                        bilingualString(korean: "'물 3/8'처럼 오늘 진행이 보이고, 다 채우면 초록색으로 바뀌어요.",
                                        english: "See today's progress like 'Water 3/8'; it turns green when done."))
                benefit("bell.badge.fill",
                        bilingualString(korean: "시간 지나면 알림", english: "Reminders"),
                        bilingualString(korean: "마지막 기록 후 3시간이 지나면 알려줘요. 놓치기 쉬운 약·수유에 좋아요.",
                                        english: "Get nudged 3 hours after the last one — great for medicine or feeding."))
                benefit("calendar.badge.clock",
                        bilingualString(korean: "이름과 D+날짜", english: "Name and day count"),
                        bilingualString(korean: "'민지 D+288'처럼 카드 맨 위에 보여요.",
                                        english: "Show a line like 'Mia D+288' at the top."))
                benefit("arrow.uturn.backward.circle.fill",
                        bilingualString(korean: "잘못 눌러도 바로 취소", english: "Undo a mistake"),
                        bilingualString(korean: "누른 직후 3초 동안 취소 버튼이 나와요. 오늘 기록은 앱에서 시간순으로 볼 수 있어요.",
                                        english: "An undo button appears for 3 seconds. See today's timeline in the app."))
            }

            if freeDayUsed {
                Label(
                    appString(
                        localized: "photoQuick.promoProNote",
                        defaultValue: "Unlock instant buttons, timers, goals, and reminders with Pro or a 24-hour ad pass."
                    ),
                    systemImage: "sparkles"
                )
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(palette.textPrimary)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
    }

    private func sampleCard(_ state: PhotoQuickActionsActivityState) -> some View {
        PhotoQuickActionsPreview(state: state)
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(height: 152)
            .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .accessibilityLabel(bilingualString(korean: "잠금화면 예시", english: "Lock Screen example"))
    }

    private func benefit(_ icon: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .font(.body.weight(.semibold))
                .foregroundStyle(palette.accent)
                .frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(palette.textPrimary)
                Text(detail).font(.footnote).foregroundStyle(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Samples

    private static var sampleButtons: PhotoQuickActionsActivityState {
        let now = Date()
        func ago(_ minutes: Double) -> Double { now.addingTimeInterval(-minutes * 60).timeIntervalSince1970 }
        return PhotoQuickActionsActivityState(
            buttons: [
                PhotoQuickButtonActivityState(
                    id: "water", title: bilingualString(korean: "물 마시기", english: "Water"), photoFileName: nil,
                    symbolName: "drop.fill", mode: PhotoQuickActionMode.instantComplete.rawValue,
                    isDone: true, doneAt: ago(25), todayCount: 3, dailyGoal: 8),
                PhotoQuickButtonActivityState(
                    id: "pill", title: bilingualString(korean: "약", english: "Medicine"), photoFileName: nil,
                    symbolName: "pills.fill", mode: PhotoQuickActionMode.instantComplete.rawValue,
                    isDone: true, doneAt: ago(130), todayCount: 2, dailyGoal: 2),
                PhotoQuickButtonActivityState(
                    id: "read", title: bilingualString(korean: "독서", english: "Reading"), photoFileName: nil,
                    symbolName: "book.fill", mode: PhotoQuickActionMode.timerRecord.rawValue,
                    isDone: true, doneAt: ago(60), todaySeconds: 1_920, todayCount: 1, dailyGoal: 30),
                PhotoQuickButtonActivityState(
                    id: "walk", title: bilingualString(korean: "산책", english: "Walk"), photoFileName: nil,
                    symbolName: "figure.walk", mode: PhotoQuickActionMode.instantComplete.rawValue,
                    isDone: false),
            ],
            timer: nil,
            doneCount: 6,
            dateKey: FlutterDate.dateKey(now),
            title: bilingualString(korean: "민지", english: "Mia"),
            anchorDate: now.addingTimeInterval(-288 * 86_400).timeIntervalSince1970
        )
    }

    private static var sampleTimer: PhotoQuickActionsActivityState {
        let now = Date()
        return PhotoQuickActionsActivityState(
            buttons: [],
            timer: PhotoQuickTimerActivityState(
                sessionId: "sample", buttonId: "read", title: bilingualString(korean: "독서", english: "Reading"),
                photoFileName: nil, symbolName: "book.fill",
                runningSince: now.addingTimeInterval(-15 * 60 - 32).timeIntervalSince1970,
                pausedElapsed: nil, linkedTodoText: nil
            ),
            doneCount: 6,
            dateKey: FlutterDate.dateKey(now)
        )
    }
}
