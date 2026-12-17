import PhotosUI
import SwiftUI
import LockTodoNoteShared

/// The home tab: what is on the Lock Screen right now, and the fastest path to
/// changing it. Capture stays one tap away, as it was in the Flutter build.
struct LockScreenTabView: View {
    @EnvironmentObject private var cardStore: CardStore
    @EnvironmentObject private var settingsStore: LockScreenSettingsStore
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var liveActivity: LiveActivityService
    @EnvironmentObject private var dashboard: DashboardCoordinator
    @EnvironmentObject private var analytics: AnalyticsService
    @EnvironmentObject private var purchases: PurchaseService
    @EnvironmentObject private var ads: AdService
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL

    @State private var editingCard: Card?
    @State private var showsWidgetGuide = false
    @State private var editingTodo: TodoEntry?
    @State private var deletingTodo: TodoEntry?
    @State private var isEditingDday = false
    @State private var showsPhotoQuickSettings = false
    @State private var photoItem: PhotosPickerItem?
    @State private var photoSelectionTemplate: LockScreenTemplate?
    @State private var errorMessage: String?
    @State private var captureMode: QuickAddMode = .todo
    @State private var captureText = ""
    @State private var selectsCapturedMemo: Bool?
    @State private var hasInitializedCaptureMode = false
    @State private var captureRecurrence: TodoRecurrence = .none
    @AppStorage(SmartRepeatPreferences.ruleKey) private var captureRepeatData = Data()
    @AppStorage(SmartRepeatPreferences.enabledKey) private var smartCaptureEnabled = true
    @State private var hasManualCaptureRecurrence = false
    @State private var captureConfirmation: String?
    @State private var infoTemplate: LockScreenTemplate?
    @State private var pendingInfoPaywallDraft: ProPreviewDraft?
    @State private var screenToken = UUID()
    @State private var showsCompletedTodos = false
    @State private var isTipDismissed = false
    @FocusState private var isCaptureFocused: Bool

    private var today: Date { dashboard.today }
    private var template: LockScreenTemplate { settingsStore.settings.template }

    var body: some View {
        ScrollViewReader { scroll in
        ScrollView {
            VStack(alignment: .leading, spacing: horizontalSizeClass == .regular ? 24 : 16) {
                ProTrialBanner()
                if shouldShowQuickAddTip {
                    quickAddTipBanner
                }
                templateSection
                // The photo template replaces the todo|memo capture area with its
                // own buttons; every other template keeps the capture area.
                if template == .photoQuickActions {
                    photoQuickActionsSection
                } else {
                    quickCapture
                }
                if environment.widgetConfigurationKnown && !environment.isLockScreenWidgetInstalled {
                    Button {
                        showsWidgetGuide = true
                    } label: {
                        Label(
                            bilingualString(korean: "잠금화면에 위젯 추가하기", english: "Add a Lock Screen widget"),
                            systemImage: "lock.iphone"
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .buttonStyle(.bordered)
                }
                if environment.showProSuggestion && !environment.showReminderSuggestion {
                    proSuggestion
                }
            }
            .padding(.horizontal, horizontalSizeClass == .regular ? 36 : 20)
            .padding(.bottom, horizontalSizeClass == .regular ? 36 : 20)
            .frame(maxWidth: horizontalSizeClass == .regular ? 1040 : 720)
            .frame(maxWidth: .infinity)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
            guard isCaptureFocused else { return }
            withAnimation { scroll.scrollTo("capture.input", anchor: .bottom) }
        }
        .onDisappear { analytics.captureEnded(source: "inline", result: "interrupted") }
        .accessibilityIdentifier("home.scroll")
        .scrollDismissesKeyboard(.interactively)
        .background(palette.background)
        .sheet(isPresented: $showsWidgetGuide) {
            NavigationStack {
                DisplayContinuityView()
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button(appString(localized: "common.done", defaultValue: "Done")) { showsWidgetGuide = false }
                        }
                    }
            }
            .environment(\.palette, palette)
        }
        .sheet(item: $editingCard) { card in
            MemoEditorSheet(card: card)
                .environment(\.palette, palette)
        }
        .modifier(TodoDeletionModifier(entry: $deletingTodo))
        .sheet(item: $editingTodo) { entry in
            TodoEditorSheet(entry: entry)
                .environment(\.palette, palette)
        }
        .sheet(isPresented: $isEditingDday) {
            DdayEditorSheet()
                .environment(\.palette, palette)
        }
        .sheet(isPresented: $showsPhotoQuickSettings) {
            PhotoQuickActionsSettingsView()
                .environment(\.palette, palette)
        }
        .sheet(item: $infoTemplate, onDismiss: {
            if let draft = pendingInfoPaywallDraft {
                pendingInfoPaywallDraft = nil
                environment.requestPaywall(
                    source: "lock_screen_template",
                    preview: draft
                )
            }
        }) { template in
            ProTemplateInfoSheet(template: template) { draft in
                pendingInfoPaywallDraft = draft
                infoTemplate = nil
            }
            .environment(\.palette, palette)
        }
        .onChange(of: template) { selected in
            if selected == .weeklyRoutine { setCaptureMode(.todo) }
        }
        .onChange(of: photoItem) { item in
            guard let item else { return }
            ads.setPhotoPickerActive(true)
            Task { await loadPhoto(item) }
        }
        .onChange(of: isCaptureFocused) { focused in
            ads.setCaptureOrEditorActive(focused || editingTodo != nil || editingCard != nil || isEditingDday)
            if focused {
                ads.preloadInterstitialForHighIntentIfNeeded()
            }
        }
        .onChange(of: editingTodo != nil) { _ in
            ads.setCaptureOrEditorActive(isCaptureFocused || editingTodo != nil || editingCard != nil || isEditingDday)
        }
        .onChange(of: editingCard != nil) { _ in
            ads.setCaptureOrEditorActive(isCaptureFocused || editingTodo != nil || editingCard != nil || isEditingDday)
        }
        .onChange(of: isEditingDday) { _ in
            ads.setCaptureOrEditorActive(isCaptureFocused || editingTodo != nil || editingCard != nil || isEditingDday)
        }
        .onDisappear {
            ads.screenDidDisappear(screenToken: screenToken)
        }
        .onAppear {
            guard !hasInitializedCaptureMode else { return }
            captureMode = template == .weeklyRoutine || settingsStore.settings.selectedContentSection == .todo ? .todo : .memo
            hasInitializedCaptureMode = true
        }
        .alert(
            errorMessage ?? "",
            isPresented: Binding(
                get: { errorMessage != nil },
                set: { if !$0 { errorMessage = nil } }
            )
        ) {
            Button(appString(localized: "common.ok", defaultValue: "OK")) { errorMessage = nil }
        }
        }
    }

