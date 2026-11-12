import ActivityKit
import LockTodoNoteShared
import SwiftUI
import UIKit
import WidgetKit

// Lock Screen and Dynamic Island views for the Photo Quick Actions template.
// Only reached when `lockScreenLayout == "photoQuickActions"`; every other
// template keeps its existing views untouched.

let photoQuickActionsLayoutID = LockScreenTemplate.photoQuickActions.rawValue

func isPhotoQuickActionsLayout(_ state: GlanceDashboardAttributes.ContentState) -> Bool {
  state.lockScreenLayout == photoQuickActionsLayoutID
}

private let photoQuickOpenURL = URL(string: "glancecard://dashboard?source=live_activity")!

// MARK: - Lock Screen

@available(iOSApplicationExtension 16.1, *)
struct PhotoQuickActionsLayout: View {
  let state: GlanceDashboardAttributes.ContentState

  var body: some View {
    if let quick = state.photoQuickActions, !quick.buttons.isEmpty || quick.timer != nil {
      VStack(alignment: .leading, spacing: 8) {
        header(quick)
        if let timer = quick.timer {
          PhotoQuickTimerPanel(timer: timer)
        } else {
          PhotoQuickButtonRow(buttons: quick.buttons)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    } else {
      Link(destination: photoQuickOpenURL) {
        VStack(spacing: 6) {
          Image(systemName: "person.crop.circle.badge.plus")
            .font(.title2)
          Text(localized("photoQuick.setupButtons", defaultValue: "Set up photo buttons in the app"))
            .font(.footnote.weight(.semibold))
            .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
  }

  /// The header plus, after a record, an undo button on the right.
  private func header(_ quick: PhotoQuickActionsActivityState) -> some View {
    headerContent(quick)
      .padding(.horizontal, quick.undoRecordId != nil && quick.headerText() != nil ? 72 : 0)
      .frame(maxWidth: .infinity)
      .overlay(alignment: .trailing) { undoButton(quick) }
  }

  @ViewBuilder
  private func undoButton(_ quick: PhotoQuickActionsActivityState) -> some View {
    if #available(iOSApplicationExtension 17.0, *), let recordId = quick.undoRecordId, quick.timer == nil {
      Button(intent: PhotoQuickUndoIntent(recordId: recordId)) {
        Label(
          String(format: localized("photoQuick.undo", defaultValue: "Undo %1$@"), locale: widgetLocale(), String(describing: quick.undoTitle ?? "")),
          systemImage: "arrow.uturn.backward"
        )
        .font(.system(size: 11, weight: .semibold))
        .lineLimit(1)
        .foregroundStyle(.white)
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(Color.black.opacity(0.45), in: Capsule())
        .frame(maxWidth: 130, alignment: .trailing)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(localized("photoQuick.undoLast", defaultValue: "Undo the last record"))
    }
  }

  @ViewBuilder
  private func headerContent(_ quick: PhotoQuickActionsActivityState) -> some View {
    if let title = quick.headerText() {
      // The user's own line, e.g. "민지 D+288", centred like a caption.
      Text(title)
        .font(.footnote.weight(.bold))
        .foregroundStyle(.white)
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .shadow(color: .black.opacity(0.6), radius: 2)
        .frame(maxWidth: .infinity)
    } else {
      defaultHeader(quick)
    }
  }

  private func defaultHeader(_ quick: PhotoQuickActionsActivityState) -> some View {
    HStack(spacing: 6) {
      Text("LockTodoNote")
        .font(.caption2.weight(.bold))
        .foregroundStyle(.white.opacity(0.85))
      Spacer(minLength: 4)
      // The undo button takes this spot once something is recorded.
      if !quick.buttons.isEmpty, quick.undoRecordId == nil {
        Label(
          String(format: localized("photoQuick.loggedToday", defaultValue: "%1$@ logged today"), locale: widgetLocale(), String(describing: quick.doneCount)),
          systemImage: "checkmark.circle.fill"
        )
        .font(.caption2.weight(.semibold))
        .foregroundStyle(quick.doneCount > 0 ? .green : .white.opacity(0.6))
        .lineLimit(1)
      }
    }
  }
}

@available(iOSApplicationExtension 16.1, *)
private struct PhotoQuickButtonRow: View {
  let buttons: [PhotoQuickButtonActivityState]

  var body: some View {
    HStack(alignment: .top, spacing: 4) {
      ForEach(buttons) { button in
        tappable(button)
          .frame(maxWidth: .infinity)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  @ViewBuilder
  private func tappable(_ button: PhotoQuickButtonActivityState) -> some View {
    // Every tap is logged, so a button never becomes inactive.
    if #available(iOSApplicationExtension 17.0, *) {
      Button(intent: PhotoQuickTapIntent(buttonId: button.id)) {
        PhotoQuickButtonCell(button: button)
      }
      .buttonStyle(.plain)
      .accessibilityLabel(button.title)
      .accessibilityHint(button.isTimer
        ? localized("photoQuick.startsTimer", defaultValue: "Starts the timer")
        : localized("photoQuick.logsNow", defaultValue: "Logs it now"))
    } else {
      // iOS 16 Live Activities cannot run intents; open the app instead.
      Link(destination: photoQuickOpenURL) {
        PhotoQuickButtonCell(button: button)
      }
    }
  }
}

@available(iOSApplicationExtension 16.1, *)
private struct PhotoQuickButtonCell: View {
  let button: PhotoQuickButtonActivityState

  var body: some View {
    VStack(spacing: 4) {
      PhotoQuickAvatar(fileName: button.photoFileName, symbolName: button.symbolName, size: 64)
        .shadow(color: .black.opacity(0.35), radius: 3, y: 1)
        .overlay(alignment: .topTrailing) {
          // Today's count, or "3/8" against the goal — green once reached.
          if let text = button.progressText(minutesSuffix: localized("photoQuick.minuteSuffix", defaultValue: "m")) {
            Text(text)
              .font(.system(size: 11, weight: .bold))
              .monospacedDigit()
              .foregroundStyle(.white)
              .padding(.horizontal, 5)
              .frame(minWidth: 20, minHeight: 20)
              .background(
                button.dailyGoal == nil || button.goalReached ? Color.green : Color.black.opacity(0.65),
                in: Capsule()
              )
              .offset(x: 4, y: -1)
          }
        }
      Text(button.title)
        .font(.caption.weight(.bold))
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .shadow(color: .black.opacity(0.6), radius: 2)
      detailText
        .environment(\.locale, widgetLocale())
        .font(.system(size: 10, weight: .semibold))
        .foregroundStyle(.white.opacity(0.9))
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .shadow(color: .black.opacity(0.6), radius: 2)
    }
    .frame(maxWidth: .infinity)
    .contentShape(Rectangle())
  }

  /// Time since the last tap or finished session ("1시간 13분 전"), counting up
  /// on its own; before the first one, what a tap will do.
  @ViewBuilder
  private var detailText: some View {
    if let doneAt = button.doneAt {
      Text(localized("photoQuick.relativePrefix", defaultValue: ""))
        + Text(Date(timeIntervalSince1970: doneAt), style: .relative)
        + Text(localized("photoQuick.relativeSuffix", defaultValue: " ago"))
    } else {
      Text(button.isTimer ? localized("photoQuick.tapStart", defaultValue: "Tap to start") : localized("photoQuick.tapLog", defaultValue: "Tap to log"))
    }
  }
}

@available(iOSApplicationExtension 16.1, *)
private struct PhotoQuickTimerPanel: View {
  let timer: PhotoQuickTimerActivityState

  var body: some View {
    HStack(spacing: 12) {
      PhotoQuickAvatar(fileName: timer.photoFileName, symbolName: timer.symbolName, size: 64)
        .overlay(Circle().stroke(timer.isPaused ? Color.orange : Color.green, lineWidth: 2.5))
      VStack(alignment: .leading, spacing: 4) {
        HStack(spacing: 6) {
          Text(timer.title)
            .font(.subheadline.weight(.semibold))
            .lineLimit(1)
          if timer.isPaused {
            Text(localized("photoQuick.paused", defaultValue: "Paused"))
              .font(.caption2.weight(.bold))
              .foregroundStyle(.orange)
          }
        }
        PhotoQuickElapsedText(timer: timer)
          .font(.system(size: 30, weight: .semibold, design: .rounded))
          .monospacedDigit()
          .lineLimit(1)
          .minimumScaleFactor(0.7)
        if let todo = timer.linkedTodoText, !todo.isEmpty, todo != timer.title {
          Text(todo)
            .font(.caption2)
            .foregroundStyle(.white.opacity(0.7))
            .lineLimit(1)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      PhotoQuickTimerControls(timer: timer, compact: false)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// Pause/resume and stop. Hidden on iOS 16, where Live Activities cannot run intents.
@available(iOSApplicationExtension 16.1, *)
struct PhotoQuickTimerControls: View {
  let timer: PhotoQuickTimerActivityState
  let compact: Bool

  var body: some View {
    if #available(iOSApplicationExtension 17.0, *) {
      let layout = compact
        ? AnyLayout(HStackLayout(spacing: 8))
        : AnyLayout(VStackLayout(spacing: 8))
      layout {
        Button(intent: PhotoQuickTimerControlIntent(
          action: timer.isPaused ? "resume" : "pause", sessionId: timer.sessionId
        )) {
          controlLabel(
            timer.isPaused ? localized("photoQuick.resume", defaultValue: "Resume") : localized("photoQuick.pause", defaultValue: "Pause"),
            systemImage: timer.isPaused ? "play.fill" : "pause.fill",
            color: .orange
          )
        }
        .buttonStyle(.plain)
        Button(intent: PhotoQuickTimerControlIntent(action: "stop", sessionId: timer.sessionId)) {
          controlLabel(localized("photoQuick.stop", defaultValue: "Stop"), systemImage: "stop.fill", color: .red)
        }
        .buttonStyle(.plain)
      }
    } else {
      Link(destination: photoQuickOpenURL) {
        Image(systemName: "arrow.up.forward.app")
          .font(.body.weight(.semibold))
          .frame(width: 44, height: 44)
      }
    }
  }

  private func controlLabel(_ title: String, systemImage: String, color: Color) -> some View {
    Label(title, systemImage: systemImage)
      .font(.caption.weight(.bold))
      .lineLimit(1)
      .minimumScaleFactor(0.7)
      .foregroundStyle(.white)
      .padding(.horizontal, 12)
      .frame(minWidth: compact ? 0 : 92, minHeight: 36)
      .background(color, in: Capsule())
      .contentShape(Capsule())
  }
}

/// Counts up with the system timer text while running — no per-second updates.
@available(iOSApplicationExtension 16.1, *)
struct PhotoQuickElapsedText: View {
  let timer: PhotoQuickTimerActivityState

  var body: some View {
    if let since = timer.runningSince {
      Text(Date(timeIntervalSince1970: since), style: .timer)
    } else {
      Text(photoQuickClock(timer.pausedElapsed ?? 0))
    }
  }
}

@available(iOSApplicationExtension 16.1, *)
struct PhotoQuickAvatar: View {
  let fileName: String?
  let symbolName: String
  let size: CGFloat

  var body: some View {
    Group {
      if let image = photoQuickImage(fileName: fileName) {
        Image(uiImage: image)
          .resizable()
          .scaledToFill()
      } else {
        ZStack {
          if let tint = Color.photoQuickIcon(symbolName) {
            Circle().fill(LinearGradient(colors: [tint.opacity(0.75), tint],
                                         startPoint: .topLeading, endPoint: .bottomTrailing))
          } else {
            Circle().fill(Color.white.opacity(0.18))
          }
          Image(systemName: symbolName)
            .font(.system(size: size * 0.4, weight: .semibold))
            .foregroundStyle(.white)
        }
      }
    }
    .frame(width: size, height: size)
    .clipShape(Circle())
  }
}

// MARK: - Dynamic Island

@available(iOSApplicationExtension 16.1, *)
struct PhotoQuickIslandLeading: View {
  let state: GlanceDashboardAttributes.ContentState

  var body: some View {
    if let timer = state.photoQuickActions?.timer {
      HStack(spacing: 8) {
        PhotoQuickAvatar(fileName: timer.photoFileName, symbolName: timer.symbolName, size: 36)
        VStack(alignment: .leading, spacing: 1) {
          Text(timer.title).font(.caption.bold()).lineLimit(1)
          if let todo = timer.linkedTodoText, !todo.isEmpty {
            Text(todo).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
          }
        }
      }
    } else {
      VStack(alignment: .leading, spacing: 2) {
        Text("LockTodoNote").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        Text(localized("photoQuick.name", defaultValue: "Photo Quick Actions")).font(.caption.bold()).lineLimit(1)
      }
    }
  }
}

@available(iOSApplicationExtension 16.1, *)
struct PhotoQuickIslandTrailing: View {
  let state: GlanceDashboardAttributes.ContentState

  var body: some View {
    if let timer = state.photoQuickActions?.timer {
      PhotoQuickElapsedText(timer: timer)
        .font(.title3.weight(.semibold))
        .monospacedDigit()
        .multilineTextAlignment(.trailing)
        .frame(maxWidth: 110, alignment: .trailing)
    } else {
      Text(photoQuickCount(state))
        .font(.title3.weight(.semibold))
    }
  }
}

@available(iOSApplicationExtension 16.1, *)
struct PhotoQuickIslandBottom: View {
  let state: GlanceDashboardAttributes.ContentState

  var body: some View {
    if let timer = state.photoQuickActions?.timer {
      PhotoQuickTimerControls(timer: timer, compact: true)
        .frame(maxWidth: .infinity, alignment: .trailing)
    } else if let quick = state.photoQuickActions, !quick.buttons.isEmpty {
      // Names only: four photos do not fit the island comfortably.
      HStack(spacing: 10) {
        ForEach(quick.buttons) { button in
          Label(
            button.todayCount.map { "\(button.title) \($0)" } ?? button.title,
            systemImage: button.isDone ? "checkmark.circle.fill" : "circle"
          )
            .font(.caption)
            .foregroundStyle(button.isDone ? .green : .white)
            .lineLimit(1)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    } else {
      Link(destination: photoQuickOpenURL) {
        Label(localized("photoQuick.setup", defaultValue: "Set up in app"), systemImage: "arrow.up.forward.app")
          .font(.caption)
      }
    }
  }
}

@available(iOSApplicationExtension 16.1, *)
struct PhotoQuickIslandCompactLeading: View {
  let state: GlanceDashboardAttributes.ContentState

  var body: some View {
    if let timer = state.photoQuickActions?.timer {
      PhotoQuickAvatar(fileName: timer.photoFileName, symbolName: timer.symbolName, size: 22)
    } else {
      Image(systemName: "person.crop.circle.badge.checkmark")
    }
  }
}

@available(iOSApplicationExtension 16.1, *)
struct PhotoQuickIslandCompactTrailing: View {
  let state: GlanceDashboardAttributes.ContentState

  var body: some View {
    if let timer = state.photoQuickActions?.timer {
      PhotoQuickElapsedText(timer: timer)
        .font(.caption2.bold())
        .monospacedDigit()
        .frame(maxWidth: 52)
        .foregroundStyle(timer.isPaused ? .orange : .green)
    } else {
      Text(photoQuickCount(state)).font(.caption2.bold())
    }
  }
}

@available(iOSApplicationExtension 16.1, *)
struct PhotoQuickIslandMinimal: View {
  let state: GlanceDashboardAttributes.ContentState

  var body: some View {
    if let timer = state.photoQuickActions?.timer {
      PhotoQuickAvatar(fileName: timer.photoFileName, symbolName: timer.symbolName, size: 20)
    } else {
      Text(photoQuickCount(state)).font(.caption2.bold())
    }
  }
}

// MARK: - Helpers

private func photoQuickCount(_ state: GlanceDashboardAttributes.ContentState) -> String {
  guard let quick = state.photoQuickActions else { return "–" }
  return "\(quick.doneCount)"
}

func photoQuickClock(_ seconds: TimeInterval) -> String {
  let total = max(0, Int(seconds))
  let hours = total / 3600
  let minutes = (total % 3600) / 60
  let secs = total % 60
  return hours > 0
    ? String(format: "%d:%02d:%02d", hours, minutes, secs)
    : String(format: "%d:%02d", minutes, secs)
}

func photoQuickDuration(_ seconds: TimeInterval) -> String {
  let total = max(0, Int(seconds))
  let hours = total / 3600
  let minutes = max(total >= 60 ? (total % 3600) / 60 : 0, 0)
  if hours > 0 {
    return String(format: localized("photoQuick.hoursMinutes", defaultValue: "%1$@h %2$@m"), locale: widgetLocale(), String(describing: hours), String(describing: minutes))
  }
  if total < 60 {
    return String(format: localized("photoQuick.seconds", defaultValue: "%1$@s"), locale: widgetLocale(), String(describing: total))
  }
  return String(format: localized("photoQuick.minutes", defaultValue: "%1$@m"), locale: widgetLocale(), String(describing: minutes))
}

/// Photos are pre-cropped 160 px squares written by the app, so they load as-is.
private func photoQuickImage(fileName: String?) -> UIImage? {
  guard let fileName, !fileName.isEmpty,
        let url = AppGroupStore().lockScreenImageURL(fileName: fileName)
  else { return nil }
  return UIImage(contentsOfFile: url.path)
}
