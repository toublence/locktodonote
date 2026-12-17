import Foundation
import SwiftUI
import UIKit
import LockTodoNoteShared

/// App-side rendering of the same snapshot sent to ActivityKit. Callers may
/// inject clearly marked preview-only content without writing it to storage.
struct DashboardPreviewCard: View {
    let snapshot: DashboardSnapshot
    var height: CGFloat = 152
    var previewImageData: Data? = nil
    var onRoutinePreviewTap: ((String) -> Void)? = nil

    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var purchases: PurchaseService

    var body: some View {
        Group {
            switch LockScreenTemplate(fromStored: snapshot.lockScreenLayout) {
            case .calendarItems:
                split(leadingRatio: 0.34) {
                    PreviewCalendar(snapshot: snapshot)
                } trailing: {
                    PreviewItems(snapshot: snapshot, mode: selectedMode)
                }
            case .memoTodo:
                split(leadingRatio: 0.5) {
                    PreviewItems(snapshot: snapshot, mode: .memo)
                } trailing: {
                    PreviewItems(snapshot: snapshot, mode: .todo)
                }
            case .dateMemo, .dateTodo:
                split(leadingRatio: 0.3) {
                    PreviewDate(snapshot: snapshot)
                } trailing: {
                    PreviewItems(snapshot: snapshot, mode: selectedMode)
                }
            case .imageMemo, .imageTodo:
                split(leadingRatio: 0.36) {
                    PreviewImage(fileName: snapshot.imageFileName, previewImageData: previewImageData)
                } trailing: {
                    PreviewItems(snapshot: snapshot, mode: selectedMode)
                }
            case .ddayMemo:
                split(leadingRatio: 0.34) {
                    PreviewDday(snapshot: snapshot)
                } trailing: {
                    PreviewItems(snapshot: snapshot, mode: .memo, usesDdayMemo: true)
                }
            case .photoQuickActions:
                PhotoQuickActionsPreview(
                    state: PhotoQuickActionStore(store: environment.appGroup)
                        .activityState(hasProFeatures: purchases.canUsePhotoQuickActionsPro)
                )
            case .weeklyRoutine:
                WeeklyRoutineBoard(state: DashboardActivityState(snapshot: snapshot)) { item, row in
                    if let onRoutinePreviewTap {
                        Button { onRoutinePreviewTap(item.id) } label: { row }
                            .buttonStyle(.plain)
                    } else {
                        row
                    }
                }
            case .focusProgress:
                split(leadingRatio: 0.36) {
                    PreviewFocusRing(snapshot: snapshot)
                } trailing: {
                    PreviewItems(snapshot: snapshot, mode: .todo)
                }
            case .dailyMantra:
                split(leadingRatio: 0.45) {
                    PreviewDailyMantra(snapshot: snapshot)
                } trailing: {
                    PreviewItems(snapshot: snapshot, mode: .todo)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .frame(height: height, alignment: .topLeading)
        .background(Color.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.white.opacity(0.12), lineWidth: 1)
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(
            appString(localized: "preview.lockScreen", defaultValue: "Current Lock Screen preview")
        )
    }

    private var selectedMode: PreviewContentMode {
        if snapshot.selectedContentSection == "memo", snapshot.showMemosOnLockScreen {
            return .memo
        }
        return snapshot.showTodosOnLockScreen ? .todo : .memo
    }

    private func split<Leading: View, Trailing: View>(
        leadingRatio: CGFloat,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        let leadingView = leading()
        let trailingView = trailing()
        return GeometryReader { proxy in
            let spacing: CGFloat = 10
            let available = proxy.size.width - spacing * 2 - 1
            HStack(alignment: .top, spacing: spacing) {
                leadingView
                    .frame(width: available * leadingRatio, alignment: .topLeading)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
                Divider().overlay(Color.white.opacity(0.18))
                trailingView
                    .frame(width: available * (1 - leadingRatio), alignment: .topLeading)
                    .frame(maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }
}

private enum PreviewContentMode: Equatable {
    case todo
    case memo
}

private struct PreviewFocusRing: View {
    let snapshot: DashboardSnapshot
    @Environment(\.palette) private var palette

    private var total: Int {
        let count = max(snapshot.totalCount, snapshot.todoItems.count)
        return count == 0 ? 3 : count
    }

    private var done: Int {
        if snapshot.totalCount == 0 && snapshot.todoItems.isEmpty {
            return 2
        }
        return min(max(snapshot.doneCount, snapshot.todoItems.filter(\.isDone).count), total)
    }

    private var remaining: Int { max(total - done, 0) }
    private var allDone: Bool { total > 0 && done >= total }

    private var progress: Double {
        guard total > 0 else { return 0 }
        return min(max(Double(done) / Double(total), 0), 1)
    }

    private var percent: Int {
        Int((progress * 100).rounded())
    }

    private var ringGradient: LinearGradient {
        allDone
            ? LinearGradient(colors: [Color.mint, Color.green], startPoint: .topLeading, endPoint: .bottomTrailing)
            : LinearGradient(colors: [palette.accent, palette.accent.opacity(0.65)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var body: some View {
        VStack(spacing: 7) {
            ZStack {
                Circle()
                    .fill(Color.white.opacity(0.05))
                Circle()
                    .stroke(Color.white.opacity(0.14), lineWidth: 8)
                Circle()
                    .trim(from: 0, to: progress)
                    .stroke(ringGradient, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 1) {
                    Text("\(percent)%")
                        .font(.system(size: 17, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .monospacedDigit()
                    Text("\(done)/\(total)")
                        .font(.system(size: 10, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.68))
                        .monospacedDigit()
                }
            }
            .frame(width: 74, height: 74)

            Text(
                allDone
                    ? bilingualString(korean: "✓ 오늘 완료", english: "✓ All done")
                    : bilingualString(korean: "\(remaining)개 남음", english: "\(remaining) left")
            )
            .font(.system(size: 10, weight: .bold, design: .rounded))
            .foregroundStyle(allDone ? Color.green : .white.opacity(0.75))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                (allDone ? Color.green.opacity(0.18) : Color.white.opacity(0.10)),
                in: Capsule()
            )
            .lineLimit(1)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}

private struct PreviewDailyMantra: View {
    let snapshot: DashboardSnapshot
    @Environment(\.palette) private var palette

    private var mantraText: String {
        let candidates = [snapshot.memoText, snapshot.memoItems.first?.bodyPreview, snapshot.memoItems.first?.title]
        for candidate in candidates {
            if let text = candidate?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return text
            }
        }
        return bilingualString(
            korean: "오늘의 작은 실천이 내일을 만든다.",
            english: "Small daily steps build extraordinary results."
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "quote.opening")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(palette.accent)
                Text(bilingualString(korean: "오늘의 다짐", english: "DAILY MANTRA"))
                    .font(.system(size: 9, weight: .heavy, design: .rounded))
                    .tracking(0.6)
                    .foregroundStyle(.white.opacity(0.62))
            }

            HStack(alignment: .top, spacing: 8) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(palette.accent)
                    .frame(width: 3)
                Text(mantraText)
                    .font(.system(size: 13.5, weight: .semibold, design: .serif))
                    .foregroundStyle(.white.opacity(0.95))
                    .lineSpacing(2.5)
                    .lineLimit(4)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct PreviewCalendar: View {
    let snapshot: DashboardSnapshot

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 1), count: 7)

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(monthTitle)
                .font(.caption.bold())
                .lineLimit(1)
            LazyVGrid(columns: columns, spacing: 1) {
                ForEach(weekdaySymbols, id: \.self) { symbol in
                    Text(symbol)
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity)
                }
                ForEach(snapshot.calendarDays) { day in
                    ZStack(alignment: .bottom) {
                        Text("\(day.day)")
                            .font(.system(size: 8.5, weight: day.isSelected ? .bold : .medium))
                            .foregroundStyle(day.isCurrentMonth ? Color.white : Color.white.opacity(0.35))
                            .frame(maxWidth: .infinity, minHeight: 13)
                            .background(
                                day.isSelected ? Color(red: 0.56, green: 0.67, blue: 1) : .clear,
                                in: Capsule()
                            )
                        Circle()
                            .fill(day.hasItems ? Color.white.opacity(0.8) : .clear)
                            .frame(width: 2, height: 2)
                    }
                    .frame(height: 14)
                }
            }
        }
    }

    private var monthTitle: String {
        guard let date = snapshot.selectedDate else { return snapshot.calendarTitle ?? "" }
        return date.formatted(.dateTime.month(.wide).locale(appLocale()))
    }

    private var weekdaySymbols: [String] {
        let formatter = DateFormatter()
        formatter.locale = appLocale()
        let symbols = formatter.veryShortStandaloneWeekdaySymbols ?? []
        guard symbols.count == 7 else { return [] }
        return symbols
    }
}

private struct PreviewItems: View {
    let snapshot: DashboardSnapshot
    let mode: PreviewContentMode
    var usesDdayMemo = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: mode == .todo ? "checklist" : "square.and.pencil")
                .font(.caption.bold())
                .foregroundStyle(.secondary)

            if snapshot.privacyMode == PrivacyMode.hidden.rawValue {
                privacySummary(
                    appString(localized: "privacy.hidden", defaultValue: "Hidden"),
                    systemImage: "lock.fill"
                )
            } else if snapshot.privacyMode == PrivacyMode.countOnly.rawValue {
                privacySummary(
                    usesDdayMemo ? title : (mode == .todo
                        ? "\(max(snapshot.totalCount - snapshot.doneCount, 0))"
                        : "\(snapshot.memoCount)"),
                    systemImage: "number"
                )
            } else if snapshot.privacyMode == PrivacyMode.titleOnly.rawValue {
                privacySummary(
                    usesDdayMemo ? (snapshot.ddayTitle ?? title) : (
                        mode == .memo && snapshot.memoTitle?.isEmpty == false
                            ? snapshot.memoTitle! : title),
                    systemImage: mode == .todo ? "checklist" : "note.text"
                )
            } else if mode == .todo {
                if snapshot.todoItems.isEmpty {
                    emptyText(appString(localized: "home.noTodos", defaultValue: "No todos yet"))
                } else {
                    ForEach(snapshot.todoItems.prefix(5)) { item in
                        HStack(spacing: 5) {
                            Image(systemName: item.isDone ? "checkmark.circle.fill" : "circle")
                                .font(.caption)
                            Text(item.text)
                                .font(.caption)
                                .lineLimit(1)
                                .strikethrough(item.isDone)
                        }
                    }
                }
            } else if usesDdayMemo {
                if let memo = snapshot.ddayMemo, !memo.isEmpty {
                    Text(memo).font(.caption).lineLimit(4)
                } else {
                    emptyText(appString(localized: "home.noMemos", defaultValue: "No memos yet"))
                }
            } else if snapshot.memoItems.isEmpty {
                emptyText(appString(localized: "home.noMemos", defaultValue: "No memos yet"))
            } else {
                ForEach(snapshot.memoItems.prefix(4)) { memo in
                    HStack(spacing: 5) {
                        Image(systemName: "note.text").font(.caption2)
                        Text(memo.title)
                            .font(.caption)
                            .lineLimit(1)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var title: String {
        mode == .todo
            ? appString(localized: "home.todos", defaultValue: "Todos")
            : appString(localized: "home.memos", defaultValue: "Memos")
    }

    private func emptyText(_ value: String) -> some View {
        Text(value)
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(2)
    }

    private func privacySummary(_ value: String, systemImage: String) -> some View {
        Label(value, systemImage: systemImage)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .lineLimit(2)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}

private struct PreviewDate: View {
    let snapshot: DashboardSnapshot

    var body: some View {
        VStack(spacing: 2) {
            Text(
                snapshot.selectedDate?.formatted(
                    .dateTime.month(.abbreviated).locale(appLocale())
                ) ?? ""
            )
                .font(.caption.bold())
                .foregroundStyle(.secondary)
            Text(dayText)
                .font(.system(size: 38, weight: .heavy, design: .rounded))
            Text(
                snapshot.selectedDate?.formatted(
                    .dateTime.weekday(.abbreviated).locale(appLocale())
                ) ?? ""
            )
                .font(.caption.bold())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private var dayText: String {
        guard let date = snapshot.selectedDate else { return "•" }
        return "\(Calendar.current.component(.day, from: date))"
    }
}

private struct PreviewImage: View {
    let fileName: String?
    let previewImageData: Data?

    @EnvironmentObject private var environment: AppEnvironment

    var body: some View {
        GeometryReader { proxy in
            Group {
                if let image = previewImageData.flatMap(UIImage.init(data:))
                    ?? LockScreenImageStore(store: environment.appGroup).image(fileName: fileName) {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                } else {
                    Image(systemName: "photo")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .background(Color.white.opacity(0.1))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .clipped()
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

private struct PreviewDday: View {
    let snapshot: DashboardSnapshot

    var body: some View {
        VStack(spacing: 5) {
            Text("D-DAY")
                .font(.caption2.bold())
                .foregroundStyle(.secondary)
            Text(snapshot.ddayText?.isEmpty == false ? snapshot.ddayText! : "D-Day")
                .font(.system(size: 28, weight: .heavy, design: .rounded))
                .minimumScaleFactor(0.65)
                .lineLimit(1)
            if let title = snapshot.ddayTitle, !title.isEmpty {
                Text(title)
                    .font(.caption2.bold())
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
    }
}
