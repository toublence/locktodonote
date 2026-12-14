import SwiftUI
import LockTodoNoteShared

/// Runs an engine action from inside the app, then makes the app and the Lock
/// Screen agree: the completion queue is folded into the card file and the
/// dashboard (and so the Live Activity) is republished.
@MainActor
enum PhotoQuickActionRunner {
    @discardableResult
    static func run(
        _ action: (PhotoQuickActionEngine) -> PhotoQuickActionEngine.Outcome,
        environment: AppEnvironment
    ) -> PhotoQuickActionEngine.Outcome {
        let outcome = action(PhotoQuickActionEngine(store: environment.appGroup))
        var todoId: String?
        switch outcome {
        case .completed(let id): todoId = id
        case .timerStopped(_, let id): todoId = id
        default: break
        }
        if let todoId,
           let cardID = todoId.split(separator: ":", maxSplits: 1).first,
           let identifier = AppleReminderMirror.reminderID(from: String(cardID)) {
            try? AppleRemindersClient.setCompleted(identifier: identifier, isCompleted: true, store: environment.appGroup)
        }
        if outcome.changedState {
            environment.cardStore.load()
            environment.dashboard.publish()
            let store = environment.appGroup
            Task { await PhotoQuickReminderScheduler.reschedule(store: store) }
            let actionName: String
            let modeName: String
            switch outcome {
            case .completed:
                actionName = "tap"
                modeName = "instant"
            case .timerStarted:
                actionName = "timer_start"
                modeName = "timer"
            case .timerPaused:
                actionName = "timer_pause"
                modeName = "timer"
            case .timerResumed:
                actionName = "timer_resume"
                modeName = "timer"
            case .timerStopped:
                actionName = "timer_stop"
                modeName = "timer"
            case .undone:
                actionName = "undo"
                modeName = "undo"
            default:
                actionName = "other"
                modeName = "other"
            }
            environment.analytics.photoQuickActionUsed(action: actionName, mode: modeName, source: "app")
        }
        return outcome
    }

    static func message(for outcome: PhotoQuickActionEngine.Outcome, config: PhotoQuickActionConfig) -> String? {
        switch outcome {
        case .timerBusy(let id):
            let name = config.button(id: id)?.title ?? ""
            return bilingualString(
                korean: "'\(name)' 타이머가 실행 중이에요. 먼저 종료해 주세요.",
                english: "The '\(name)' timer is running. Stop it first."
            )
        case .failed:
            return bilingualString(korean: "저장하지 못했어요. 다시 시도해 주세요.", english: "Couldn't save. Please try again.")
        default:
            return nil
        }
    }
}