    private var shouldShowQuickAddTip: Bool {
        guard !isTipDismissed else { return false }
        let store = environment.appGroup
        guard !store.isQuickAddTipDismissed else { return false }
        guard !store.isQuickAddEducationCompleted, store.shortcutUsageCount() == 0 else { return false }
        guard store.daysSinceInstall <= 3 else { return false }
        guard store.quickAddTipImpressions < 3 else { return false }
        return true
    }

    private var quickAddTipBanner: some View {
        HStack(spacing: 12) {
            Image(systemName: "lightbulb.fill")
                .font(.headline)
                .foregroundStyle(.yellow)

            Button {
                analytics.quickAddTipTapped()
                if let url = URL(string: "shortcuts://") {
                    openURL(url)
                }
            } label: {
                HStack(spacing: 4) {
                    Text(
                        appString(
                            localized: "home.quickAddTip.title",
                            defaultValue: "Add todos directly from Lock Screen — Set up Shortcuts"
                        )
                    )
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)

                    Image(systemName: "chevron.right")
                        .font(.caption2.bold())
                        .foregroundStyle(palette.textSecondary)
                }
            }
            .buttonStyle(.plain)

            Spacer(minLength: 0)

            Button {
                withAnimation {
                    isTipDismissed = true
                    environment.appGroup.isQuickAddTipDismissed = true
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.bold())
                    .foregroundStyle(palette.textSecondary)
                    .padding(6)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(appString(localized: "common.close", defaultValue: "Close"))
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(palette.border, lineWidth: 1)
        )
        .onAppear {
            let today = FlutterDate.dateKey(Date())
            if environment.appGroup.quickAddTipLastShownDate != today {
                environment.appGroup.quickAddTipLastShownDate = today
                environment.appGroup.quickAddTipImpressions += 1
                analytics.quickAddTipSeen()
            }
        }
    }

