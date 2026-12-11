import SwiftUI
import LockTodoNoteShared

/// Onboarding exists to get one card onto the Lock Screen — that is the moment
/// the product makes sense. Every step is measured against that, and the user
/// can leave at any point without losing what they entered.
struct OnboardingView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var cardStore: CardStore
    @EnvironmentObject private var dashboard: DashboardCoordinator
    @EnvironmentObject private var analytics: AnalyticsService
    @EnvironmentObject private var liveActivity: LiveActivityService
    @Environment(\.palette) private var palette
    @Environment(\.openURL) private var openURL

    let onFinish: () -> Void

    @State private var step: Step = .intro
    @State private var todoText = ""
    @State private var startError: String?
    @State private var isStarting = false
    @State private var showsWidgetGuide = false
    @State private var activationSucceeded = false
    @FocusState private var isTodoFieldFocused: Bool

    enum Step: Int, CaseIterable {
        case intro
        case firstTodo
        case activate
        case quickAdd

        var analyticsName: String {
            switch self {
            case .intro: "intro"
            case .firstTodo: "first_todo"
            case .activate: "activate"
            case .quickAdd: "quick_add"
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            content
                .frame(maxWidth: 560)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            footer
        }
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
        .onAppear {
            analytics.onboardingStart()
            analytics.onboardingStepViewed(step: step.analyticsName, index: step.rawValue + 1)
        }
        .onChange(of: step) { newStep in
            analytics.onboardingStepViewed(step: newStep.analyticsName, index: newStep.rawValue + 1)
            if newStep == .quickAdd {
                analytics.quickAddOnboardingSeen()
            }
        }
        .alert(
            startError ?? "",
            isPresented: Binding(
                get: { startError != nil },
                set: { if !$0 { startError = nil } }
            )
        ) {
            Button(appString(localized: "common.ok", defaultValue: "OK")) { startError = nil }
        }
    }

    // MARK: - Chrome

    private var header: some View {
        HStack {
            HStack(spacing: 6) {
                ForEach(Step.allCases, id: \.rawValue) { item in
                    Capsule()
                        .fill(item.rawValue <= step.rawValue ? palette.accent : palette.border)
                        .frame(width: item == step ? 22 : 7, height: 7)
                        .animation(.easeInOut(duration: 0.2), value: step)
                }
            }
            Spacer()
            Button(appString(localized: "onboarding.skip", defaultValue: "Skip")) {
                analytics.onboardingComplete(skipped: true)
                onFinish()
            }
            .font(.subheadline)
            .foregroundStyle(palette.textSecondary)
            .accessibilityIdentifier("onboarding.skip")
        }
        .padding(20)
    }

    @ViewBuilder
    private var content: some View {
        switch step {
        case .intro:
            StepShell(
                symbol: "lock.iphone",
                title: appString(localized: "onboarding.intro.title",
                    defaultValue: "Your day, on your Lock Screen"
                ),
                message: appString(localized: "onboarding.intro.message",
                    defaultValue: "See today's todos and memos without unlocking, and check them off right there."
                )
            ) {
                DashboardPreviewCard(snapshot: onboardingExampleSnapshot)
                    .padding(.horizontal, 24)
            }

        case .firstTodo:
            StepShell(
                symbol: "checklist",
                title: appString(localized: "onboarding.firstTodo.title",
                    defaultValue: "What's one thing for today?"
                ),
                message: appString(localized: "onboarding.firstTodo.message",
                    defaultValue: "Start with something small. You can add more later."
                )
            ) {
                TextField(
                    appString(localized: "onboarding.firstTodo.placeholder", defaultValue: "e.g. Call the clinic"),
                    text: $todoText
                )
                .textFieldStyle(.roundedBorder)
                .submitLabel(.done)
                .focused($isTodoFieldFocused)
                .accessibilityIdentifier("onboarding.todoField")
                .onSubmit(advance)
                .padding(.horizontal, 24)
                // Asking a question and then making the user tap to answer it
                // is a step that should not exist.
                .task { isTodoFieldFocused = true }
            }

        case .activate:
            StepShell(
                symbol: activationSucceeded ? "checkmark.circle.fill" : "sparkles",
                title: activationSucceeded
                    ? appString(localized: "onboarding.done.title", defaultValue: "You're set")
                    : appString(localized: "onboarding.activate.title",
                        defaultValue: "Put it on your Lock Screen"
                    ),
                message: activationSucceeded
                    ? appString(localized: "onboarding.done.message",
                        defaultValue: "Lock your phone to see today's card."
                    )
                    : bilingualString(
                        korean: "실시간 현황을 시작해요. 표시 시간은 iOS 상태에 따라 달라지며 언제든 다시 시작할 수 있어요.",
                        english: "Start the Live Activity. Display duration depends on iOS; you can restart it any time."
                    )
            ) {
                DashboardPreviewCard(snapshot: dashboard.currentSnapshot())
                    .padding(.horizontal, 24)
                Button(bilingualString(korean: "잠금화면 위젯 설치 방법", english: "How to add a Lock Screen widget")) {
                    showsWidgetGuide = true
                }
                .font(.subheadline)
            }

        case .quickAdd:
            StepShell(
                symbol: "bolt.badge.automatic",
                title: appString(localized: "onboarding.quickAdd.title", defaultValue: "잠금화면에서 바로 추가하기"),
                message: appString(
                    localized: "onboarding.quickAdd.message",
                    defaultValue: "단축어를 잠금화면 버튼이나 액션 버튼에 등록하면, 앱을 열지 않고 어디서든 할 일과 메모를 추가할 수 있어요."
                )
            ) {
                QuickAddFlowPreviewCard()
                    .padding(.horizontal, 24)
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 10) {
            Button(action: advance) {
                Group {
                    if isStarting {
                        ProgressView().tint(palette.onPrimary)
                    } else {
                        Text(primaryTitle).font(.headline)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 52)
            }
            .background(palette.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .foregroundStyle(palette.onPrimary)
            .disabled(isPrimaryDisabled)
            .opacity(isPrimaryDisabled ? 0.5 : 1)
            .accessibilityIdentifier("onboarding.primary")

            if step == .activate || step == .quickAdd {
                Button(step == .activate && activationSucceeded
                    ? bilingualString(korean: "오늘로 이동", english: "Go to Today")
                    : appString(localized: "onboarding.later", defaultValue: "Maybe later")) {
                    if step == .activate && !activationSucceeded {
                        step = .quickAdd
                    } else {
                        analytics.onboardingComplete(skipped: false)
                        onFinish()
                    }
                }
                .font(.subheadline)
                .foregroundStyle(palette.textSecondary)
                .accessibilityIdentifier("onboarding.secondary")
            }
        }
        .padding(20)
        .frame(maxWidth: 560)
    }

    private var primaryTitle: String {
        switch step {
        case .intro: appString(localized: "onboarding.start", defaultValue: "Get started")
        case .firstTodo: appString(localized: "common.next", defaultValue: "Next")
        case .activate:
            activationSucceeded
                ? appString(localized: "common.next", defaultValue: "Next")
                : appString(localized: "liveActivity.start", defaultValue: "Show on Lock Screen")
        case .quickAdd:
            bilingualString(korean: "단축어 앱 열기", english: "Open Shortcuts")
        }
    }

    private var isPrimaryDisabled: Bool {
        if isStarting { return true }
        if step == .firstTodo {
            return todoText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return false
    }

    // MARK: - Flow

    private func advance() {
        switch step {
        case .intro:
            step = .firstTodo
        case .firstTodo:
            if saveFirstTodo() { step = .activate }
        case .activate:
            if activationSucceeded {
                step = .quickAdd
            } else {
                Task { await activate() }
            }
        case .quickAdd:
            analytics.quickAddOnboardingCTA()
            analytics.quickAddEducationCompleted()
            environment.appGroup.markQuickAddEducationCompleted()
            if let url = URL(string: "shortcuts://") {
                openURL(url)
            }
            analytics.onboardingComplete(skipped: false)
            onFinish()
        }
    }

    private func saveFirstTodo() -> Bool {
        let trimmed = todoText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        guard cardStore.addTodo(text: trimmed, to: Date()) else {
            analytics.cardSaveFailed(operation: "create_todo", source: "onboarding")
            startError = appString(
                localized: "storage.writeFailed",
                defaultValue: "That change could not be saved. Your text is still here; please try again."
            )
            return false
        }
        analytics.todoCreated(
            taskCount: 1,
            remainingCount: 1,
            hasMemo: false,
            templateId: LockScreenTemplate.default.rawValue,
            source: "onboarding"
        )
        analytics.lockscreenPreviewSeen(templateId: LockScreenTemplate.default.rawValue, todoCount: 1)
        return true
    }

    private func activate() async {
        isStarting = true
        defer { isStarting = false }
        let requestId = UUID().uuidString
        analytics.liveActivityStartAttempt(
            requestId: requestId,
            source: "onboarding",
            templateId: LockScreenTemplate.default.rawValue,
            reason: "user_start"
        )
        do {
            try await dashboard.startLiveActivity()
            let todos = cardStore.todoCards(on: Date()).flatMap(\.checklistItems)
            analytics.liveActivityStarted(
                taskCount: todos.count,
                remainingCount: todos.filter { !$0.isDone }.count,
                hasMemo: cardStore.pinnedMemo != nil,
                templateId: LockScreenTemplate.default.rawValue,
                source: "onboarding",
                requestId: requestId
            )
            analytics.firstLockScreenActivated(
                templateId: LockScreenTemplate.default.rawValue,
                source: "onboarding"
            )
            activationSucceeded = true
        } catch let error as LiveActivityService.LiveActivityError {
            analytics.liveActivityStartFailed(
                reason: error.analyticsReason,
                templateId: LockScreenTemplate.default.rawValue,
                source: "onboarding",
                requestId: requestId
            )
            startError = error.errorDescription
        } catch {
            analytics.liveActivityStartFailed(
                reason: "unknown",
                templateId: LockScreenTemplate.default.rawValue,
                source: "onboarding",
                requestId: requestId
            )
            startError = error.localizedDescription
        }
    }

    private var onboardingExampleSnapshot: DashboardSnapshot {
        var snapshot = dashboard.currentSnapshot()
        if snapshot.todoItems.isEmpty {
            snapshot.todoItems = [
                DashboardTodoItem(
                    id: "onboarding-example",
                    text: appString(localized: "onboarding.exampleTodo", defaultValue: "Check today's plan"),
                    isDone: false
                )
            ]
            snapshot.totalCount = 1
            snapshot.doneCount = 0
        }
        if snapshot.memoItems.isEmpty {
            let example = appString(localized: "onboarding.exampleMemo", defaultValue: "Remember what matters")
            snapshot.memoItems = [DashboardMemoItem(id: "onboarding-example", title: example, bodyPreview: example)]
            snapshot.memoTitle = example
            snapshot.memoText = example
        }
        return snapshot
    }
}

private struct QuickAddFlowPreviewCard: View {
    @Environment(\.palette) private var palette

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 6) {
                flowStep(
                    number: 1,
                    icon: "lock.iphone",
                    title: appString(localized: "onboarding.quickAdd.step1", defaultValue: "잠금화면 버튼")
                )
                Image(systemName: "chevron.right")
                    .font(.caption2.bold())
                    .foregroundStyle(palette.textSecondary)
                flowStep(
                    number: 2,
                    icon: "text.bubble",
                    title: appString(localized: "onboarding.quickAdd.step2", defaultValue: "입력창 뜸")
                )
                Image(systemName: "chevron.right")
                    .font(.caption2.bold())
                    .foregroundStyle(palette.textSecondary)
                flowStep(
                    number: 3,
                    icon: "square.and.pencil",
                    title: appString(localized: "onboarding.quickAdd.step3", defaultValue: "할일/메모 입력")
                )
                Image(systemName: "chevron.right")
                    .font(.caption2.bold())
                    .foregroundStyle(palette.textSecondary)
                flowStep(
                    number: 4,
                    icon: "sparkles",
                    title: appString(localized: "onboarding.quickAdd.step4", defaultValue: "즉시 반영")
                )
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "bolt.circle.fill")
                        .font(.title3)
                        .foregroundStyle(palette.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(appString(localized: "onboarding.quickAdd.demoTitle", defaultValue: "LockTodoNote에 추가"))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.textPrimary)
                        Text(appString(localized: "onboarding.quickAdd.demoPrompt", defaultValue: "추가할 내용을 입력하세요"))
                            .font(.caption2)
                            .foregroundStyle(palette.textSecondary)
                    }
                    Spacer()
                    Text("OK")
                        .font(.caption.bold())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(palette.accent, in: Capsule())
                        .foregroundStyle(palette.onPrimary)
                }
                .padding(12)
                .background(palette.background, in: RoundedRectangle(cornerRadius: 12, style: .continuous))

                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(palette.accent)
                        .font(.subheadline)
                    Text(appString(localized: "onboarding.quickAdd.demoLive", defaultValue: "Live Activity & 잠금화면에 즉시 반영"))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(palette.textPrimary)
                }
                .padding(.horizontal, 6)
            }
            .padding(12)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(palette.border, lineWidth: 1)
            )
        }
    }

    private func flowStep(number: Int, icon: String, title: String) -> some View {
        VStack(spacing: 4) {
            ZStack {
                Circle()
                    .fill(palette.accentSoft)
                    .frame(width: 38, height: 38)
                Image(systemName: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(palette.accent)
            }
            Text(title)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(palette.textSecondary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Pieces

private struct StepShell<Extra: View>: View {
    let symbol: String
    let title: String
    let message: String
    @ViewBuilder var extra: Extra

    @Environment(\.palette) private var palette

    init(
        symbol: String,
        title: String,
        message: String,
        @ViewBuilder extra: () -> Extra = { EmptyView() }
    ) {
        self.symbol = symbol
        self.title = title
        self.message = message
        self.extra = extra()
    }

    var body: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 0)
            Image(systemName: symbol)
                .font(.system(size: 56))
                .foregroundStyle(palette.accent)
            Text(title)
                .font(.title.weight(.bold))
                .multilineTextAlignment(.center)
                .foregroundStyle(palette.textPrimary)
            Text(message)
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(palette.textSecondary)
                .padding(.horizontal, 32)
            extra
            Spacer(minLength: 0)
        }
        .padding(.vertical, 20)
    }
}
