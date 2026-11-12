import SwiftUI
import UIKit
import LockTodoNoteShared

enum PhotoQuickActionsCopy {
    static var templateName: String { appString(localized: "photoQuick.name", defaultValue: "Photo Quick Actions") }
    static var shortName: String { appString(localized: "photoQuick.shortName", defaultValue: "Photo") }
    static func loggedToday(_ count: Int) -> String {
        String(format: appString(localized: "photoQuick.loggedToday", defaultValue: "%1$@ logged today"), locale: appLocale(), String(describing: count))
    }

    /// Spoken form of the line under a button's name.
    static func detail(_ button: PhotoQuickButtonActivityState) -> String {
        if let doneAt = button.doneAt {
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = appLocale()
            return formatter.localizedString(for: Date(timeIntervalSince1970: doneAt), relativeTo: Date())
        }
        return hint(button)
    }

    static func hint(_ button: PhotoQuickButtonActivityState) -> String {
        button.isTimer
            ? appString(localized: "photoQuick.tapStart", defaultValue: "Tap to start")
            : appString(localized: "photoQuick.tapLog", defaultValue: "Tap to log")
    }

    static var instantModeName: String { appString(localized: "photoQuick.instant", defaultValue: "Log a tap") }
    static var timerModeName: String { appString(localized: "photoQuick.timer", defaultValue: "Timer") }

    static var templateDescription: String {
        appString(localized: "photoQuick.description", defaultValue: "Tap a photo to finish fast and log your time.")
    }
}