/// Edits the photo buttons as one draft; nothing reaches the Lock Screen until Save.
struct PhotoQuickActionsSettingsView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var cardStore: CardStore
    @EnvironmentObject private var dashboard: DashboardCoordinator
    @EnvironmentObject private var settingsStore: LockScreenSettingsStore
    @EnvironmentObject private var purchases: PurchaseService
    @EnvironmentObject private var ads: AdService
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss

    @State private var draft = PhotoQuickActionConfig()
    @State private var saved = PhotoQuickActionConfig()
    @State private var editingButton: PhotoQuickActionButton?
    /// Photos picked during this session; removed again if the edit is cancelled.
    @State private var sessionPhotos: Set<String> = []
    @State private var timer: PhotoQuickTimerState?
    @State private var records: [PhotoQuickRecord] = []
    @State private var message: String?
    @State private var didLoad = false
    @State private var editMode: EditMode = .inactive
    @State private var usesAnchorDate = false
    @State private var paywallRequest: PaywallRequest?
    @State private var screenToken = UUID()

    private var quickStore: PhotoQuickActionStore { PhotoQuickActionStore(store: environment.appGroup) }
    private var hasPro: Bool { purchases.canUsePhotoQuickActionsPro }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    PhotoQuickActionsPreview(state: previewState, appGroup: environment.appGroup)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .frame(height: 152)
                        .background(Color.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .listRowInsets(EdgeInsets(top: 8, leading: 8, bottom: 8, trailing: 8))
                        .listRowBackground(Color.clear)
                } header: {
                    Text(bilingualString(korean: "잠금화면 미리보기", english: "Lock Screen preview"))
                } footer: {
                    Text(PhotoQuickActionsCopy.templateDescription)
                }

                Section {
                    if hasPro {
                        TextField(
                            bilingualString(korean: "예: 민지", english: "e.g. Mia"),
                            text: Binding(get: { draft.title ?? "" }, set: { draft.title = String($0.prefix(20)) })
                        )
                        .accessibilityIdentifier("photoQuick.title")
                        Toggle(bilingualString(korean: "날짜부터 며칠째인지 표시 (D+)", english: "Show days since a date (D+)"),
                               isOn: Binding(get: { usesAnchorDate }, set: { on in
                                   usesAnchorDate = on
                                   draft.anchorDate = on ? (draft.anchorDate ?? Calendar.current.startOfDay(for: Date())) : nil
                               }))
                        if usesAnchorDate {
                            DatePicker(
                                bilingualString(korean: "기준 날짜", english: "Start date"),
                                selection: Binding(get: { draft.anchorDate ?? Date() }, set: { draft.anchorDate = $0 }),
                                displayedComponents: .date
                            )
                        }
                    } else {
                        Button {
                            paywallRequest = PaywallRequest(source: "photo_quick_action_header")
                        } label: {
                            HStack {
                                Label(
                                    appString(localized: "photoQuick.proHeaderRow", defaultValue: "Custom name & D+ day counter"),
                                    systemImage: "lock.fill"
                                )
                                .foregroundStyle(palette.textPrimary)
                                Spacer()
                                Text(appString(localized: "template.pro", defaultValue: "Pro"))
                                    .font(.caption2.weight(.bold))
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3)
                                    .background(palette.accentSoft, in: Capsule())
                                    .foregroundStyle(palette.accent)
                            }
                        }
                        .accessibilityIdentifier("photoQuick.header.proGate")
                    }
                } header: {
                    Text(bilingualString(korean: "잠금화면 맨 윗줄", english: "Top line on the Lock Screen"))
                } footer: {
                    Text(bilingualString(
                        korean: "예: 이름에 '민지', 기준 날짜에 생일을 넣으면 '민지 D+288'처럼 보여요. 비워 두면 '오늘 N번 기록'이 보여요.",
                        english: "e.g. name 'Mia' and her birthday shows 'Mia D+288'. Leave empty to show today's count."
                    ))
                }

                if let timer {
                    Section(bilingualString(korean: "실행 중인 타이머", english: "Running timer")) {
                        PhotoQuickTimerControlRow(timer: timer, title: draft.button(id: timer.buttonId)?.title ?? timer.title ?? "") { action in
                            perform(action)
                        }
                    }
                }

                Section {
                    ForEach(Array(draft.buttons.enumerated()), id: \.element.id) { index, button in
                        let lockedForFree = !hasPro && index >= PhotoQuickActionResolver.freeMaxButtons
                        Button {
                            if lockedForFree {
                                paywallRequest = PaywallRequest(source: "photo_quick_action_limit")
                            } else {
                                editingButton = button
                            }
                        } label: {
                            HStack(spacing: 8) {
                                PhotoQuickButtonRow(button: button, appGroup: environment.appGroup, palette: palette)
                                    .opacity(lockedForFree ? 0.65 : 1)
                                if lockedForFree {
                                    Text(appString(localized: "template.pro", defaultValue: "Pro"))
                                        .font(.caption2.weight(.bold))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(palette.accentSoft, in: Capsule())
                                        .foregroundStyle(palette.accent)
                                }
                            }
                        }
                        .buttonStyle(.plain)
                    }
                    .onMove { draft.buttons.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { deleteButtons(at: $0) }

                    if draft.buttons.count < PhotoQuickActionConfig.maxButtons {
                        let needsProForAdd = !hasPro && draft.buttons.count >= PhotoQuickActionResolver.freeMaxButtons
                        Button {
                            if needsProForAdd {
                                paywallRequest = PaywallRequest(source: "photo_quick_action_limit")
                                return
                            }
                            let index = draft.buttons.count
                            editingButton = PhotoQuickActionButton(
                                title: "",
                                symbolName: PhotoQuickActionButton.defaultSymbols[index % PhotoQuickActionButton.defaultSymbols.count]
                            )
                        } label: {
                            HStack {
                                Label(
                                    bilingualString(korean: "사진 버튼 추가", english: "Add photo button"),
                                    systemImage: needsProForAdd ? "lock.fill" : "plus.circle.fill"
                                )
                                if needsProForAdd {
                                    Spacer()
                                    Text(appString(localized: "template.pro", defaultValue: "Pro"))
                                        .font(.caption2.weight(.bold))
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(palette.accentSoft, in: Capsule())
                                        .foregroundStyle(palette.accent)
                                }
                            }
                        }
                        .accessibilityIdentifier("photoQuick.addButton")
                    }

                    if !hasPro && purchases.canWatchRewardedAd(for: .photoQuickActions) {
                        let passState = purchases.templatePassState(for: .photoQuickActions)
                        Button {
                            ads.requestRewardedAd(
                                for: .photoQuickActions,
                                entryPoint: "photo_quick_settings",
                                screenToken: screenToken
                            )
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "play.rectangle.fill")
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
                                Spacer(minLength: 0)
                            }
                        }
                        .accessibilityIdentifier("photoQuick.settings.watchRewardedAd")
                    }
                } header: {
                    HStack {
                        Text(bilingualString(
                            korean: "사진 버튼 (\(draft.buttons.count)/\(PhotoQuickActionConfig.maxButtons))",
                            english: "Photo buttons (\(draft.buttons.count)/\(PhotoQuickActionConfig.maxButtons))"
                        ))
                        Spacer()
                        if !draft.buttons.isEmpty {
                            Button(editMode.isEditing
                                ? appString(localized: "common.done", defaultValue: "Done")
                                : bilingualString(korean: "순서·삭제", english: "Reorder")) {
                                withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                            }
                            .font(.caption.weight(.semibold))
                            .textCase(nil)
                        }
                    }
                } footer: {
                    Text(hasPro
                         ? bilingualString(
                            korean: "버튼을 눌러 사진·이름·할 일·동작을 한 번에 편집하세요. '순서·삭제'로 순서를 바꾸거나 삭제할 수 있어요.",
                            english: "Tap a button to edit its photo, name, todo and action together. Use Reorder to move or delete buttons."
                         )
                         : appString(
                            localized: "photoQuick.freeFooter",
                            defaultValue: "Free includes 1 Lock Screen photo button. Add up to 4 buttons, timer mode, daily goals, and reminders with Pro or a 24h Ad Pass."
                         ))
                }

                Section {
                    NavigationLink {
                        PhotoQuickRecordsView()
                    } label: {
                        Label(bilingualString(korean: "시간 기록", english: "Time records"), systemImage: "clock.arrow.circlepath")
                    }
                } footer: {
                    Text(bilingualString(
                        korean: "잠금화면 버튼은 iOS 17 이상에서 앱을 열지 않고 동작해요. 기기가 잠겨 있으면 iOS가 잠금 해제를 요구할 수 있어요. Live Activity는 iOS가 약 8시간 후 종료할 수 있지만 완료와 기록은 그대로 남아요.",
                        english: "Lock Screen buttons work without opening the app on iOS 17 or later. iOS may ask you to unlock first. iOS can end the Live Activity after about 8 hours, but completions and records are kept."
                    ))
                }
            }
            .environment(\.editMode, $editMode)
            .navigationTitle(PhotoQuickActionsCopy.templateName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(appString(localized: "common.cancel", defaultValue: "Cancel")) { cancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(appString(localized: "common.save", defaultValue: "Save")) { save() }
                        .fontWeight(.semibold)
                        .accessibilityIdentifier("photoQuick.save")
                }
            }
            .sheet(item: $editingButton) { button in
                PhotoQuickButtonEditor(
                    button: button,
                    isNew: draft.button(id: button.id) == nil,
                    onPhotoCreated: { sessionPhotos.insert($0) },
                    onDone: { updated in
                        if let index = draft.buttons.firstIndex(where: { $0.id == updated.id }) {
                            draft.buttons[index] = updated
                        } else if draft.buttons.count < PhotoQuickActionConfig.maxButtons {
                            draft.buttons.append(updated)
                        }
                        editingButton = nil
                    }
                )
                .environment(\.palette, palette)
            }
            .sheet(item: $paywallRequest) { request in
                PaywallView(source: request.source)
                    .environment(\.palette, palette)
            }
            .alert(message ?? "", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button(appString(localized: "common.ok", defaultValue: "OK")) { message = nil }
            }
            .onAppear {
                ads.setPhotoQuickActionActive(true)
                load()
                if !hasPro && purchases.canWatchRewardedAd(for: .photoQuickActions) {
                    ads.preloadRewardedAdIfNeeded(screenToken: screenToken)
                }
            }
            .onDisappear {
                ads.setPhotoQuickActionActive(false)
                ads.screenDidDisappear(screenToken: screenToken)
            }
        }
        .overlay {
            if paywallRequest == nil {
                RewardedAdOverlayView(screenToken: screenToken)
            }
        }
        .interactiveDismissDisabled(draft != saved)
    }

    private var previewState: PhotoQuickActionsActivityState {
        PhotoQuickActionResolver.activityState(
            config: draft,
            cards: cardStore.cards,
            pending: environment.appGroup.pendingCompletedTodos(),
            timer: timer,
            records: records,
            now: Date(),
            hasProFeatures: hasPro
        )
    }

    private func load() {
        guard !didLoad else { return }
        didLoad = true
        saved = quickStore.loadConfig()
        draft = saved
        usesAnchorDate = saved.anchorDate != nil
        refreshRuntimeState()
    }

    /// Deleting is final right away: it is saved at once and survives Cancel,
    /// so a deleted button never comes back. Other edits still wait for Save.
    private func deleteButtons(at offsets: IndexSet) {
        let removed = offsets.map { draft.buttons[$0] }
        let removedIDs = Set(removed.map(\.id))
        draft.buttons.remove(atOffsets: offsets)
        saved.buttons.removeAll { removedIDs.contains($0.id) }
        quickStore.saveConfig(saved)
        if let running = timer, removedIDs.contains(running.buttonId) {
            quickStore.clearTimer()
        }
        let photoStore = PhotoQuickActionImageStore(store: environment.appGroup)
        Set(removed.compactMap(\.photoFileName))
            .subtracting(draft.photoFileNames)
            .subtracting(saved.photoFileNames)
            .forEach { photoStore.remove(fileName: $0) }
        sessionPhotos.subtract(removed.compactMap(\.photoFileName))
        refreshRuntimeState()
        dashboard.publish()
        let appGroup = environment.appGroup
        Task { await PhotoQuickReminderScheduler.reschedule(store: appGroup) }
    }

    private func refreshRuntimeState() {
        timer = quickStore.loadTimer()
        records = quickStore.loadRecords()
    }

    private func perform(_ action: String) {
        guard let sessionId = timer?.sessionId else { return }
        let outcome = PhotoQuickActionRunner.run({ engine in
            switch action {
            case "pause": engine.pauseTimer(sessionId: sessionId)
            case "resume": engine.resumeTimer(sessionId: sessionId)
            default: engine.stopTimer(sessionId: sessionId)
            }
        }, environment: environment)
        message = PhotoQuickActionRunner.message(for: outcome, config: draft)
        refreshRuntimeState()
    }

    private func save() {
        let photoStore = PhotoQuickActionImageStore(store: environment.appGroup)
        // Photo buttons only record; clear links left by earlier versions.
        for index in draft.buttons.indices {
            draft.buttons[index].linkedCardId = nil
            draft.buttons[index].linkedItemId = nil
            draft.buttons[index].linkedSeriesId = nil
            draft.buttons[index].linkedTodoText = nil
        }
        if hasPro {
            let trimmedTitle = draft.title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            draft.title = trimmedTitle.isEmpty ? nil : trimmedTitle
            if !usesAnchorDate { draft.anchorDate = nil }
        } else {
            // Preserve previously saved Pro header values untouched while on Free.
            draft.title = saved.title
            draft.anchorDate = saved.anchorDate
        }
        quickStore.saveConfig(draft)
        let appGroup = environment.appGroup
        Task { await PhotoQuickReminderScheduler.reschedule(store: appGroup) }
        // Remove photos no longer used by any saved button.
        let kept = draft.photoFileNames
        saved.photoFileNames.union(sessionPhotos).subtracting(kept).forEach { photoStore.remove(fileName: $0) }
        saved = draft
        sessionPhotos = []
        environment.analytics.photoQuickActionsSaved(buttonCount: draft.buttons.count,
            timerCount: draft.buttons.filter { $0.mode == .timerRecord }.count)
        dashboard.publish()
        dismiss()
    }

    private func cancel() {
        let photoStore = PhotoQuickActionImageStore(store: environment.appGroup)
        sessionPhotos.subtracting(saved.photoFileNames).forEach { photoStore.remove(fileName: $0) }
        dismiss()
    }
}