    private var proSuggestion: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(bilingualString(korean: "원하는 잠금화면을 만들어보세요", english: "Make this Lock Screen yours"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text(appString(
                        localized: "home.proSuggestion.detail",
                        defaultValue: "Unlock all Lock Screen templates, up to 4 photo buttons, smart switching, or try Pro for 24h by watching an ad."
                    ))
                    .font(.caption)
                    .foregroundStyle(palette.textSecondary)
                }
                Spacer(minLength: 4)
                Button {
                    environment.dismissProSuggestion()
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(palette.textSecondary)
                        .padding(6)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(appString(localized: "common.close", defaultValue: "Close"))
            }

            HStack(spacing: 8) {
                Button(bilingualString(korean: "Pro 기능 보기", english: "Explore Pro")) {
                    environment.showProSuggestion = false
                    environment.requestPaywall(source: "first_lock_screen_success")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(16)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(palette.border, lineWidth: 1)
        )
    }

    private var templateSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            LiveActivityStatusRow(
                state: liveActivity.state,
                hasStartedBefore: environment.appGroup.defaults?.bool(
                    forKey: FlutterPreferenceKeys.liveActivityStarted
                ) ?? false,
                onStart: { await startLiveActivity() },
                onUpdate: { await dashboard.updateLiveActivity() }
            )

            Divider()

            templateControl
            templateStatusLine

            DashboardPreviewCard(snapshot: dashboard.currentSnapshot(), onRoutinePreviewTap: toggleRoutine)
                .onAppear {
                    let snapshot = dashboard.currentSnapshot()
                    analytics.lockscreenPreviewSeen(
                        templateId: snapshot.lockScreenLayout,
                        todoCount: snapshot.todoItems.count
                    )
                }

            if template.usesImage {
                ImageSlotCard(
                    fileName: settingsStore.settings.activeImageFileName,
                    photoItem: $photoItem
                )
            }

            if template.usesDday {
                DdaySummaryCard(
                    title: settingsStore.settings.ddayTitle,
                    targetDate: settingsStore.settings.ddayTargetDate,
                    text: dashboard.composer.ddayText(settingsStore.settings.ddayTargetDate)
                ) {
                    isEditingDday = true
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(palette.border, lineWidth: 1)
        )
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private func toggleRoutine(_ id: String) {
        for card in cardStore.cards where card.type == .checklist {
            guard let item = card.checklistItems.first(where: {
                $0.hasRecurrence && "\(card.id):\($0.id)" == id
            }) else { continue }
            if !cardStore.setItemDone(cardId: card.id, itemId: item.id, isDone: !item.isDone) {
                reportSaveFailure(operation: "update_todo")
            }
            return
        }
    }

    private var templateControl: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 56), spacing: 6)], spacing: 6) {
            ForEach(LockScreenTemplate.userFacingCases, id: \.self) { option in
                compactTemplateButton(option)
            }
        }
    }

    private var templateStatusLine: some View {
        TimelineView(.periodic(from: .now, by: AdPassTimeFormatter.tickInterval)) { context in
            let currentStatus = TemplateAccessStatus.resolve(
                for: template,
                purchases: purchases,
                at: context.date
            )
            HStack(spacing: 6) {
                Text(template.displayName)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(palette.textSecondary)
                Text("·")
                    .font(.caption2)
                    .foregroundStyle(palette.textTertiary)
                Text(currentStatus.badgeText)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(currentStatus.isAccentHighlighted ? palette.accent : palette.textSecondary)
                Spacer(minLength: 0)
            }
            .accessibilityIdentifier("template.currentStatus")
        }
    }

    @ViewBuilder
    private func compactTemplateButton(_ option: LockScreenTemplate) -> some View {
        let isSelected = template.matchesUserFacingTemplate(option)
        let isLocked = isTemplateLocked(option)

        if option == .imageTodo, !isLocked {
            PhotosPicker(selection: $photoItem, matching: .images) {
                CompactTemplateLabel(
                    option: option,
                    isSelected: isSelected,
                    isLocked: false
                )
            }
            .buttonStyle(.plain)
            .simultaneousGesture(TapGesture().onEnded {
                ads.setPhotoPickerActive(true)
                photoSelectionTemplate = option.resolvedTemplate(
                    for: captureMode == .memo ? .memo : .todo
                )
                selectTemplate(option)
            })
            .accessibilityLabel(option.displayName)
            .accessibilityIdentifier("template.\(option.rawValue)")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        } else {
            Button {
                selectTemplate(option)
            } label: {
                CompactTemplateLabel(
                    option: option,
                    isSelected: isSelected,
                    isLocked: isLocked
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(option.displayName)
            .accessibilityHint(
                isLocked
                    ? appString(localized: "template.lockedHint", defaultValue: "Requires Pro")
                    : ""
            )
            .accessibilityIdentifier("template.\(option.rawValue)")
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
        }
    }

    private func isTemplateLocked(_ template: LockScreenTemplate) -> Bool {
        let resolved = template.resolvedTemplate(for: settingsStore.settings.selectedContentSection)
        guard let feature = resolved.proFeature else { return false }
        return !purchases.canUse(feature)
    }

    private func selectTemplate(_ template: LockScreenTemplate) {
        guard !isTemplateLocked(template) else {
            analytics.proTemplateTapped(template.rawValue)
            if purchases.canWatchRewardedAd(for: template) {
                ads.preloadRewardedAdIfNeeded()
            }
            infoTemplate = template.resolvedTemplate(for: captureMode == .memo ? .memo : .todo)
            return
        }

        let previousTemplate = settingsStore.settings.template
        let section: ShortcutInsertPriority = captureMode == .memo ? .memo : .todo
        let resolved = template.resolvedTemplate(for: section)
        settingsStore.settings.selectedContentSection = section
        settingsStore.settings.template = resolved
        if !resolved.supportsTodoAndMemo {
            setCaptureMode(resolved.isTodoOnly ? .todo : .memo)
        }
        analytics.templateChanged(resolved.rawValue)
        dashboard.publish()
        var openedModal = false
        if resolved.usesDday {
            isEditingDday = true
            openedModal = true
        }
        if resolved == .photoQuickActions,
           PhotoQuickActionStore(store: environment.appGroup).loadConfig().buttons.isEmpty {
            showsPhotoQuickSettings = true
            openedModal = true
        }
        if previousTemplate != resolved && !openedModal && template != .imageTodo {
            ads.recordNaturalActionAndPresentInterstitialIfReady(trigger: .templateApplied)
        }
    }

    /// Same outer card as the capture area, so the swap keeps the page layout.
    private var photoQuickActionsSection: some View {
        PhotoQuickActionsSummaryCard { showsPhotoQuickSettings = true }
            .padding(16)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(palette.border, lineWidth: 1)
            )
    }

    private var quickCapture: some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker(
                appString(localized: "capture.type", defaultValue: "Capture type"),
                selection: captureModeBinding
            ) {
                Label(appString(localized: "home.todos", defaultValue: "Todo"), systemImage: "checklist")
                    .tag(QuickAddMode.todo)
                Label(appString(localized: "home.memos", defaultValue: "Memo"), systemImage: "square.and.pencil")
                    .tag(QuickAddMode.memo)
            }
            .pickerStyle(.segmented)

            VStack(alignment: .leading, spacing: 0) {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        captureItems
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                }

                Spacer(minLength: 20)

                HStack(alignment: .bottom, spacing: 10) {
                    TextField(
                        appString(localized: "capture.prompt", defaultValue: "What would you like to add?"),
                        text: $captureText,
                        axis: .vertical
                    )
                    .lineLimit(2...6)
                    .frame(
                        minHeight: horizontalSizeClass == .regular ? 82 : 64,
                        alignment: .topLeading
                    )
                    .focused($isCaptureFocused)
                    .textFieldStyle(.plain)
                    .accessibilityIdentifier("today.quickCapture")

                    Button(action: saveCapture) {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 15, weight: .bold))
                            .frame(width: 44, height: 44)
                            .background(palette.accent, in: Circle())
                            .foregroundStyle(palette.onPrimary)
                    }
                    .buttonStyle(.plain)
                    .disabled(trimmedCaptureText.isEmpty)
                    .opacity(trimmedCaptureText.isEmpty ? 0.45 : 1)
                    .accessibilityLabel(appString(localized: "common.save", defaultValue: "Save"))
                    .accessibilityIdentifier("today.quickCapture.save")
                }
                .padding(14)
                .background(
                    palette.surface,
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(palette.border, lineWidth: 1)
                )
                .padding(12)
                .id("capture.input")
            }
            .frame(
                height: isCaptureFocused ? 220 : (horizontalSizeClass == .regular ? 360 : 300),
                alignment: .topLeading
            )
            .background(palette.surfaceSoft, in: RoundedRectangle(cornerRadius: 14, style: .continuous))

            if let captureConfirmation {
                Label(captureConfirmation, systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(palette.success)
                    .transition(.opacity)
            }

            if captureMode == .memo {
                Toggle(appString(localized: "memo.showOnLockScreen", defaultValue: "Show on Lock Screen"), isOn: Binding(
                    get: { selectsCapturedMemo ?? environment.newMemoReplacesDisplayedMemo },
                    set: { selectsCapturedMemo = $0 }
                ))
                .font(.caption)
                .disabled(environment.newMemoIsExcludedByRule)
                .accessibilityIdentifier("today.memo.showOnLockScreen")
                Text(environment.newMemoIsExcludedByRule
                    ? bilingualString(korean: "현재 구성에는 선택한 메모만 표시돼요. 새 메모는 기록으로 저장됩니다.", english: "This layout shows selected notes only. The new note will be saved without changing that selection.")
                    : bilingualString(korean: "작성 유형만 바뀝니다. 표시 유형을 바꾸려면 위 템플릿을 선택하세요.", english: "This changes what you write. To change what is displayed, select a template above."))
                    .font(.caption).foregroundStyle(palette.textSecondary)
            }

            if captureMode == .todo {
                if template == .weeklyRoutine {
                    Text(bilingualString(
                        korean: "반복을 설정한 할 일이 7일 루틴에 최대 3개까지 표시돼요.",
                        english: "Set a task to repeat to show it in 7-Day Routines. Up to three appear."
                    ))
                    .font(.caption)
                    .foregroundStyle(palette.textSecondary)
                }
                SmartQuickAddPreview(todos: smartCaptureTodos, isEnabled: $smartCaptureEnabled, showsToggle: false)
                if captureAdvancedRepeat == nil {
                    HStack(spacing: 10) {
                        Text(
                            appString(localized: "quickAdd.repeat", defaultValue: "Show this todo")
                        )
                        .font(.caption)
                        .foregroundStyle(palette.textSecondary)
                        Spacer(minLength: 0)
                        Picker("", selection: Binding(
                            get: { smartCaptureTodos.first?.recurrence ?? captureRecurrence },
                            set: { captureRecurrence = $0; hasManualCaptureRecurrence = true }
                        )) {
                            ForEach(TodoRecurrence.allCases, id: \.self) { option in
                                Text(option.displayName).tag(option)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                    }
                }
            }

        }
        .padding(16)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(palette.border, lineWidth: 1)
        )
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button(appString(localized: "common.done", defaultValue: "Done")) {
                    if !trimmedCaptureText.isEmpty { saveCapture() }
                    isCaptureFocused = false
                }
            }
        }
        .onChange(of: isCaptureFocused) { focused in
            guard focused else { return }
            analytics.quickCaptureFocused(type: captureMode.rawValue)
        }
    }

    @ViewBuilder
    private var captureItems: some View {
        if captureMode == .todo {
            if todoItems.isEmpty {
                Text(appString(localized: "home.noTodos", defaultValue: "No todos for today"))
                    .font(.subheadline)
                    .foregroundStyle(palette.textTertiary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 18)
            } else {
                ForEach(inlineTodoItems, id: \.compositeId) { entry in
                    TodoRowView(entry: entry, isRoutine: template == .weeklyRoutine && entry.item.hasRecurrence) { isDone in
                        let saved = cardStore.setItemDone(
                            cardId: entry.card.id,
                            itemId: entry.item.id,
                            isDone: isDone
                        )
                        if saved, isDone {
                            analytics.todoCompleted(
                                taskCount: todoItems.count,
                                remainingCount: todoItems.filter { !$0.item.isDone }.count,
                                templateId: template.rawValue
                            )
                        }
                        if !saved { reportSaveFailure(operation: "complete_todo") }
                    } onEdit: {
                        editingTodo = entry
                    } onDelete: {
                        deletingTodo = entry
                    }
                }

                if !completedTodoItems.isEmpty {
                    DisclosureGroup(isExpanded: $showsCompletedTodos) {
                        ForEach(completedTodoItems, id: \.compositeId) { entry in
                            TodoRowView(entry: entry) { isDone in
                                if !cardStore.setItemDone(
                                    cardId: entry.card.id,
                                    itemId: entry.item.id,
                                    isDone: isDone
                                ) { reportSaveFailure(operation: "update_todo") }
                            } onEdit: {
                                editingTodo = entry
                            } onDelete: {
                                deletingTodo = entry
                            }
                        }
                    } label: {
                        Text(
                            String(
                                format: appString(
                                    localized: "home.completedCount",
                                    defaultValue: "Completed %d"
                                ),
                                completedTodoItems.count
                            )
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.textSecondary)
                    }
                    .padding(.vertical, 8)
                }
            }
        } else if memoCards.isEmpty {
            Text(appString(localized: "home.noMemos", defaultValue: "No memos for today"))
                .font(.subheadline)
                .foregroundStyle(palette.textTertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 18)
        } else {
            ForEach(memoCards) { card in
                MemoRowView(card: card, isPinned: card.isPinned) {
                    editingCard = card
                } onDelete: {
                    if !cardStore.delete(id: card.id) { reportSaveFailure(operation: "delete_memo") }
                }
            }
        }
    }

    private var todoItems: [TodoEntry] {
        cardStore.todoCards(on: today).flatMap { card in
            card.checklistItems.map { TodoEntry(card: card, item: $0) }
        }
    }

    private var inlineTodoItems: [TodoEntry] {
        todoItems.filter { !$0.item.isDone || (template == .weeklyRoutine && $0.item.hasRecurrence) }
    }

    private var completedTodoItems: [TodoEntry] {
        todoItems.filter { $0.item.isDone && !(template == .weeklyRoutine && $0.item.hasRecurrence) }
    }

    private var memoCards: [Card] {
        cardStore.memoCards(on: today)
    }

    private var trimmedCaptureText: String {
        captureText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var captureModeBinding: Binding<QuickAddMode> {
        Binding(
            get: { captureMode },
            set: { setCaptureMode($0) }
        )
    }

    // MARK: - Actions

    private var captureAdvancedRepeat: AdvancedRepeatRule? {
        guard purchases.isPro, !hasManualCaptureRecurrence else { return nil }
        return SmartRepeatPreferences.rule(from: captureRepeatData)
    }

    private var smartCaptureTodos: [SmartTodo] {
        SmartQuickAddParser.parse(
            captureText, defaultDate: today,
            recurrenceOverride: hasManualCaptureRecurrence ? captureRecurrence : nil,
            enabled: smartCaptureEnabled
        )
    }

    private func setCaptureMode(_ mode: QuickAddMode) {
        guard mode != captureMode else { return }
        analytics.captureEnded(source: "inline", result: "type_changed")
        analytics.quickAddTypeSelected(type: mode.rawValue, source: "inline")
        captureMode = mode
        if isCaptureFocused { analytics.captureStarted(type: mode.rawValue, source: "inline") }
        selectsCapturedMemo = nil
    }

    private func saveCapture() {
        guard !trimmedCaptureText.isEmpty else { return }

        switch captureMode {
        case .todo:
            let lines = QuickCaptureService.parseTodoLines(from: trimmedCaptureText)
            guard !lines.isEmpty else { return }
            guard cardStore.addTodos(
                texts: [trimmedCaptureText], to: today, recurrence: captureRecurrence, smartEnabled: smartCaptureEnabled,
                recurrenceOverride: hasManualCaptureRecurrence ? captureRecurrence : nil, advancedRepeat: captureAdvancedRepeat
            ) else {
                reportSaveFailure(operation: "create_todo")
                return
            }
            let allTodos = cardStore.todoCards(on: today).flatMap(\.checklistItems)
            analytics.todoCreated(
                taskCount: allTodos.count,
                remainingCount: allTodos.filter { !$0.isDone }.count,
                hasMemo: !memoCards.isEmpty,
                templateId: template.rawValue,
                source: "inline",
                createdCount: lines.count
            )
            if lines.count > 1 { analytics.multilineTodoImported(count: lines.count) }
            captureConfirmation = String(
                format: appString(localized: "capture.todosAdded", defaultValue: "%d todos added"),
                lines.count
            )
        case .memo:
            let previousSettings = settingsStore.settings
            let hadSelectedMemo = cardStore.pinnedMemo != nil
            let selected = !environment.newMemoIsExcludedByRule && (selectsCapturedMemo ?? environment.newMemoReplacesDisplayedMemo)
            guard cardStore.addMemo(text: trimmedCaptureText, to: today,
                                    pinned: !environment.newMemoIsExcludedByRule &&
                                        (selectsCapturedMemo ?? environment.newMemoReplacesDisplayedMemo)) else {
                reportSaveFailure(operation: "create_memo")
                return
            }
            selectsCapturedMemo = nil
            analytics.memoCreated(source: "inline", templateId: template.rawValue)
            analytics.memoCaptureDisplayed(selected: selected, unchanged: previousSettings == settingsStore.settings,
                ruleRestricted: environment.newMemoIsExcludedByRule, replaced: selected && hadSelectedMemo)
            captureConfirmation = appString(localized: "capture.memoAdded", defaultValue: "Memo added")
        }

        captureText = ""
        ads.recordNaturalActionAndPresentInterstitialIfReady(trigger: .contentSaved)
    }

    private func reportSaveFailure(operation: String) {
        analytics.cardSaveFailed(operation: operation, source: "inline")
        errorMessage = appString(
            localized: "storage.writeFailed",
            defaultValue: "That change could not be saved. Your text is still here; please try again."
        )
    }

    private func startLiveActivity() async {
        // When Live Activities are disabled or unsupported, guide straight to the
        // Lock Screen widget fallback instead of retrying Activity.request.
        guard liveActivity.isSupportedAndEnabled else {
            liveActivity.refreshState()
            analytics.widgetSetupStarted()
            showsWidgetGuide = true
            return
        }
        let wasRunning = liveActivity.state.isRunning
        let requestId = UUID().uuidString
        analytics.liveActivityStartAttempt(
            requestId: requestId,
            source: "app",
            templateId: template.rawValue,
            reason: "user_start"
        )
        do {
            try await dashboard.startLiveActivity()
            let todos = todoItems
            analytics.liveActivityStarted(
                taskCount: todos.count,
                remainingCount: todos.filter { !$0.item.isDone }.count,
                hasMemo: !memoCards.isEmpty,
                templateId: template.rawValue,
                requestId: requestId
            )
            if wasRunning { analytics.liveActivityRestarted() }
            // The first successful Lock Screen card is the moment the app has
            // proven its value — the one place a paywall is earned.
            await environment.offerPaywallAfterFirstLockScreenSuccess()
        } catch let error as LiveActivityService.LiveActivityError {
            if error.requiresWidgetFallback {
                analytics.widgetSetupStarted()
                showsWidgetGuide = true
                return
            }
            if error == .deferredUntilForeground {
                return
            }
            analytics.liveActivityStartFailed(
                reason: error.analyticsReason,
                templateId: template.rawValue,
                requestId: requestId
            )
            errorMessage = error.errorDescription
        } catch {
            analytics.liveActivityStartFailed(
                reason: "unknown",
                templateId: template.rawValue,
                requestId: requestId
            )
            errorMessage = error.localizedDescription
        }
    }

    private func loadPhoto(_ item: PhotosPickerItem) async {
        let targetTemplate = photoSelectionTemplate ?? template
        defer {
            photoItem = nil
            photoSelectionTemplate = nil
            ads.setPhotoPickerActive(false)
        }
        guard let data = try? await item.loadTransferable(type: Data.self) else {
            errorMessage = appString(localized: "image.loadFailed",
                defaultValue: "That photo could not be loaded."
            )
            return
        }
        do {
            let imageStore = LockScreenImageStore(store: environment.appGroup)
            let previous = settingsStore.settings
            let fileName = try imageStore.save(imageData: data, replacing: nil)
            var updated = previous
            switch targetTemplate {
            case .imageTodo: updated.imageTodoFileName = fileName
            default: updated.imageMemoFileName = fileName
            }
            updated.imageFileName = fileName
            settingsStore.settings = updated
            // Memo/todo slots can share the legacy photo. Retire a file only
            // after the new photo is saved and no other slot references it.
            let oldFiles = Set([previous.imageFileName, previous.imageMemoFileName, previous.imageTodoFileName].compactMap { $0 })
            let retained = Set([updated.imageFileName, updated.imageMemoFileName, updated.imageTodoFileName].compactMap { $0 })
            oldFiles.subtracting(retained).forEach { imageStore.remove(fileName: $0) }
            dashboard.publish()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

struct TodoEntry: Identifiable {
    let card: Card
    let item: ChecklistItem

    /// The id the Lock Screen and its intents use.
    var compositeId: String { "\(card.id):\(item.id)" }
    var id: String { compositeId }
}

private struct CompactTemplateLabel: View {
    let option: LockScreenTemplate
    let isSelected: Bool
    let isLocked: Bool

    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: isLocked ? "lock.fill" : option.symbolName)
                .font(.system(size: 15, weight: .semibold))
            Text(option.compactDisplayName)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.55)
        }
        .foregroundStyle(isSelected ? palette.onPrimary : palette.textPrimary)
        .frame(maxWidth: .infinity, minHeight: 58)
        .background(
            isSelected ? palette.accent : palette.surface,
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(isSelected ? palette.accent : palette.border, lineWidth: 1)
        )
        .contentShape(Rectangle())
    }
}

