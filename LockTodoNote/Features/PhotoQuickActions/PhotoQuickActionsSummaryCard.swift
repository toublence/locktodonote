import SwiftUI
import LockTodoNoteShared

/// Takes the place of the todo|memo capture area while the Photo template is
/// selected. The photos work here too — the same actions as on the Lock Screen,
/// which also covers iOS 16 where Live Activity buttons can only open the app.
struct PhotoQuickActionsSummaryCard: View {
    let onEdit: () -> Void

    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var cardStore: CardStore
    @EnvironmentObject private var dashboard: DashboardCoordinator
    @EnvironmentObject private var purchases: PurchaseService
    @EnvironmentObject private var ads: AdService
    @Environment(\.palette) private var palette
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @State private var message: String?
    /// Bumped after each action so the state below is re-read.
    @State private var revision = 0
    @State private var screenToken = UUID()

    private var isRegular: Bool { horizontalSizeClass == .regular }
    private var avatarSize: CGFloat { isRegular ? 84 : 64 }
    /// Matches the height the capture area occupied, so the page keeps its shape.
    private var minHeight: CGFloat { isRegular ? 520 : 420 }

    var body: some View {
        let store = PhotoQuickActionStore(store: environment.appGroup)
        let config = store.loadConfig()
        let timer = store.loadTimer()
        let records = store.loadRecords()
        let hasPro = purchases.canUsePhotoQuickActionsPro
        let state = PhotoQuickActionResolver.activityState(
            config: config, cards: cardStore.cards, pending: environment.appGroup.pendingCompletedTodos(),
            timer: timer, records: records, now: Date(), hasProFeatures: hasPro
        )
        let pausedExtraCount = hasPro ? 0 : max(0, config.buttons.count - PhotoQuickActionResolver.freeMaxButtons)
        VStack(alignment: .leading, spacing: 16) {
            header(doneCount: state.doneCount, hasButtons: !config.buttons.isEmpty)

            if pausedExtraCount > 0 {
                Button {
                    environment.requestPaywall(source: "photo_quick_action_limit")
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "lock.fill")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.accent)
                        Text(String(
                            format: appString(
                                localized: "photoQuick.preservedExtraButtons",
                                defaultValue: "%d additional saved button(s) are preserved. Unlock with Pro or Ad Pass."
                            ),
                            pausedExtraCount
                        ))
                        .font(.caption)
                        .foregroundStyle(palette.textSecondary)
                        .multilineTextAlignment(.leading)
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(palette.textTertiary)
                    }
                    .padding(10)
                    .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            if let recordId = state.undoRecordId, timer == nil {
                Button {
                    run { $0.undo(recordId: recordId) }
                } label: {
                    Label(
                        String(format: appString(localized: "photoQuick.undoNamed", defaultValue: "Undo '%1$@'"), locale: appLocale(), String(describing: state.undoTitle ?? "")),
                        systemImage: "arrow.uturn.backward"
                    )
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .tint(palette.textSecondary)
                .accessibilityIdentifier("photoQuick.undo")
            }

            // Always four slots: slot 1 is free; slots 2-4 invite Pro or 24h Ad Pass.
            HStack(alignment: .top, spacing: 8) {
                ForEach(state.buttons) { button in
                    buttonCell(
                        button,
                        isRunning: timer?.buttonId == button.id,
                        lastRecordId: records
                            .filter { $0.buttonId == button.id && $0.dateKey == FlutterDate.dateKey(Date()) }
                            .max { $0.endedAt < $1.endedAt }?.id
                    )
                }
                ForEach(state.buttons.count..<PhotoQuickActionConfig.maxButtons, id: \.self) { slotIndex in
                    addCell(requiresPro: !hasPro && slotIndex >= PhotoQuickActionResolver.freeMaxButtons)
                }
            }
            .padding(.vertical, 14)
            .padding(.horizontal, 8)
            .background(palette.surfaceSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            if !hasPro && purchases.canWatchRewardedAd(for: .photoQuickActions) {
                let passState = purchases.templatePassState(for: .photoQuickActions)
                Button {
                    ads.requestRewardedAd(
                        for: .photoQuickActions,
                        entryPoint: "photo_quick_summary",
                        screenToken: screenToken
                    )
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "play.rectangle.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(passState.wasEverGranted
                                ? AdPassTimeFormatter.watchTemplateRenewCTA
                                : AdPassTimeFormatter.watchTemplateCTA)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(palette.accent)
                            Text(appString(
                                localized: "adPass.templateOnlyCaption",
                                defaultValue: "Unlocks this template only · No auto-billing"
                            ))
                            .font(.caption2)
                            .foregroundStyle(palette.textSecondary)
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(palette.accent.opacity(0.75))
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(palette.accent.opacity(0.35), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("photoQuick.watchRewardedAd")
            }

            if let timer {
                PhotoQuickTimerControlRow(
                    timer: timer,
                    title: config.button(id: timer.buttonId)?.title ?? timer.title ?? ""
                ) { action in
                    run { engine in
                        switch action {
                        case "pause": engine.pauseTimer(sessionId: timer.sessionId)
                        case "resume": engine.resumeTimer(sessionId: timer.sessionId)
                        default: engine.stopTimer(sessionId: timer.sessionId)
                        }
                    }
                }
                .padding(12)
                .background(palette.surfaceSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            }

            todayLog(records: records, config: config)
        }
        .frame(maxWidth: .infinity, minHeight: minHeight, alignment: .top)
        .id(revision)
        .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
            Button(appString(localized: "common.ok", defaultValue: "OK")) { message = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            revision += 1
        }
        .onAppear {
            if !hasPro && purchases.canWatchRewardedAd(for: .photoQuickActions) {
                ads.preloadRewardedAdIfNeeded()
            }
        }
        .onDisappear {
            ads.screenDidDisappear(screenToken: screenToken)
        }
    }

    private func header(doneCount: Int, hasButtons: Bool) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Label(PhotoQuickActionsCopy.templateName, systemImage: "person.crop.circle.badge.checkmark")
                    .font(.headline)
                    .foregroundStyle(palette.textPrimary)
                Text(hasButtons
                    ? appString(localized: "photoQuick.tapHint", defaultValue: "Tap to log · long-press to undo")
                    : appString(localized: "photoQuick.emptyHint", defaultValue: "Turn things you do often into photo buttons"))
                    .font(.subheadline)
                    .foregroundStyle(palette.textSecondary)
            }
            Spacer()
            Button(appString(localized: "photoQuick.edit", defaultValue: "Edit"), action: onEdit)
                .buttonStyle(.bordered)
                .accessibilityIdentifier("photoQuick.edit")
        }
    }