private struct PhotoQuickButtonRow: View {
    let button: PhotoQuickActionButton
    let appGroup: AppGroupStore
    let palette: AppPalette

    var body: some View {
        HStack(spacing: 12) {
            PhotoQuickAvatarView(
                fileName: button.photoFileName, symbolName: button.symbolName, size: 44,
                appGroup: appGroup, background: palette.surfaceSoft, foreground: palette.textPrimary
            )
            VStack(alignment: .leading, spacing: 2) {
                Text(button.title.isEmpty ? bilingualString(korean: "이름 없음", english: "Untitled") : button.title)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(palette.textPrimary)
                HStack(spacing: 6) {
                    Label(
                        button.mode == .timerRecord ? PhotoQuickActionsCopy.timerModeName : PhotoQuickActionsCopy.instantModeName,
                        systemImage: button.mode == .timerRecord ? "timer" : "hand.tap"
                    )
                }
                .font(.caption)
                .foregroundStyle(palette.textSecondary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.textTertiary)
        }
        .contentShape(Rectangle())
    }
}

struct PhotoQuickTimerControlRow: View {
    let timer: PhotoQuickTimerState
    let title: String
    let onAction: (String) -> Void

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold)).lineLimit(1)
                Group {
                    if let segment = timer.segmentStartedAt {
                        Text(segment.addingTimeInterval(-timer.accumulated), style: .timer)
                    } else {
                        Text(PhotoQuickFormat.clock(timer.accumulated))
                            .foregroundStyle(.orange)
                    }
                }
                .font(.title3.weight(.semibold))
                .monospacedDigit()
            }
            Spacer(minLength: 0)
            Button {
                onAction(timer.isPaused ? "resume" : "pause")
            } label: {
                Image(systemName: timer.isPaused ? "play.fill" : "pause.fill")
                    .frame(width: 44, height: 44)
                    .background(Color.orange, in: Circle())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(timer.isPaused
                ? bilingualString(korean: "재개", english: "Resume")
                : bilingualString(korean: "일시정지", english: "Pause"))
            Button {
                onAction("stop")
            } label: {
                Image(systemName: "stop.fill")
                    .frame(width: 44, height: 44)
                    .background(Color.red, in: Circle())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(bilingualString(korean: "종료", english: "Stop"))
        }
    }
}