// MARK: - Cards

private struct LiveActivityStatusRow: View {
    let state: LiveActivityService.ActivityState
    let hasStartedBefore: Bool
    let onStart: () async -> Void
    let onUpdate: () async -> Void

    @Environment(\.palette) private var palette
    @State private var isWorking = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { context in
            HStack(spacing: 12) {
                Circle()
                    .fill(tint)
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title(at: context.date))
                        .accessibilityIdentifier("liveActivity.status")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.textPrimary)
                    Text(detail(at: context.date))
                        .font(.caption)
                        .foregroundStyle(palette.textSecondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)

                Button {
                    if needsSettings {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                        return
                    }
                    Task {
                        isWorking = true
                        if state.isRunning {
                            await onUpdate()
                        } else {
                            await onStart()
                        }
                        isWorking = false
                    }
                } label: {
                    if isWorking {
                        ProgressView()
                            .frame(minWidth: 56, minHeight: 20)
                    } else if needsSettings {
                        Text(appString(localized: "common.settings", defaultValue: "Settings"))
                            .font(.caption.weight(.semibold))
                    } else if state.isRunning {
                        Label(
                            appString(localized: "liveActivity.update", defaultValue: "Apply Changes"),
                            systemImage: "arrow.clockwise"
                        )
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(minWidth: 56, minHeight: 20)
                    } else {
                        Text(appString(localized: "liveActivity.startButton", defaultValue: "Start"))
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.75)
                            .frame(minWidth: 56, minHeight: 20)
                    }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .tint(palette.accent)
                .accessibilityIdentifier("liveActivity.action")
                .disabled((isUnsupported && !needsSettings) || isWorking)
            }
        }
    }

    private var needsSettings: Bool {
        state == .unsupported(reason: "disabled")
    }

    private var isUnsupported: Bool {
        if case .unsupported = state { return true }
        return false
    }

    private var tint: Color {
        switch state {
        case .active: palette.success
        case .possiblyExpired, .ended, .missing: palette.warning
        case .notStarted, .dismissed: palette.textTertiary
        case .unsupported: palette.warning
        }
    }

    private func title(at now: Date) -> String {
        switch state {
        case .active(let startedAt):
            remainingSeconds(from: startedAt, at: now) <= 30 * 60
                ? appString(localized: "liveActivity.endingSoon", defaultValue: "Ending soon")
                : appString(localized: "liveActivity.live", defaultValue: "LIVE")
        case .possiblyExpired:
            appString(
                localized: "liveActivity.staleMessage",
                defaultValue: "Lock Screen card updates have stopped"
            )
        case .ended, .missing:
            appString(localized: "liveActivity.ended", defaultValue: "Live Activity ended")
        case .notStarted:
            hasStartedBefore
                ? appString(localized: "liveActivity.ended", defaultValue: "Live Activity ended")
                : appString(localized: "liveActivity.notConfigured", defaultValue: "No Lock Screen card yet")
        case .dismissed:
            appString(localized: "liveActivity.ended", defaultValue: "Live Activity ended")
        case .unsupported(let reason):
            reason == "disabled"
                ? appString(localized: "liveActivity.permissionRequired", defaultValue: "Allow Live Activities in Settings")
                : appString(localized: "liveActivity.unavailable", defaultValue: "Unavailable")
        }
    }

    private func detail(at now: Date) -> String {
        switch state {
        case .active(let startedAt):
            remainingText(from: startedAt, at: now)
        case .possiblyExpired, .ended, .missing:
            appString(localized: "liveActivity.widgetContinues", defaultValue: "Today's card continues in Widget")
        case .notStarted:
            hasStartedBefore
                ? appString(localized: "liveActivity.widgetContinues",
                    defaultValue: "Today's card continues in Widget"
                )
                : appString(localized: "liveActivity.startDetail", defaultValue: "Start to see today without unlocking")
        case .dismissed:
            appString(localized: "liveActivity.startDetail", defaultValue: "Start to see today without unlocking")
        case .unsupported(let reason):
            reason == "disabled"
                ? appString(localized: "liveActivity.disabledDetail",
                    defaultValue: "Turn on Live Activities for LockTodoNote in Settings."
                )
                : appString(localized: "liveActivity.unsupportedDetail",
                    defaultValue: "This device cannot show Live Activities."
                )
        }
    }

    private func remainingSeconds(from startedAt: Date, at now: Date) -> TimeInterval {
        max(0, LiveActivityService.activityDuration - now.timeIntervalSince(startedAt))
    }

    private func remainingText(from startedAt: Date, at now: Date) -> String {
        let remaining = Int(remainingSeconds(from: startedAt, at: now))
        let hours = remaining / 3600
        let minutes = (remaining % 3600) / 60
        if hours > 0 {
            return String(
                format: appString(localized: "liveActivity.hoursMinutesLeft", defaultValue: "%dh %dm left"),
                hours,
                minutes
            )
        }
        return String(
            format: appString(localized: "liveActivity.minutesLeft", defaultValue: "%dm left"),
            minutes
        )
    }
}

