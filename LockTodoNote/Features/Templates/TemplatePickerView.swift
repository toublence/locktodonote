import SwiftUI
import PhotosUI
import LockTodoNoteShared

/// Template chooser. Tapping a Pro template does not jump straight to the
/// paywall — it explains what that template does first, which is both fairer
/// and measurably better at converting than an abrupt wall.
struct TemplatePickerView: View {
    @EnvironmentObject private var settingsStore: LockScreenSettingsStore
    @EnvironmentObject private var purchases: PurchaseService
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var analytics: AnalyticsService
    @EnvironmentObject private var dashboard: DashboardCoordinator
    @EnvironmentObject private var ads: AdService
    @Environment(\.palette) private var palette

    @State private var pickerToken = UUID()
    @State private var infoTemplate: LockScreenTemplate?
    @State private var pendingPaywallDraft: ProPreviewDraft?

    private let columns = [GridItem(.adaptive(minimum: 150), spacing: 12)]

    var body: some View {
        ScrollView {
            LazyVGrid(columns: columns, spacing: 12) {
                ForEach(LockScreenTemplate.userFacingCases, id: \.self) { template in
                    TemplateCard(
                        template: template,
                        isSelected: settingsStore.settings.template.matchesUserFacingTemplate(template),
                        isLocked: isLocked(template)
                    ) {
                        select(template)
                    }
                }
            }
            .padding(20)
        }
        .background(palette.background)
        .navigationTitle(appString(localized: "template.title", defaultValue: "Lock Screen template"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .onAppear {
            ads.preloadInterstitialForHighIntentIfNeeded(forceImminentTrigger: true)
            if LockScreenTemplate.userFacingCases.contains(where: { purchases.canWatchRewardedAd(for: $0) }) {
                ads.preloadRewardedAdIfNeeded(screenToken: pickerToken)
            }
        }
        .onDisappear { ads.screenDidDisappear(screenToken: pickerToken) }
        .sheet(item: $infoTemplate, onDismiss: {
            if let draft = pendingPaywallDraft {
                pendingPaywallDraft = nil
                environment.requestPaywall(
                    source: "lock_screen_template",
                    preview: draft
                )
            }
        }) { template in
            ProTemplateInfoSheet(template: template) { draft in
                pendingPaywallDraft = draft
                infoTemplate = nil
            }
            .environment(\.palette, palette)
        }
    }

    private func isLocked(_ template: LockScreenTemplate) -> Bool {
        let resolved = template.resolvedTemplate(for: settingsStore.settings.selectedContentSection)
        guard let feature = resolved.proFeature else { return false }
        return !purchases.canUse(feature)
    }

    private func select(_ template: LockScreenTemplate) {
        guard !isLocked(template) else {
            analytics.proTemplateTapped(template.rawValue)
            infoTemplate = template
            return
        }
        let resolved = template.resolvedTemplate(for: settingsStore.settings.selectedContentSection)
        settingsStore.settings.template = resolved
        analytics.templateChanged(resolved.rawValue)
        dashboard.publish()
        ads.recordNaturalActionAndPresentInterstitialIfReady(trigger: .templateApplied)
    }
}

/// Unified status label for every Lock Screen template:
/// - Default free (`calendarItems`)
/// - Pro active (Paid Pro, StoreKit free trial, legacy Starter Trial, legacy global Ad Pass)
/// - Per-template Ad Pass active (`이용 중 · ... 남음`)
/// - Per-template Ad Pass expired (`이용권 만료 · 다시 이용하기`)
/// - Locked / never unlocked (`광고 보고 이용하기`)
enum TemplateAccessStatus {
    case freeDefault
    case proOnly
    case proActive
    case adPassActive(remaining: TimeInterval)
    case adPassExpired
    case watchAdToUnlock

    @MainActor
    static func resolve(
        for template: LockScreenTemplate,
        purchases: PurchaseService,
        at date: Date
    ) -> TemplateAccessStatus {
        let canonical = template.adPassKey
        if !canonical.supportsRewardedAdUnlock {
            guard let feature = canonical.proFeature else { return .freeDefault }
            return purchases.canUse(feature) ? .proActive : .proOnly
        }
        if purchases.hasProFeatures {
            return .proActive
        }
        let state = purchases.templatePassState(for: canonical, at: date)
        if state.isActive && state.remainingSeconds > 0 {
            return .adPassActive(remaining: state.remainingSeconds)
        }
        if state.wasEverGranted {
            return .adPassExpired
        }
        return .watchAdToUnlock
    }

    var badgeText: String {
        switch self {
        case .proOnly:
            return bilingualString(korean: "Pro 전용", english: "Pro only")
        case .freeDefault:
            return appString(localized: "template.status.free", defaultValue: "Free")
        case .proActive:
            return appString(localized: "template.status.proActive", defaultValue: "Pro active")
        case .adPassActive(let remaining):
            return String(
                format: appString(localized: "template.status.activeWithRemaining", defaultValue: "Active · %1$@"),
                locale: appLocale(),
                AdPassTimeFormatter.remaining(remaining)
            )
        case .adPassExpired:
            return appString(localized: "template.status.expiredRenew", defaultValue: "Expired · Renew with ad")
        case .watchAdToUnlock:
            return appString(localized: "template.status.watchAd", defaultValue: "Watch ad to unlock")
        }
    }

    var isAccentHighlighted: Bool {
        switch self {
        case .proActive, .adPassActive: true
        case .freeDefault, .proOnly, .adPassExpired, .watchAdToUnlock: false
        }
    }
}

private struct TemplateCard: View {
    let template: LockScreenTemplate
    let isSelected: Bool
    let isLocked: Bool
    let onTap: () -> Void

    @EnvironmentObject private var purchases: PurchaseService
    @Environment(\.palette) private var palette

    var body: some View {
        TimelineView(.periodic(from: .now, by: AdPassTimeFormatter.tickInterval)) { context in
            let status = TemplateAccessStatus.resolve(for: template, purchases: purchases, at: context.date)
            Button(action: onTap) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: isLocked ? "lock.fill" : template.symbolName)
                            .font(.title3)
                            .foregroundStyle(isLocked ? palette.textTertiary : palette.accent)
                        Spacer()
                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(palette.accent)
                        }
                    }
                    Text(template.displayName)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(palette.textPrimary)
                        .multilineTextAlignment(.leading)

                    Text(status.badgeText)
                        .font(.caption2.weight(.semibold))
                        .lineLimit(2)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            status.isAccentHighlighted ? palette.accentSoft : palette.surfaceSoft,
                            in: Capsule()
                        )
                        .foregroundStyle(status.isAccentHighlighted ? palette.accent : palette.textSecondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(palette.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(isSelected ? palette.accent : palette.border, lineWidth: isSelected ? 2 : 1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
            .accessibilityHint(
                isLocked
                    ? appString(localized: "template.lockedHint", defaultValue: "Requires Pro")
                    : ""
            )
        }
    }
}

/// Explains one Pro template before asking for money.
struct ProTemplateInfoSheet: View {
    let template: LockScreenTemplate
    let onUpgrade: (ProPreviewDraft) -> Void