/// The record screen: every saved timer session and check, newest day first.
struct PhotoQuickRecordsView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var dashboard: DashboardCoordinator
    @State private var records: [PhotoQuickRecord] = []

    var body: some View {
        List {
            if records.isEmpty {
                Text(bilingualString(korean: "아직 기록이 없어요.", english: "No records yet."))
                    .foregroundStyle(.secondary)
            }
            ForEach(days, id: \.self) { day in
                let items = records.filter { $0.dateKey == day }.sorted { $0.startedAt > $1.startedAt }
                let total = items.reduce(0) { $0 + $1.duration }
                Section {
                    ForEach(items) { record in
                        HStack(spacing: 10) {
                            Image(systemName: record.kind == .timer ? "timer" : "checkmark.circle.fill")
                                .foregroundStyle(record.kind == .timer ? Color.orange : Color.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(record.title).font(.body.weight(.semibold))
                                Text(timeRange(record)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if record.kind == .timer {
                                Text(PhotoQuickFormat.duration(record.duration))
                                    .font(.subheadline.weight(.semibold))
                                    .monospacedDigit()
                            }
                        }
                    }
                    .onDelete { offsets in
                        let store = PhotoQuickActionStore(store: environment.appGroup)
                        offsets.map { items[$0].id }.forEach { store.deleteRecord(id: $0) }
                        reload()
                        dashboard.publish()
                        let appGroup = environment.appGroup
                        Task { await PhotoQuickReminderScheduler.reschedule(store: appGroup) }
                    }
                } header: {
                    HStack {
                        Text(dayTitle(day))
                        Spacer()
                        if total > 0 { Text(PhotoQuickFormat.duration(total)) }
                    }
                }
            }
        }
        .navigationTitle(bilingualString(korean: "시간 기록", english: "Time records"))
        .onAppear(perform: reload)
    }

    private var days: [String] {
        Array(Set(records.map(\.dateKey))).sorted(by: >)
    }

    private func reload() {
        records = PhotoQuickActionStore(store: environment.appGroup).loadRecords()
    }

    private func dayTitle(_ key: String) -> String {
        guard let date = FlutterDate.date(fromKey: key) else { return key }
        return appDateString(date, dateStyle: .medium)
    }

    private func timeRange(_ record: PhotoQuickRecord) -> String {
        let start = appDateString(record.startedAt, dateStyle: .none, timeStyle: .short)
        guard record.kind == .timer else { return start }
        return "\(start) – \(appDateString(record.endedAt, dateStyle: .none, timeStyle: .short))"
    }
}
