#if os(iOS)
import SwiftUI

/// The app and the Live Activity use the same seven-day grid. The host supplies
/// the interaction so preview taps never invoke a real completion intent.
public struct WeeklyRoutineBoard<Row: View>: View {
    let state: DashboardActivityState
    let row: (GlanceTodoState, WeeklyRoutineRow) -> Row

    public init(state: DashboardActivityState, @ViewBuilder row: @escaping (GlanceTodoState, WeeklyRoutineRow) -> Row) {
        self.state = state
        self.row = row
    }

    private var korean: Bool { (state.localeCode ?? Locale.current.identifier).hasPrefix("ko") }
    private var end: Date { FlutterDate.parse(state.selectedDate) ?? Date(timeIntervalSince1970: state.updatedAt) }
    private var visible: Bool { state.showTodosOnLockScreen && state.privacyMode == PrivacyMode.full.rawValue }

    public var body: some View {
        VStack(spacing: 5) {
            HStack(spacing: 4) {
                Image(systemName: "calendar.badge.checkmark").foregroundStyle(.mint)
                Text(korean ? "7일 루틴" : "7-day routines")
                    .lineLimit(1).minimumScaleFactor(0.75)
                Spacer(minLength: 0)
                ForEach(0..<7, id: \.self) { index in
                    let date = Calendar.current.date(byAdding: .day, value: index - 6, to: end) ?? end
                    Text(String(Calendar.current.component(.day, from: date)))
                        .foregroundStyle(index == 6 ? Color.mint : Color.white.opacity(0.7))
                        .frame(width: 17)
                }
            }
            .font(.system(size: 11, weight: .bold, design: .rounded))
            .padding(.horizontal, 6)
            if !visible || state.todoItems.isEmpty {
                Text(!visible ? (korean ? "할 일 표시가 꺼져 있어요" : "Tasks are hidden")
                     : state.totalCount > 0 && state.doneCount == state.totalCount
                     ? (korean ? "모든 루틴 완료!" : "All routines complete!")
                     : (korean ? "반복 할 일을 추가해 보세요" : "Add a repeating task to get started"))
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ForEach(state.todoItems.prefix(3)) { item in
                    row(item, WeeklyRoutineRow(item: item))
                }
            }
        }
        .foregroundStyle(.white)
    }
}

public struct WeeklyRoutineRow: View {
    let item: GlanceTodoState

    public var body: some View {
        HStack(spacing: 4) {
            Image(systemName: item.isDone ? "checkmark.square.fill" : "square")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(item.isDone ? Color.mint : Color.white.opacity(0.8))
            Text(item.text)
                .font(.system(size: 13, weight: .semibold))
                .lineLimit(1)
            Spacer(minLength: 0)
            ForEach(0..<7, id: \.self) { index in
                let done = index == 6 ? item.isDone : ((item.routineHistory ?? 0) & (1 << index)) != 0
                RoundedRectangle(cornerRadius: 5)
                    .fill(done ? Color.mint : Color.white.opacity(0.12))
                    .overlay {
                        if done {
                            Image(systemName: "checkmark").font(.system(size: 9, weight: .heavy)).foregroundStyle(.black)
                        } else if index == 6 {
                            RoundedRectangle(cornerRadius: 5).strokeBorder(Color.mint, lineWidth: 1)
                        }
                    }
                    .frame(width: 17, height: 17)
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, 6)
        .frame(maxWidth: .infinity, minHeight: 24, maxHeight: 32)
        .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 9))
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(item.isDone ? .isSelected : [])
        .accessibilityValue(Text("\((item.routineHistory ?? 0).nonzeroBitCount + (item.isDone ? 1 : 0))/7"))
    }
}
#endif