    @EnvironmentObject private var dashboard: DashboardCoordinator
    @EnvironmentObject private var analytics: AnalyticsService
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var purchases: PurchaseService
    @EnvironmentObject private var ads: AdService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette

    @State private var previewTitle = bilingualString(korean: "여행", english: "Trip")
    @State private var previewMemo = bilingualString(
        korean: "여권과 충전기 챙기기",
        english: "Pack your passport and charger"
    )
    @State private var previewDate = Calendar.current.date(byAdding: .day, value: 12, to: Date()) ?? Date()
    @State private var photoItem: PhotosPickerItem?
    @State private var previewImageData: Data?
    @State private var didLogPreview = false
    @State private var didInteract = false
    @State private var checkedSamples: Set<String> = ["walk"]
    @State private var photoError: String?
    @State private var screenToken = UUID()
    @State private var isShowingPhotoPicker = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 14) {
                ScrollView {
                    VStack(spacing: 16) {
                        Text(template.displayName)
                            .font(.title2.weight(.bold))
                            .foregroundStyle(palette.textPrimary)
                            .padding(.top, 8)

                        if template == .photoQuickActions {
                            PhotoQuickActionsPromoView(freeDayUsed: purchases.starterTrialEnded)
                                .padding(.vertical, 4)
                                .onAppear {
                                    guard !didLogPreview else { return }
                                    didLogPreview = true
                                    analytics.proPreviewViewed(template.rawValue)
                                }
                        } else {
                            DashboardPreviewCard(
                                snapshot: previewSnapshot,
                                previewImageData: previewImageData,
                                onRoutinePreviewTap: toggleSample
                            )
                            .onAppear {
                                guard !didLogPreview else { return }
                                didLogPreview = true
                                analytics.proPreviewViewed(template.rawValue)
                            }

                            if template == .imageMemo || template == .imageTodo {
                                Button {
                                    isShowingPhotoPicker = true
                                } label: {
                                    Label(
                                        bilingualString(korean: "사진 선택", english: "Choose a photo"),
                                        systemImage: "photo.on.rectangle"
                                    )
                                    .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.bordered)
                                .photosPicker(
                                    isPresented: $isShowingPhotoPicker,
                                    selection: $photoItem,
                                    matching: .images
                                )
                                .onChange(of: isShowingPhotoPicker) { active in
                                    ads.setPhotoPickerActive(active)
                                }
                                .onChange(of: photoItem) { item in
                                    guard let item else { return }
                                    Task {
                                        do {
                                            guard let data = try await item.loadTransferable(type: Data.self) else {
                                                throw PhotoPreviewError.emptyData
                                            }
                                            previewImageData = data
                                            trackInteraction()
                                        } catch {
                                            photoError = appString(
                                                localized: "image.loadFailed",
                                                defaultValue: "That photo could not be loaded. Please choose another one."
                                            )
                                        }
                                    }
                                }
                            }

                            if template == .ddayMemo {
                                VStack(spacing: 12) {
                                    TextField(
                                        bilingualString(korean: "제목", english: "Title"),
                                        text: $previewTitle
                                    )
                                    DatePicker(
                                        bilingualString(korean: "날짜", english: "Date"),
                                        selection: $previewDate,
                                        displayedComponents: .date
                                    )
                                    TextField(
                                        bilingualString(korean: "메모", english: "Memo"),
                                        text: $previewMemo,
                                        axis: .vertical
                                    )
                                    .lineLimit(2...4)
                                }
                                .textFieldStyle(.roundedBorder)
                                .onChange(of: previewTitle) { _ in trackInteraction() }
                                .onChange(of: previewMemo) { _ in trackInteraction() }
                                .onChange(of: previewDate) { _ in trackInteraction() }
                            }

                            VStack(spacing: 3) {
                                Text(bilingualString(korean: "미리보기입니다.", english: "This is a preview."))
                                if template == .weeklyRoutine {
                                    Text(bilingualString(korean: "예시를 눌러 체크해 보세요. 실제 기록은 바뀌지 않아요.", english: "Tap a sample to check it off. Your real tasks stay unchanged."))
                                } else if !template.supportsRewardedAdUnlock {
                                    Text(bilingualString(korean: "Pro 전용 템플릿", english: "Pro only"))
                                } else {
                                    Text(appString(
                                        localized: "template.previewApplyNotice",
                                        defaultValue: "Unlock with Pro or a 24-hour ad pass to apply this card to your Lock Screen."
                                    ))
                                }
                            }
                            .font(.caption.weight(.semibold))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(palette.textSecondary)

                            Text(template.proDescription)
                                .font(.subheadline)
                                .multilineTextAlignment(.center)
                                .foregroundStyle(palette.textSecondary)
                                .padding(.horizontal, 16)
                        }
                    }
                }

                VStack(spacing: 10) {
                    Button { onUpgrade(previewDraft) } label: {
                        VStack(spacing: 2) {
                            Text(template.proCTA)
                                .font(.headline)
                            Text(appString(localized: "template.includedInPro", defaultValue: "Included with LockTodoNote Pro"))
                                .font(.caption)
                        }
                        .frame(maxWidth: .infinity)
                        .frame(height: 54)
                    }
                    .background(palette.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .foregroundStyle(palette.onPrimary)

                    if purchases.canWatchRewardedAd(for: template) {
                        let passState = purchases.templatePassState(for: template)
                        Button {
                            environment.setPendingProPreview(previewDraft)
                            ads.requestRewardedAd(
                                for: template,
                                entryPoint: "pro_template_sheet",
                                screenToken: screenToken
                            )
                        } label: {
                            VStack(spacing: 2) {
                                Label(
                                    passState.wasEverGranted
                                        ? AdPassTimeFormatter.watchTemplateRenewCTA
                                        : AdPassTimeFormatter.watchTemplateCTA,
                                    systemImage: "play.rectangle.fill"
                                )
                                .font(.subheadline.weight(.semibold))
                                Text(appString(
                                    localized: "adPass.templateOnlyCaption",
                                    defaultValue: "Unlocks this template only · No auto-billing"
                                ))
                                .font(.caption2)
                                .foregroundStyle(palette.textSecondary)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                        }
                        .background(palette.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(palette.accent.opacity(0.45), lineWidth: 1)
                        )
                        .foregroundStyle(palette.accent)
                        .accessibilityIdentifier("templateSheet.watchRewardedAd")
                    }
                }

                Button(appString(localized: "common.notNow", defaultValue: "Not now")) { dismiss() }
                    .font(.subheadline)
                    .foregroundStyle(palette.textSecondary)
                    .padding(.bottom, 8)
            }
            .padding(20)
            .background(palette.background)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(appString(localized: "common.close", defaultValue: "Close"))
                }
            }
        }
        .overlay {
            RewardedAdOverlayView(screenToken: screenToken)
        }
        .presentationDetents([.large])
        .onAppear {
            environment.isProInfoPresented = true
            analytics.proInfoSheetViewed(template.rawValue)
            if purchases.canWatchRewardedAd(for: template) {
                ads.preloadRewardedAdIfNeeded(screenToken: screenToken)
            }
        }
        .onDisappear {
            environment.isProInfoPresented = false
            ads.setPhotoPickerActive(false)
            ads.screenDidDisappear(screenToken: screenToken)
        }
        .onChange(of: ads.adPassGrantNotification) { grant in
            guard let grant, grant.template.adPassKey == template.adPassKey else { return }
            dismiss()
        }
        .alert(
            photoError ?? "",
            isPresented: Binding(
                get: { photoError != nil },
                set: { if !$0 { photoError = nil } }
            )
        ) {
            Button(appString(localized: "common.ok", defaultValue: "OK")) { photoError = nil }
        }
    }

    private func toggleSample(_ id: String) {
        if !checkedSamples.insert(id).inserted { checkedSamples.remove(id) }
        trackInteraction()
    }

    private var previewSnapshot: DashboardSnapshot {
        var snapshot = dashboard.currentSnapshot()
        snapshot.lockScreenLayout = template.rawValue
        if template == .weeklyRoutine {
            let samples = [
                ("walk", bilingualString(korean: "산책 20분", english: "Walk 20 min"), 0b111011),
                ("read", bilingualString(korean: "독서 10쪽", english: "Read 10 pages"), 0b101101),
                ("study", bilingualString(korean: "영단어 5개", english: "Learn 5 words"), 0b110110)
            ]
            snapshot = DashboardSnapshot(
                selectedDate: Date(), localeCode: appLocale().identifier,
                todoItems: samples.map { DashboardTodoItem(id: $0.0, text: $0.1, isDone: checkedSamples.contains($0.0), routineHistory: $0.2) },
                doneCount: checkedSamples.count, totalCount: samples.count, lockScreenLayout: template.rawValue
            )
        }
        if template == .ddayMemo {
            snapshot.selectedDate = previewDate
            snapshot.selectedDateText = appDateString(previewDate)
            snapshot.ddayTargetDate = previewDate
            snapshot.ddayTitle = previewTitle.isEmpty
                ? bilingualString(korean: "제목을 입력하세요", english: "Enter a title")
                : previewTitle
            snapshot.ddayText = dashboard.composer.ddayText(previewDate)
            let memo = previewMemo.isEmpty
                ? bilingualString(korean: "메모를 입력하세요", english: "Enter a memo")
                : previewMemo
            snapshot.ddayMemo = memo
            snapshot.memoItems = [DashboardMemoItem(id: "preview-dday", title: memo, bodyPreview: memo)]
            snapshot.memoTitle = memo
            snapshot.memoText = memo
        }
        if (template == .memoTodo || template == .imageTodo), snapshot.todoItems.isEmpty {
            snapshot.todoItems = [
                DashboardTodoItem(
                    id: "preview-todo",
                    text: bilingualString(korean: "할 일 미리보기", english: "Todo preview"),
                    isDone: false
                )
            ]
            snapshot.totalCount = 1
            snapshot.doneCount = 0
        }
        if (template == .memoTodo || template == .imageMemo), snapshot.memoItems.isEmpty {
            let placeholder = bilingualString(korean: "메모 미리보기", english: "Memo preview")
            snapshot.memoItems = [
                DashboardMemoItem(id: "preview-memo", title: placeholder, bodyPreview: placeholder)
            ]
            snapshot.memoTitle = placeholder
            snapshot.memoText = placeholder
        }
        return snapshot
    }

    private var previewDraft: ProPreviewDraft {
        ProPreviewDraft(
            template: template,
            snapshot: previewSnapshot,
            imageData: previewImageData,
            ddayTitle: template == .ddayMemo ? previewTitle : nil,
            ddayDate: template == .ddayMemo ? previewDate : nil,
            ddayMemo: template == .ddayMemo ? previewMemo : nil
        )
    }

    private func trackInteraction() {
        guard !didInteract else { return }
        didInteract = true
        analytics.proPreviewInteracted(template.rawValue)
    }
}