/// In-app mirror of the Lock Screen layout, drawn from the same activity
/// state the Live Activity receives, so what the settings show is what lands.
struct PhotoQuickActionsPreview: View {
    let state: PhotoQuickActionsActivityState
    var appGroup = AppGroupStore()

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title = state.headerText() {
                Text(title)
                    .font(.footnote.weight(.bold))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity)
            } else {
            HStack {
                Text("LockTodoNote")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(.white.opacity(0.85))
                Spacer()
                if !state.buttons.isEmpty {
                    Label(
                        PhotoQuickActionsCopy.loggedToday(state.doneCount),
                        systemImage: "checkmark.circle.fill"
                    )
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(state.doneCount > 0 ? .green : .white.opacity(0.6))
                }
            }
            }
            if let timer = state.timer {
                timerPanel(timer)
            } else if state.buttons.isEmpty {
                Text(appString(localized: "photoQuick.addPhoto", defaultValue: "Add a photo button"))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.7))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(alignment: .top, spacing: 4) {
                    ForEach(state.buttons) { button in
                        cell(button).frame(maxWidth: .infinity)
                    }
                }
                .frame(maxHeight: .infinity)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .accessibilityElement(children: .contain)
    }

    private func cell(_ button: PhotoQuickButtonActivityState) -> some View {
        VStack(spacing: 4) {
            PhotoQuickAvatarView(fileName: button.photoFileName, symbolName: button.symbolName, size: 64, appGroup: appGroup)
                .overlay(alignment: .topTrailing) { PhotoQuickCountBadge(button: button) }
            Text(button.title.isEmpty ? " " : button.title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            PhotoQuickDetailText(button: button)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.white.opacity(0.7))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    private func timerPanel(_ timer: PhotoQuickTimerActivityState) -> some View {
        HStack(spacing: 12) {
            PhotoQuickAvatarView(fileName: timer.photoFileName, symbolName: timer.symbolName, size: 64, appGroup: appGroup)
                .overlay(Circle().stroke(timer.isPaused ? Color.orange : Color.green, lineWidth: 2.5))
            VStack(alignment: .leading, spacing: 4) {
                Text(timer.title).font(.subheadline.weight(.semibold)).lineLimit(1)
                PhotoQuickElapsedLabel(timer: timer)
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .monospacedDigit()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(spacing: 8) {
                Capsule().fill(Color.orange).frame(width: 92, height: 36)
                    .overlay(Text(timer.isPaused ? appString(localized: "photoQuick.resume", defaultValue: "Resume")
                                  : appString(localized: "photoQuick.pause", defaultValue: "Pause")).font(.caption.bold()))
                Capsule().fill(Color.red).frame(width: 92, height: 36)
                    .overlay(Text(appString(localized: "photoQuick.stop", defaultValue: "Stop")).font(.caption.bold()))
            }
        }
        .frame(maxHeight: .infinity)
    }
}

struct PhotoQuickElapsedLabel: View {
    let timer: PhotoQuickTimerActivityState

    var body: some View {
        if let since = timer.runningSince {
            Text(Date(timeIntervalSince1970: since), style: .timer)
        } else {
            Text(PhotoQuickFormat.clock(timer.pausedElapsed ?? 0))
        }
    }
}

struct PhotoQuickAvatarView: View {
    let fileName: String?
    let symbolName: String
    let size: CGFloat
    var appGroup = AppGroupStore()
    var background: Color = Color.white.opacity(0.18)
    var foreground: Color = .white

    var body: some View {
        Group {
            if let image = PhotoQuickActionImageStore(store: appGroup).image(fileName: fileName) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    if let tint = Color.photoQuickIcon(symbolName) {
                        // Catalogue icons wear their own colour, like an app icon.
                        Circle().fill(LinearGradient(colors: [tint.opacity(0.75), tint],
                                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                        Image(systemName: symbolName)
                            .font(.system(size: size * 0.42, weight: .semibold))
                            .foregroundStyle(.white)
                    } else {
                        Circle().fill(background)
                        Image(systemName: symbolName)
                            .font(.system(size: size * 0.4, weight: .semibold))
                            .foregroundStyle(foreground)
                    }
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }
}

enum PhotoQuickFormat {
    static func clock(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600, minutes = (total % 3600) / 60, secs = total % 60
        return hours > 0
            ? String(format: "%d:%02d:%02d", hours, minutes, secs)
            : String(format: "%d:%02d", minutes, secs)
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let hours = total / 3600, minutes = (total % 3600) / 60
        if hours > 0 { return String(format: appString(localized: "photoQuick.hoursMinutes", defaultValue: "%1$@h %2$@m"), locale: appLocale(), String(describing: hours), String(describing: minutes)) }
        if total < 60 { return String(format: appString(localized: "photoQuick.seconds", defaultValue: "%1$@s"), locale: appLocale(), String(describing: total)) }
        return String(format: appString(localized: "photoQuick.minutes", defaultValue: "%1$@m"), locale: appLocale(), String(describing: minutes))
    }
}

/// Today's count — or "3/8" against the daily goal, green once reached — on
/// the corner of a photo, so the photo itself stays visible.
struct PhotoQuickCountBadge: View {
    let button: PhotoQuickButtonActivityState

    var body: some View {
        if let text = button.progressText(minutesSuffix: appString(localized: "photoQuick.minuteSuffix", defaultValue: "m")) {
            Text(text)
                .font(.system(size: 12, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .frame(minWidth: 22, minHeight: 22)
                .background(
                    button.dailyGoal == nil || button.goalReached ? Color.green : Color.black.opacity(0.65),
                    in: Capsule()
                )
                .offset(x: 6, y: -2)
                .accessibilityLabel(button.dailyGoal == nil
                    ? String(format: appString(localized: "photoQuick.todayCount", defaultValue: "%1$@ today"), locale: appLocale(), String(describing: text))
                    : String(format: appString(localized: "photoQuick.goal", defaultValue: "Goal %1$@"), locale: appLocale(), String(describing: text)))
        }
    }
}

/// "1시간 13분 전" since the last record, counting up by itself; a hint before the first.
struct PhotoQuickDetailText: View {
    let button: PhotoQuickButtonActivityState

    var body: some View {
        if let doneAt = button.doneAt {
            Text(appString(localized: "photoQuick.relativePrefix", defaultValue: ""))
                + Text(Date(timeIntervalSince1970: doneAt), style: .relative)
                + Text(appString(localized: "photoQuick.relativeSuffix", defaultValue: " ago"))
        } else {
            Text(PhotoQuickActionsCopy.hint(button))
        }
    }
}