    private func buttonCell(_ button: PhotoQuickButtonActivityState, isRunning: Bool, lastRecordId: String?) -> some View {
        Button {
            run { $0.tap(buttonId: button.id) }
        } label: {
            VStack(spacing: 6) {
                PhotoQuickAvatarView(
                    fileName: button.photoFileName, symbolName: button.symbolName, size: avatarSize,
                    appGroup: environment.appGroup, background: palette.surface, foreground: palette.textPrimary
                )
                .overlay(Circle().stroke(isRunning || button.goalReached ? Color.green : palette.border,
                                         lineWidth: isRunning ? 3 : (button.goalReached ? 2 : 1)))
                .overlay(alignment: .topTrailing) { PhotoQuickCountBadge(button: button) }
                Text(button.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                PhotoQuickDetailText(button: button)
                    .font(.caption)
                    .foregroundStyle(palette.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        // Long-press: undo this button's own latest record, even if another
        // button was tapped after it.
        .contextMenu {
            if let lastRecordId {
                Button(role: .destructive) {
                    run { $0.undo(recordId: lastRecordId) }
                } label: {
                    Label(
                        String(format: appString(localized: "photoQuick.undoLastNamed", defaultValue: "Undo last '%1$@'"), locale: appLocale(), String(describing: button.title)),
                        systemImage: "arrow.uturn.backward"
                    )
                }
            } else {
                Text(appString(localized: "photoQuick.nothingToday", defaultValue: "Nothing logged today"))
            }
        }
        .accessibilityLabel(button.title)
        .accessibilityValue(PhotoQuickActionsCopy.detail(button))
        .accessibilityHint(button.isTimer
            ? appString(localized: "photoQuick.startsTimer", defaultValue: "Starts the timer")
            : appString(localized: "photoQuick.logsNow", defaultValue: "Logs it now"))
    }

    private func addCell(requiresPro: Bool) -> some View {
        Button {
            if requiresPro {
                environment.requestPaywall(source: "photo_quick_action_limit")
            } else {
                onEdit()
            }
        } label: {
            VStack(spacing: 6) {
                Circle()
                    .strokeBorder(palette.border, style: StrokeStyle(lineWidth: 1.5, dash: [5, 4]))
                    .frame(width: avatarSize, height: avatarSize)
                    .overlay(
                        Image(systemName: requiresPro ? "lock.fill" : "plus")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(requiresPro ? palette.accent : palette.textTertiary)
                    )
                Text(requiresPro
                     ? appString(localized: "template.pro", defaultValue: "Pro")
                     : appString(localized: "photoQuick.add", defaultValue: "Add"))
                    .font(.subheadline)
                    .foregroundStyle(requiresPro ? palette.accent : palette.textTertiary)
                Text(" ").font(.caption)
            }
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(appString(localized: "photoQuick.addButton", defaultValue: "Add photo button"))
    }

    /// Today's taps and timer sessions as a timeline, newest first.
    @ViewBuilder
    private func todayLog(records: [PhotoQuickRecord], config: PhotoQuickActionConfig) -> some View {
        let todayKey = FlutterDate.dateKey(Date())
        let today = records.filter { $0.dateKey == todayKey }.sorted { $0.endedAt > $1.endedAt }
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(PhotoQuickActionsCopy.loggedToday(today.count))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.textPrimary)
                Spacer()
                if !today.isEmpty {
                    Text(appString(localized: "photoQuick.deleteHint", defaultValue: "Long-press to delete"))
                        .font(.caption)
                        .foregroundStyle(palette.textTertiary)
                }
            }
            .padding(.bottom, 10)
            if today.isEmpty {
                Text(appString(localized: "photoQuick.emptyLog", defaultValue: "Nothing yet.\nTap a photo here or on the Lock Screen and it shows up here in order."))
                .font(.subheadline)
                .foregroundStyle(palette.textTertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ForEach(Array(today.prefix(30).enumerated()), id: \.element.id) { index, record in
                    timelineRow(record, button: config.button(id: record.buttonId), isLast: index == min(today.count, 30) - 1)
                        .contextMenu {
                            Button(role: .destructive) {
                                PhotoQuickActionStore(store: environment.appGroup).deleteRecord(id: record.id)
                                revision += 1
                                dashboard.publish()
                                let appGroup = environment.appGroup
                                Task { await PhotoQuickReminderScheduler.reschedule(store: appGroup) }
                            } label: {
                                Label(appString(localized: "photoQuick.deleteEntry", defaultValue: "Delete this entry"), systemImage: "trash")
                            }
                        }
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(palette.surfaceSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func timelineRow(_ record: PhotoQuickRecord, button: PhotoQuickActionButton?, isLast: Bool) -> some View {
        HStack(alignment: .top, spacing: 10) {
            VStack(alignment: .trailing, spacing: 0) {
                Text(appDateString(record.kind == .timer ? record.startedAt : record.endedAt, dateStyle: .none, timeStyle: .short))
                    .font(.caption.weight(.medium))
                    .monospacedDigit()
                    .foregroundStyle(palette.textSecondary)
                if record.kind == .timer {
                    Text("– " + appDateString(record.endedAt, dateStyle: .none, timeStyle: .short))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(palette.textTertiary)
                }
            }
            .frame(width: isRegular ? 84 : 70, alignment: .trailing)
            VStack(spacing: 0) {
                Circle()
                    .fill(record.kind == .timer ? Color.orange : Color.green)
                    .frame(width: 9, height: 9)
                    .padding(.top, 4)
                if !isLast {
                    Rectangle().fill(palette.border).frame(width: 1.5).frame(maxHeight: .infinity)
                }
            }
            HStack(spacing: 8) {
                PhotoQuickAvatarView(
                    fileName: button?.photoFileName, symbolName: button?.symbolName ?? "checkmark",
                    size: 26, appGroup: environment.appGroup,
                    background: palette.surface, foreground: palette.textPrimary
                )
                Text(record.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                if record.kind == .timer {
                    Text(PhotoQuickFormat.duration(record.duration))
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.15), in: Capsule())
                        .foregroundStyle(Color.orange)
                }
                Spacer(minLength: 0)
            }
            .padding(.bottom, 14)
        }
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
    }

    private func run(_ action: (PhotoQuickActionEngine) -> PhotoQuickActionEngine.Outcome) {
        let outcome = PhotoQuickActionRunner.run(action, environment: environment)
        message = PhotoQuickActionRunner.message(for: outcome, config: PhotoQuickActionStore(store: environment.appGroup).loadConfig())
        revision += 1
        // Hide the undo button again once its moment has passed, here and on the Lock Screen.
        if case .completed = outcome { hideUndoLater() }
        if case .timerStopped = outcome { hideUndoLater() }
    }

    private func hideUndoLater() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64((PhotoQuickActionResolver.undoWindow + 0.3) * 1_000_000_000))
            revision += 1
            dashboard.publish()
        }
    }
}