extension LockScreenTemplate: @retroactive Identifiable {
    public var id: String { rawValue }

    var proDescription: String {
        switch self {
        case .memoTodo:
            appString(localized: "template.memoTodo.description",
                defaultValue: "Keep a memo and your todos on one card, and switch between them without unlocking."
            )
        case .imageMemo:
            appString(localized: "template.imageMemo.description",
                defaultValue: "Pair a photo with your memo so the Lock Screen feels like yours."
            )
        case .imageTodo:
            appString(localized: "template.imageTodo.description",
                defaultValue: "Pair a photo with today's todos."
            )
        case .ddayMemo:
            appString(localized: "template.ddayMemo.description",
                defaultValue: "Count down to the day that matters, with a note beside it."
            )
        case .dateMemo, .dateTodo:
            appString(localized: "template.date.description",
                defaultValue: "Show a selected date with its todos or memo on the Lock Screen."
            )
        case .calendarItems:
            ""
        case .photoQuickActions:
            PhotoQuickActionsCopy.templateDescription
        case .weeklyRoutine:
            bilingualString(
                korean: "산책, 독서, 공부를 며칠이나 이어 갔는지 잠금화면에서 확인하세요. 반복 할 일 최대 3개의 일주일 기록을 한눈에 볼 수 있어요.",
                english: "See how often you walked, read or studied over seven days. Track up to three repeating tasks on your Lock Screen."
            )
        case .focusProgress:
            bilingualString(
                korean: "오늘 할 일 달성률을 원형 진행률 링으로 보며 잠금화면에서 하나씩 완료하세요.",
                english: "Watch your daily progress ring fill up as you check off today's top tasks right on the Lock Screen."
            )
        case .dailyMantra:
            bilingualString(
                korean: "오늘의 한 줄 다짐·목표 문장을 큰 글씨로 띄우고 핵심 실천을 바로 체크하세요.",
                english: "Keep your daily mantra or goal front and center beside today's key actions."
            )
        }
    }

    var proCTA: String {
        switch self {
        case .ddayMemo:
            appString(localized: "template.useDday", defaultValue: "Use D-Day card")
        case .imageMemo, .imageTodo:
            appString(localized: "template.useImage", defaultValue: "Use image card")
        case .memoTodo:
            appString(localized: "template.useMemoTodo", defaultValue: "Use Memo + Todo card")
        case .photoQuickActions:
            bilingualString(korean: "포토 퀵 액션 계속 쓰기", english: "Keep using Photo Quick Actions")
        case .weeklyRoutine:
            bilingualString(korean: "Pro로 내 루틴 시작하기", english: "Start my routines with Pro")
        case .focusProgress:
            bilingualString(korean: "집중 진행률 링 카드 쓰기", english: "Use Focus Ring card")
        case .dailyMantra:
            bilingualString(korean: "오늘의 다짐 카드 쓰기", english: "Use Daily Mantra card")
        case .calendarItems, .dateMemo, .dateTodo:
            appString(localized: "template.usePro", defaultValue: "Use this card")
        }
    }
}

private enum PhotoPreviewError: Error {
    case emptyData
}