private struct TemplateSummaryCard: View {
    let template: LockScreenTemplate
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: template.symbolName)
                .font(.title2)
                .foregroundStyle(palette.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(appString(localized: "home.currentTemplate", defaultValue: "Lock Screen template"))
                    .font(.caption)
                    .foregroundStyle(palette.textTertiary)
                Text(template.displayName)
                    .font(.headline)
                    .foregroundStyle(palette.textPrimary)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote)
                .foregroundStyle(palette.textTertiary)
        }
        .padding(16)
        .background(palette.premiumSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(palette.premiumBorder, lineWidth: 1)
        )
    }
}

private struct ImageSlotCard: View {
    let fileName: String?
    @Binding var photoItem: PhotosPickerItem?

    @EnvironmentObject private var environment: AppEnvironment

    var body: some View {
        let appGroup = environment.appGroup
        PhotosPicker(selection: $photoItem, matching: .images) {
            ImageSlotLabel(fileName: fileName, appGroup: appGroup)
        }
        .buttonStyle(.plain)
    }
}

private struct ImageSlotLabel: View {
    let fileName: String?
    let appGroup: AppGroupStore

    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 14) {
            if let image = LockScreenImageStore(store: appGroup).image(fileName: fileName) {
                Image(uiImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 56, height: 56)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            } else {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(palette.surfaceSoft)
                    .frame(width: 56, height: 56)
                    .overlay {
                        Image(systemName: "photo.badge.plus")
                            .foregroundStyle(palette.textTertiary)
                    }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(appString(localized: "home.image", defaultValue: "Lock Screen photo"))
                    .font(.headline)
                    .foregroundStyle(palette.textPrimary)
                Text(
                    fileName == nil
                        ? appString(localized: "home.imageEmpty", defaultValue: "Choose a photo")
                        : appString(localized: "home.imageChange", defaultValue: "Tap to change")
                )
                .font(.caption)
                .foregroundStyle(palette.textSecondary)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .background(palette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(palette.border, lineWidth: 1)
        )
    }
}

private struct DdaySummaryCard: View {
    let title: String?
    let targetDate: Date?
    let text: String?
    let onTap: () -> Void

    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 14) {
                Text(text ?? "D-Day")
                    .font(.title3.weight(.heavy))
                    .foregroundStyle(palette.accent)
                    .frame(minWidth: 64, alignment: .leading)
                VStack(alignment: .leading, spacing: 2) {
                    Text(
                        title?.isEmpty == false
                            ? title!
                            : appString(localized: "dday.untitled", defaultValue: "Set a D-Day")
                    )
                    .font(.headline)
                    .foregroundStyle(palette.textPrimary)
                    if let targetDate {
                        Text(appDateString(targetDate))
                            .font(.caption)
                            .foregroundStyle(palette.textSecondary)
                    }
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote)
                    .foregroundStyle(palette.textTertiary)
            }
            .padding(16)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .stroke(palette.border, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct TodoRowView: View {
    let entry: TodoEntry
    var isRoutine = false
    let onToggle: (Bool) -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: 12) {
            Button {
                onToggle(!entry.item.isDone)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: isRoutine
                          ? (entry.item.isDone ? "checkmark.square.fill" : "square")
                          : (entry.item.isDone ? "checkmark.circle.fill" : "circle"))
                        .foregroundStyle(entry.item.isDone ? palette.success : palette.textTertiary)
                        .imageScale(.large)
                    Text(entry.item.displayText())
                        .foregroundStyle(entry.item.isDone ? palette.textTertiary : palette.textPrimary)
                        .strikethrough(entry.item.isDone && !isRoutine)
                        .multilineTextAlignment(.leading)
                    Spacer(minLength: 0)
                    if entry.item.hasRecurrence {
                        Image(systemName: "repeat")
                            .font(.caption)
                            .foregroundStyle(palette.textTertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(entry.item.displayText())
            .accessibilityIdentifier("todo.toggle.\(entry.card.id):\(entry.item.id)")

            if AppleReminderMirror.reminderID(from: entry.card.id) != nil {
                Image(systemName: "checklist")
                    .foregroundStyle(palette.textTertiary)
                    .accessibilityLabel("Apple Reminders")
            } else {
                Button(action: onEdit) {
                    Image(systemName: "pencil")
                        .foregroundStyle(palette.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(appString(localized: "common.edit", defaultValue: "Edit"))
                .accessibilityIdentifier("todo.edit.\(entry.card.id):\(entry.item.id)")

                Button(role: .destructive, action: onDelete) {
                    Image(systemName: "trash")
                        .foregroundStyle(palette.textTertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(appString(localized: "common.delete", defaultValue: "Delete"))
                .accessibilityIdentifier("todo.delete.\(entry.card.id):\(entry.item.id)")
            }
        }
        .padding(.vertical, 10)
    }
}

private struct MemoRowView: View {
    let card: Card
    let isPinned: Bool
    let onTap: () -> Void
    let onDelete: () -> Void

    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Button(action: onTap) {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "note.text")
                        .foregroundStyle(palette.textTertiary)
                        .imageScale(.large)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(card.title)
                            .foregroundStyle(palette.textPrimary)
                            .multilineTextAlignment(.leading)
                        if !card.body.isEmpty, card.body != card.title {
                            Text(card.body)
                                .font(.subheadline)
                                .foregroundStyle(palette.textSecondary)
                                .lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    Spacer(minLength: 0)
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.caption)
                            .foregroundStyle(palette.accent)
                            .accessibilityLabel(
                                appString(localized: "home.pinnedMemo", defaultValue: "Shown on Lock Screen")
                            )
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button(role: .destructive, action: onDelete) {
                Image(systemName: "trash")
                    .foregroundStyle(palette.textTertiary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(appString(localized: "common.delete", defaultValue: "Delete"))
        }
        .padding(.vertical, 10)
    }
}

extension LockScreenTemplate {
    static let userFacingCases: [LockScreenTemplate] = [
        .calendarItems,
        // Right after the free default: the template most people will want.
        .photoQuickActions,
        .weeklyRoutine,
        .memoTodo,
        .dateTodo,
        .imageTodo,
        .ddayMemo,
        .focusProgress,
        .dailyMantra,
    ]

    var supportsTodoAndMemo: Bool {
        switch self {
        // Photo Quick Actions keeps the capture box as it was (todo or memo).
        case .calendarItems, .memoTodo, .dateMemo, .dateTodo, .imageMemo, .imageTodo, .photoQuickActions, .dailyMantra: true
        case .ddayMemo, .focusProgress, .weeklyRoutine: false
        }
    }

    func matchesUserFacingTemplate(_ option: LockScreenTemplate) -> Bool {
        switch (self, option) {
        case (.dateMemo, .dateTodo), (.dateTodo, .dateTodo),
             (.imageMemo, .imageTodo), (.imageTodo, .imageTodo): true
        default: self == option
        }
    }

    func resolvedTemplate(for section: ShortcutInsertPriority) -> LockScreenTemplate {
        switch self {
        case .dateMemo, .dateTodo:
            section == .memo ? .dateMemo : .dateTodo
        case .imageMemo, .imageTodo:
            section == .memo ? .imageMemo : .imageTodo
        default:
            self
        }
    }

    var displayName: String {
        switch self {
        case .calendarItems:
            appString(localized: "template.calendarItems", defaultValue: "Calendar + Todo · Memo")
        case .memoTodo: appString(localized: "template.memoTodo", defaultValue: "Memo + Todo")
        case .dateMemo, .dateTodo:
            appString(localized: "template.dateContent", defaultValue: "Date + Todo · Memo")
        case .imageMemo, .imageTodo:
            appString(localized: "template.imageContent", defaultValue: "Image + Todo · Memo")
        case .ddayMemo: appString(localized: "template.ddayMemo", defaultValue: "D-Day + Memo")
        case .photoQuickActions: PhotoQuickActionsCopy.templateName
        case .weeklyRoutine:
            bilingualString(korean: "7일 루틴", english: "7-Day Routines")
        case .focusProgress:
            bilingualString(korean: "집중 진행률 링 + 할 일", english: "Focus Ring + Top Tasks")
        case .dailyMantra:
            bilingualString(korean: "오늘의 한 줄 다짐", english: "Daily Mantra + Goals")
        }
    }

    var symbolName: String {
        switch self {
        case .calendarItems: "calendar"
        case .memoTodo: "rectangle.split.2x1"
        case .dateMemo, .dateTodo: "calendar.day.timeline.left"
        case .imageMemo, .imageTodo: "photo"
        case .ddayMemo: "calendar.badge.clock"
        case .photoQuickActions: "person.crop.circle.badge.checkmark"
        case .weeklyRoutine: "calendar.badge.checkmark"
        case .focusProgress: "target"
        case .dailyMantra: "quote.opening"
        }
    }

    var compactDisplayName: String {
        switch self {
        case .calendarItems:
            appString(localized: "template.short.calendar", defaultValue: "Calendar")
        case .memoTodo:
            appString(localized: "template.short.memoTodo", defaultValue: "Memo+Todo")
        case .dateMemo, .dateTodo:
            appString(localized: "template.short.date", defaultValue: "Date")
        case .imageMemo, .imageTodo:
            appString(localized: "template.short.image", defaultValue: "Image")
        case .ddayMemo:
            appString(localized: "template.short.dday", defaultValue: "D-Day")
        case .photoQuickActions:
            PhotoQuickActionsCopy.shortName
        case .weeklyRoutine:
            bilingualString(korean: "7일 루틴", english: "Routines")
        case .focusProgress:
            bilingualString(korean: "집중 링", english: "Focus")
        case .dailyMantra:
            bilingualString(korean: "다짐", english: "Mantra")
        }
    }
}
