import StoreKit
import SwiftUI
import LockTodoNoteShared

/// The paywall.
///
/// Yearly is preselected and carries the Best Value + savings badges; Monthly and
/// Lifetime are always directly visible; StoreKit free trials appear only when the
/// user is eligible; Free users also see an honest opt-in 24-hour Rewarded Ad Pass
/// option that keeps the free App Open Ad policy, clearly differentiated from Paid
/// Pro which removes all ads completely.
struct PaywallView: View {
    let source: String

    @EnvironmentObject private var purchases: PurchaseService
    @EnvironmentObject private var analytics: AnalyticsService
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var dashboard: DashboardCoordinator
    @EnvironmentObject private var ads: AdService
    @Environment(\.dismiss) private var dismiss
    @Environment(\.palette) private var palette
    @Environment(\.horizontalSizeClass) private var sizeClass

    @State private var selectedProductId: String?
    @State private var message: String?
    @State private var isRestoring = false
    @State private var didLogPaywallSeen = false
    @State private var didCompletePurchase = false
    @State private var showingAppliedConfirmation = false
    @State private var isAwaitingApproval = false
    @State private var hasAppliedPreview = false
    @State private var screenToken = UUID()
    @State private var adPassConfirmationMessage: String?

    private var preview: ProPreviewDraft? { environment.pendingProPreview }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    previewCard
                    trialTimelineCard
                    productList
                    paidProAdFreeCallout
                    benefits
                    if !purchases.hasPaidEntitlement && !purchases.hasStarterTrial && source != "onboarding_complete" {
                        rewardedAdPassSection
                    }
                    footer
                }
                .padding(20)
                .frame(maxWidth: sizeClass == .regular ? 560 : .infinity)
                .frame(maxWidth: .infinity)
            }
            .background(palette.background)
            .safeAreaInset(edge: .bottom) { purchaseBar }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel(appString(localized: "common.close", defaultValue: "Close"))
                    .accessibilityIdentifier("paywall.close")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button(appString(localized: "paywall.restore", defaultValue: "Restore")) {
                        Task { await restore() }
                    }
                    .disabled(isRestoring || purchases.isPurchasing)
                }
            }
        }
        .overlay {
            RewardedAdOverlayView(screenToken: screenToken)
        }
        .onAppear {
            ads.setPaywallActive(true)
            // Only preload a Rewarded Ad when this Paywall actually renders a Rewarded Ad CTA
            // (template-specific or photo triggers). Non-template Pro triggers (themes, reminders,
            // smart repeat, layout limits, Settings) have no rewarded button and must not waste requests.
            if !purchases.hasPaidEntitlement,
               !purchases.hasStarterTrial,
               !purchases.hasAdPass,
               let target = rewardedTargetTemplate,
               purchases.canWatchRewardedAd(for: target) {
                ads.preloadRewardedAdIfNeeded(screenToken: screenToken)
            }
        }
        .task {
            if !didLogPaywallSeen {
                didLogPaywallSeen = true
                analytics.paywallSeen(source: source)
            }
            if purchases.products.isEmpty {
                await purchases.loadProducts()
            } else {
                await purchases.refreshIntroOfferEligibility()
            }
            selectDefaultProduct()
        }
        .onChange(of: ads.adPassGrantNotification) { notification in
            guard let notification else { return }
            didCompletePurchase = true
            let templateName = notification.template.displayName
            let durationText = AdPassTimeFormatter.durationLabel
            adPassConfirmationMessage = notification.restoredPreferences
                ? String(
                    format: appString(
                        localized: "adPass.templateGrantedRestoredMessage",
                        defaultValue: "%1$@ is unlocked for %2$@ and your previous settings have been restored."
                    ),
                    templateName,
                    durationText
                )
                : String(
                    format: appString(
                        localized: "adPass.templateGrantedMessage",
                        defaultValue: "%1$@ is now unlocked for %2$@."
                    ),
                    templateName,
                    durationText
                )
            ads.clearAdPassGrantNotification()
        }
        .alert(
            message ?? "",
            isPresented: Binding(
                get: { message != nil },
                set: { if !$0 { message = nil } }
            )
        ) {
            Button(appString(localized: "common.ok", defaultValue: "OK")) { message = nil }
        }
        .alert(
            appString(localized: "adPass.templateGrantedTitle", defaultValue: "Template unlocked"),
            isPresented: Binding(
                get: { adPassConfirmationMessage != nil },
                set: { if !$0 { adPassConfirmationMessage = nil } }
            )
        ) {
            Button(appString(localized: "common.done", defaultValue: "Done")) {
                adPassConfirmationMessage = nil
                dismiss()
            }
        } message: {
            Text(adPassConfirmationMessage ?? "")
        }
        .alert(
            bilingualString(korean: "Pro가 적용되었습니다.", english: "Pro has been applied."),
            isPresented: $showingAppliedConfirmation
        ) {
            Button(appString(localized: "common.done", defaultValue: "Done")) { dismiss() }
        } message: {
            Text(bilingualString(
                korean: hasAppliedPreview ? "잠금화면에서 새 카드를 확인해보세요." : "이제 Pro 기능을 사용할 수 있습니다.",
                english: hasAppliedPreview ? "Check your new card on the Lock Screen." : "Your Pro features are ready to use."
            ))
        }
        .accessibilityIdentifier("paywall.root")
        .onDisappear {
            ads.setPaywallActive(environment.paywallRequest != nil || environment.isProInfoPresented)
            ads.screenDidDisappear(screenToken: screenToken)
            if !didCompletePurchase {
                environment.recordPaywallDismissal()
                analytics.paywallDismissed(
                    source: source,
                    previewTemplate: preview?.template.rawValue
                )
            }
            if !isAwaitingApproval && !didCompletePurchase { environment.clearPendingProPreview() }
        }
    }

    // MARK: - Sections

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(purchaseContext.title)
                .font(.title.weight(.heavy))
                .foregroundStyle(palette.textPrimary)
            Text(purchaseContext.detail)
                .font(.subheadline)
                .foregroundStyle(palette.textSecondary)
        }
    }

    @ViewBuilder
    private var previewCard: some View {
        if let preview {
            DashboardPreviewCard(
                snapshot: preview.snapshot,
                height: 176,
                previewImageData: preview.imageData
            )
        } else if source.hasPrefix("photo_") {
            PhotoQuickActionsPreview(state: Self.photoQuickSampleState)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(height: 148)
                .background(Color.black.opacity(0.84), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(Color.white.opacity(0.12), lineWidth: 1)
                )
        } else {
            DashboardPreviewCard(
                snapshot: dashboard.currentSnapshot(),
                height: 148
            )
        }
    }

    @ViewBuilder
    private var trialTimelineCard: some View {
        if let product = selectedProduct,
           purchases.isEligibleForFreeTrial(product),
           let period = purchases.freeTrial(for: product) {
            let trialLabel = "\(period.value)\(periodUnit(period.unit))"
            let trialLabelEn = "\(period.value)-\(periodUnit(period.unit))"
            let billingLine: String = {
                if ProductIdentifiers.isYearly(product.id) {
                    return bilingualString(
                        korean: "연 \(product.displayPrice) 자동 갱신 · Apple 계정 설정에서 언제든 취소",
                        english: "Billed at \(product.displayPrice)/year · Cancel anytime in Settings"
                    )
                }
                if product.id == ProductIdentifiers.monthly {
                    return bilingualString(
                        korean: "월 \(product.displayPrice) 자동 갱신 · Apple 계정 설정에서 언제든 취소",
                        english: "Billed at \(product.displayPrice)/month · Cancel anytime in Settings"
                    )
                }
                return product.displayPrice
            }()

            VStack(alignment: .leading, spacing: 12) {
                Text(bilingualString(
                    korean: "무료 체험 진행 방식",
                    english: "How your free trial works"
                ))
                .font(.subheadline.weight(.bold))
                .foregroundStyle(palette.textPrimary)

                VStack(alignment: .leading, spacing: 10) {
                    TrialTimelineStep(
                        icon: "lock.open.fill",
                        tint: palette.accent,
                        title: bilingualString(korean: "오늘: 결제 금액 없음", english: "Today: No payment"),
                        detail: bilingualString(
                            korean: "모든 Pro 잠금화면·자동화·광고 제거를 즉시 사용해요.",
                            english: "Unlock all Pro Lock Screen templates, automation, and ad-free access right away."
                        ),
                        showsConnector: true
                    )
                    TrialTimelineStep(
                        icon: "bell.badge.fill",
                        tint: palette.success,
                        title: bilingualString(korean: "체험 기간 중 언제든 취소", english: "Cancel anytime during trial"),
                        detail: bilingualString(
                            korean: "마음에 들지 않으면 종료 24시간 전까지 무료로 해지할 수 있어요.",
                            english: "Cancel at least 24 hours before the trial ends and you won't be charged."
                        ),
                        showsConnector: true
                    )
                    TrialTimelineStep(
                        icon: "checkmark.seal.fill",
                        tint: palette.textSecondary,
                        title: bilingualString(
                            korean: "\(trialLabel) 후 자동 갱신",
                            english: "After \(trialLabelEn) trial"
                        ),
                        detail: billingLine,
                        showsConnector: false
                    )
                }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(palette.border, lineWidth: 1)
            )
            .accessibilityIdentifier("paywall.trialTimeline")
        }
    }

    @ViewBuilder
    private var paidProAdFreeCallout: some View {
        if AdPolicy.isEnabled {
            HStack(spacing: 10) {
                Image(systemName: "checkmark.shield.fill")
                    .foregroundStyle(palette.accent)
                Text(appString(
                    localized: "paywall.adFreeHighlight",
                    defaultValue: "Paid Pro removes all ads completely — no App Open ads and no 24-hour renewals."
                ))
                .font(.caption.weight(.semibold))
                .foregroundStyle(palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var purchaseContext: (title: String, detail: String, icon: String) {
        if source == "onboarding_complete" {
            return (
                bilingualString(korean: "잠금화면을 나만의 대시보드로", english: "Unlock your full Lock Screen"),
                bilingualString(
                    korean: "사진·D-Day·포토 퀵 액션·미리알림 연동과 광고 없는 깔끔한 경험을 시작해 보세요.",
                    english: "Get photo & D-Day layouts, Photo Quick Actions, Apple Reminders sync, and a completely ad-free experience."
                ),
                "sparkles"
            )
        }
        if source == "starter_trial_ended" {
            return (
                bilingualString(korean: "무료 체험이 끝났어요", english: "Your free trial has ended"),
                appString(
                    localized: "paywall.context.trialEnded",
                    defaultValue: "Upgrade to Pro for all templates, multi-button Photo Quick Actions, themes, and an ad-free experience, or unlock 24h access with an ad."
                ),
                "sparkles"
            )
        }
        if source == "smart_lock_screen" {
            return (
                bilingualString(korean: "시간에 맞춰 잠금화면을 전환하세요", english: "Let your Lock Screen follow your day"),
                bilingualString(korean: "아침·업무·저녁마다 저장 구성과 표시할 할 일·메모를 자동으로 전환하세요. Live Activity의 백그라운드 갱신은 iOS 실행 허용에 따라 지연될 수 있습니다.", english: "Switch saved layouts and selected tasks or notes by time of day. Live Activity background updates depend on iOS execution and may be delayed."),
                "clock.arrow.2.circlepath"
            )
        }
        if source == "smart_repeat" {
            return (
                bilingualString(korean: "복잡한 반복도 한 번만 설정하세요", english: "Set complex repeats once"),
                bilingualString(
                    korean: "월·수·금, 매월 마지막 금요일, 격주 화요일, 매 3일 간격까지 Pro로 관리하세요.",
                    english: "Schedule selected weekdays, the last Friday of each month, alternate Tuesdays and every three days with Pro."
                ),
                "repeat"
            )
        }
        if source == "apple_reminders_sync" {
            return (
                bilingualString(korean: "할 일을 두 번 입력하지 마세요", english: "Enter your tasks just once"),
                bilingualString(
                    korean: "Apple 미리알림의 할 일을 잠금화면으로 가져오고, 완료 상태를 원본에도 반영하세요.",
                    english: "Bring Apple Reminders to your Lock Screen and sync completion back to the original."
                ),
                "checklist"
            )
        }
        if source == "theme_color" {
            return (
                appString(localized: "paywall.benefit.themes", defaultValue: "All accent themes"),
                bilingualString(korean: "원하는 색상으로 잠금화면과 앱을 꾸미세요.", english: "Use your preferred accent across the app and Lock Screen."),
                "paintpalette"
            )
        }
        if source == "layout_profile_limit" {
            return (
                bilingualString(korean: "업무와 개인 구성을 저장하고 바로 바꾸세요", english: "Save layouts and switch between work and life"),
                bilingualString(korean: "여러 잠금화면 구성을 다시 만들 필요 없이 사용하세요.", english: "Keep multiple Lock Screen layouts ready without recreating them."),
                "rectangle.stack"
            )
        }
        if source == "shortcut_limit_reached" {
            return (
                bilingualString(korean: "하루 입력 제한 없이 빠르게 기록하세요", english: "Capture without a daily limit"),
                appString(localized: "paywall.benefit.shortcutsDetail", defaultValue: "Free is five captures a day. Pro has no limit."),
                "bolt"
            )
        }
        if source == "photo_quick_action_limit" {
            return (
                appString(localized: "paywall.context.photoLimit.title", defaultValue: "Add up to 4 Photo Quick Actions"),
                appString(localized: "paywall.context.photoLimit.detail", defaultValue: "1 instant button is free. Unlock buttons 2–4, timers, daily goals, and reminders with Pro or a 24h ad pass."),
                "person.crop.circle.badge.checkmark"
            )
        }
        if source == "photo_quick_action_timer" {
            return (
                appString(localized: "paywall.context.photoTimer.title", defaultValue: "Time habits right on your Lock Screen"),
                appString(localized: "paywall.context.photoTimer.detail", defaultValue: "Start, pause, and finish timer sessions for reading, workouts, or study without unlocking."),
                "timer"
            )
        }
        if source == "photo_quick_action_goal" {
            return (
                appString(localized: "paywall.context.photoGoal.title", defaultValue: "Track daily goals at a glance"),
                appString(localized: "paywall.context.photoGoal.detail", defaultValue: "Set daily count or minute targets and see live progress on every tap."),
                "target"
            )
        }
        if source == "photo_quick_action_reminder" {
            return (
                appString(localized: "paywall.context.photoReminder.title", defaultValue: "Get elapsed-time nudges automatically"),
                appString(localized: "paywall.context.photoReminder.detail", defaultValue: "Receive a reminder when it has been a set number of hours since your last log."),
                "bell.badge.fill"
            )
        }
        if source == "photo_quick_action_header" {
            return (
                appString(localized: "paywall.context.photoHeader.title", defaultValue: "Customize your card name & D+ counter"),
                appString(localized: "paywall.context.photoHeader.detail", defaultValue: "Display a custom title and D+ day count across the top of your Photo Quick Actions card."),
                "calendar.badge.clock"
            )
        }
        if source == "first_lock_screen_success" {
            return (
                appString(localized: "paywall.context.firstSuccess.title", defaultValue: "Your Lock Screen is live!"),
                appString(localized: "paywall.context.firstSuccess.detail", defaultValue: "Personalize it with photo & D-Day cards, multi-button Photo Quick Actions, and an ad-free experience."),
                "sparkles"
            )
        }
        if preview?.template == .photoQuickActions || source.hasPrefix("photo_") {
            return (
                bilingualString(korean: "잠금화면에서 사진만 누르면 기록 끝", english: "Tap a photo on your Lock Screen to log it"),
                bilingualString(
                    korean: "포토 퀵 액션: 누르면 기록, 타이머, 하루 목표, 시간 지나면 알림까지 앱을 열지 않고 사용하세요.",
                    english: "Photo Quick Actions: log, time, daily goals and reminders — without opening the app."
                ),
                "person.crop.circle.badge.checkmark"
            )
        }
        if let template = preview?.template {
            if template == .focusProgress {
                return (
                    bilingualString(korean: "잠금화면에서 오늘 진행률을 100%로 채우세요", english: "Fill your daily Focus Ring right on the Lock Screen"),
                    bilingualString(
                        korean: "오늘 핵심 할 일을 체크할 때마다 진행률 링이 실시간으로 채워집니다. Pro 전용 템플릿으로 광고 없이 집중하세요.",
                        english: "Watch your progress ring fill up as you complete today's top tasks. Exclusive to Pro with zero ads."
                    ),
                    "target"
                )
            }
            if template.usesImage {
                return (
                    bilingualString(korean: "내 사진과 기록을 잠금화면에 표시하세요", english: "Keep your photo and notes on the Lock Screen"),
                    appString(localized: "paywall.benefit.imageDetail", defaultValue: "Put a photo beside your todos or memo."),
                    "photo"
                )
            }
            if template.usesDday {
                return (
                    bilingualString(korean: "중요한 날과 기억할 내용을 함께 확인하세요", english: "Keep the day that matters in view"),
                    appString(localized: "paywall.benefit.ddayDetail", defaultValue: "Track the day that matters, right on the Lock Screen."),
                    "calendar.badge.clock"
                )
            }
            return (template.displayName, template.proDescription, template.symbolName)
        }
        return (
            appString(localized: "paywall.title", defaultValue: "Make your Lock Screen yours"),
            appString(localized: "paywall.subtitle", defaultValue: "Photos, D-Day countdowns, and unlimited Shortcuts."),
            "sparkles"
        )
    }

    private var benefits: some View {
        VStack(alignment: .leading, spacing: 12) {
            BenefitRow(
                icon: purchaseContext.icon,
                title: purchaseContext.title,
                detail: purchaseContext.detail
            )
            if purchaseContext.icon != "person.crop.circle.badge.checkmark" {
                BenefitRow(
                    icon: "person.crop.circle.badge.checkmark",
                    title: bilingualString(korean: "포토 퀵 액션", english: "Photo Quick Actions"),
                    detail: appString(
                        localized: "paywall.benefit.photoDetail",
                        defaultValue: "1 button is free; Pro unlocks up to 4 buttons, timers, daily goals, and reminders."
                    )
                )
            }
            BenefitRow(
                icon: "rectangle.stack",
                title: bilingualString(korean: "여러 잠금화면 구성 저장", english: "Multiple saved layouts"),
                detail: bilingualString(korean: "무료는 1개, Pro는 여러 구성을 저장하고 전환합니다.", english: "Free saves one layout. Pro saves and switches between multiple layouts.")
            )
            if source != "smart_lock_screen" {
                BenefitRow(
                    icon: "clock.arrow.2.circlepath",
                    title: "Smart Lock Screen",
                    detail: bilingualString(korean: "요일과 시간대에 따라 저장 구성과 표시 항목 전환", english: "Switch saved layouts and selected content by weekday and time")
                )
            }
            if source != "smart_repeat" {
                BenefitRow(
                    icon: "repeat",
                    title: "Smart Repeat",
                    detail: bilingualString(korean: "요일 조합·매월 마지막 요일·격주·N일 간격 반복", english: "Selected weekdays, last weekday of the month, alternate weeks and N-day intervals")
                )
            }
            if source != "apple_reminders_sync" {
                BenefitRow(
                    icon: "checklist",
                    title: bilingualString(korean: "Apple 미리알림 연동", english: "Apple Reminders sync"),
                    detail: bilingualString(
                        korean: "할 일을 다시 입력하지 않고 잠금화면에서 확인하고 완료하세요.",
                        english: "See and complete existing reminders without entering tasks twice."
                    )
                )
            }
            BenefitRow(
                icon: "bolt",
                title: appString(localized: "paywall.benefit.shortcuts", defaultValue: "Unlimited Shortcuts"),
                detail: appString(localized: "paywall.benefit.shortcutsDetail",
                    defaultValue: "Free is five captures a day. Pro has no limit."
                )
            )
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(palette.premiumSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(palette.premiumBorder, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var productList: some View {
        if purchases.isLoadingProducts {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)
        } else if purchases.productLoadFailed {
            VStack(spacing: 12) {
                Text(
                    appString(localized: "paywall.loadFailed",
                        defaultValue: "Prices could not be loaded. Check your connection and try again."
                    )
                )
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(palette.textSecondary)

                Button(appString(localized: "common.retry", defaultValue: "Try again")) {
                    Task {
                        await purchases.loadProducts()
                        selectDefaultProduct()
                    }
                }
                .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 20)
        } else {
            VStack(spacing: 12) {
                ForEach(displayProducts, id: \.id) { product in
                    ProductCard(
                        product: product,
                        isSelected: selectedProductId == product.id,
                        badge: badge(for: product),
                        trialText: trialText(for: product),
                        savingsText: savingsText(for: product)
                    ) {
                        guard selectedProductId != product.id else { return }
                        selectedProductId = product.id
                        logPlanSelected(product, isDefault: false)
                    }
                }
            }
        }
    }

    /// Only non-free template triggers offer a per-template Rewarded Ad Pass on the Paywall.
    /// Non-template Pro features (themes, Smart Lock Screen, Smart Repeat, Reminders, Shortcuts)
    /// require Paid Pro — never a global ad pass.
    private var rewardedTargetTemplate: LockScreenTemplate? {
        if let template = preview?.template, template.supportsRewardedAdUnlock {
            return template.adPassKey
        }
        if source.hasPrefix("photo_") {
            return .photoQuickActions
        }
        return nil
    }

    @ViewBuilder
    private var rewardedAdPassSection: some View {
        if purchases.hasAdPass {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                let remaining = purchases.adPassTimeRemaining(at: context.date) ?? 0
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "play.rectangle.fill")
                            .foregroundStyle(palette.accent)
                        Text(appString(localized: "adPass.activeTitle", defaultValue: "Ad Pass active"))
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(palette.textPrimary)
                        Spacer()
                        Text(AdPassTimeFormatter.remainingHoursMinutes(remaining))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(palette.accent)
                    }
                    if let expiresAt = purchases.adPassExpirationDate {
                        Text(String(
                            format: appString(localized: "adPass.expiresAt", defaultValue: "Expires at %@"),
                            expiresAt.formatted(date: .abbreviated, time: .shortened)
                        ))
                        .font(.caption)
                        .foregroundStyle(palette.textSecondary)
                    }
                    Text(appString(
                        localized: "adPass.upgradeDifference",
                        defaultValue: "Ad Pass unlocks Pro features while keeping the free App Open Ad policy. Upgrade to paid Pro above to remove all ads permanently."
                    ))
                    .font(.caption)
                    .foregroundStyle(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(palette.border, lineWidth: 1)
                )
            }
        } else if let target = rewardedTargetTemplate, purchases.canWatchRewardedAd(for: target) {
            let passState = purchases.templatePassState(for: target)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "play.rectangle.fill")
                        .foregroundStyle(palette.accent)
                    Text(String(
                        format: appString(
                            localized: "adPass.templateSectionTitle",
                            defaultValue: "Or unlock %1$@ for %2$@"
                        ),
                        target.displayName,
                        AdPassTimeFormatter.durationLabel
                    ))
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(palette.textPrimary)
                }

                Text(appString(
                    localized: "adPass.templateSectionDescription",
                    defaultValue: "Watch one short ad to unlock only this template without paying. Other templates and Pro features require Pro."
                ))
                .font(.caption)
                .foregroundStyle(palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

                Button {
                    ads.requestRewardedAd(
                        for: target,
                        entryPoint: "paywall_\(source)",
                        screenToken: screenToken
                    )
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "play.circle.fill")
                        Text(passState.wasEverGranted
                            ? AdPassTimeFormatter.watchTemplateRenewCTA
                            : AdPassTimeFormatter.watchTemplateCTA)
                        .font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: 46)
                }
                .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(palette.accent.opacity(0.45), lineWidth: 1)
                )
                .foregroundStyle(palette.accent)
                .disabled(purchases.isPurchasing)
                .accessibilityIdentifier("paywall.watchRewardedAd")

                Text(appString(
                    localized: "adPass.templateSectionFootnote",
                    defaultValue: "No auto-billing · Renewable after expiry · Keeps standard App Open Ads (paid Pro removes all ads)"
                ))
                .font(.caption2)
                .foregroundStyle(palette.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(palette.border, lineWidth: 1)
            )
        } else {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "play.rectangle")
                    .font(.caption)
                    .foregroundStyle(palette.textSecondary)
                    .padding(.top, 2)
                Text(appString(
                    localized: "adPass.paywallIndividualNote",
                    defaultValue: "Individual Lock Screen templates can also be unlocked by watching an ad in the template picker. Paid Pro unlocks all templates, all Pro features, and removes all ads."
                ))
                .font(.caption)
                .foregroundStyle(palette.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(palette.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(
                appString(localized: "paywall.renewalDisclosure",
                    defaultValue: "Subscriptions auto-renew at the stated price unless cancelled at least 24 hours before the end of the current period or free trial. Manage or cancel anytime in Apple Account Settings. Lifetime is a one-time purchase."
                )
            )
            .font(.caption)
            .foregroundStyle(palette.textTertiary)

            HStack(spacing: 16) {
                Link(
                    appString(localized: "settings.terms", defaultValue: "Terms of Use"),
                    destination: LegalLinks.termsOfUse
                )
                Link(
                    appString(localized: "settings.privacy", defaultValue: "Privacy Policy"),
                    destination: LegalLinks.privacyPolicy
                )
            }
            .font(.caption)
        }
    }

    private var purchaseBar: some View {
        VStack(spacing: 6) {
            Divider()
            Button {
                Task { await purchase() }
            } label: {
                Group {
                    if purchases.isPurchasing {
                        ProgressView().tint(palette.onPrimary)
                    } else {
                        VStack(spacing: 2) {
                            Text(ctaTitle)
                                .font(.headline)
                            if let ctaDetail {
                                Text(ctaDetail).font(.caption)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 52)
            }
            .background(palette.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .foregroundStyle(palette.onPrimary)
            .disabled(selectedProduct == nil || purchases.isPurchasing)
            .opacity(selectedProduct == nil ? 0.5 : 1)
            .padding(.horizontal, 20)
            .padding(.top, 10)

            Button {
                dismiss()
            } label: {
                Text(appString(localized: "paywall.continueFree", defaultValue: "Continue for free"))
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(palette.textSecondary)
                    .padding(.vertical, 6)
            }
            .accessibilityIdentifier("paywall.continueFree")
            .padding(.bottom, 6)
        }
        .background(.bar)
    }

    // MARK: - Actions

    private var selectedProduct: Product? {
        purchases.products.first { $0.id == selectedProductId }
    }

    /// Yearly, Monthly, and Lifetime are all visible so users can compare openly.
    private var displayProducts: [Product] {
        // Keep both legacy annual IDs valid for restoration, but sell one annual choice.
        [purchases.yearlyProduct, purchases.monthlyProduct, purchases.lifetimeProduct].compactMap { $0 }
    }

    /// Yearly first — the plan with the best value per month.
    private func selectDefaultProduct() {
        guard selectedProductId == nil else { return }
        guard let product = purchases.yearlyProduct ?? purchases.products.first else { return }
        selectedProductId = product.id
        logPlanSelected(product, isDefault: true)
    }

    private func purchase() async {
        guard let product = selectedProduct else { return }
        let attemptId = UUID().uuidString
        let isTrial = purchases.isEligibleForFreeTrial(product)
        let previewTemplate = preview?.template.rawValue
        if isTrial {
            analytics.trialCTATapped(
                productId: product.id,
                source: source,
                previewTemplate: previewTemplate
            )
        }
        analytics.purchaseStarted(
            productId: product.id,
            source: source,
            price: product.price,
            currency: product.priceFormatStyle.currencyCode,
            isTrial: isTrial,
            previewTemplate: previewTemplate,
            attemptId: attemptId
        )
        switch await purchases.purchase(product) {
        case .success:
            analytics.isPremium = purchases.hasPaidEntitlement
            analytics.purchaseCompleted(
                productId: product.id,
                source: source,
                price: product.price,
                currency: product.priceFormatStyle.currencyCode,
                isTrial: isTrial,
                previewTemplate: previewTemplate,
                attemptId: attemptId
            )
            didCompletePurchase = true
            let application = await environment.applyPendingProValue()
            hasAppliedPreview = application.valueApplied
            if application.succeeded {
                if application.valueApplied && previewTemplate != nil {
                    analytics.purchaseValueApplied(
                        productId: product.id,
                        source: source,
                        price: product.price,
                        currency: product.priceFormatStyle.currencyCode,
                        isTrial: isTrial,
                        previewTemplate: previewTemplate,
                        attemptId: attemptId
                    )
                }
                showingAppliedConfirmation = true
            } else {
                message = application.recoveryMessage
            }
        case .cancelled:
            analytics.purchaseCancelled(
                productId: product.id, source: source, price: product.price,
                currency: product.priceFormatStyle.currencyCode, isTrial: isTrial,
                previewTemplate: previewTemplate, attemptId: attemptId
            )
        case .pending:
            isAwaitingApproval = true
            environment.registerPendingPurchase(
                productId: product.id,
                source: source,
                price: product.price,
                currency: product.priceFormatStyle.currencyCode,
                isTrial: isTrial,
                previewTemplate: previewTemplate,
                attemptId: attemptId
            )
            analytics.purchasePending(
                productId: product.id,
                source: source,
                attemptId: attemptId,
                previewTemplate: previewTemplate
            )
            message = appString(localized: "purchase.pending",
                defaultValue: "Your purchase is waiting for approval."
            )
        case .failed(let detail):
            analytics.purchaseFailed(
                productId: product.id, source: source, price: product.price,
                currency: product.priceFormatStyle.currencyCode, isTrial: isTrial,
                previewTemplate: previewTemplate, attemptId: attemptId
            )
            message = detail
        }
    }

    private func restore() async {
        isRestoring = true
        let outcome = await purchases.restore()
        isRestoring = false
        analytics.restoreCompleted(result: restoreResult(outcome))
        switch outcome {
        case .restored:
            analytics.isPremium = purchases.hasPaidEntitlement
            didCompletePurchase = true
            let application = await environment.applyPendingProValue()
            hasAppliedPreview = application.valueApplied
            if application.succeeded {
                showingAppliedConfirmation = true
            } else {
                message = application.recoveryMessage
            }
        case .noPurchases:
            message = appString(localized: "restore.empty",
                defaultValue: "No previous purchase was found for this Apple Account."
            )
        case .failed:
            message = appString(localized: "restore.failed",
                defaultValue: "Purchases could not be restored. Please try again."
            )
        }
    }

    private func restoreResult(_ outcome: PurchaseService.RestoreOutcome) -> String {
        switch outcome {
        case .restored: "restored"
        case .noPurchases: "no_purchases"
        case .failed: "fail"
        }
    }

    private func badge(for product: Product) -> String? {
        guard ProductIdentifiers.isYearly(product.id) else { return nil }
        return appString(localized: "paywall.bestValue", defaultValue: "Best Value")
    }

    private func trialText(for product: Product) -> String? {
        guard purchases.isEligibleForFreeTrial(product),
              let period = purchases.freeTrial(for: product) else { return nil }
        if ProductIdentifiers.isYearly(product.id), period.unit == .day {
            return bilingualString(
                korean: "\(period.value)일간 무료 체험",
                english: "\(period.value)-day free trial"
            )
        }
        let unit: String
        switch period.unit {
        case .day: unit = appString(localized: "period.day", defaultValue: "day")
        case .week: unit = appString(localized: "period.week", defaultValue: "week")
        case .month: unit = appString(localized: "period.month", defaultValue: "month")
        case .year: unit = appString(localized: "period.year", defaultValue: "year")
        @unknown default: return nil
        }
        return String(
            format: appString(localized: "paywall.freeTrial", defaultValue: "%d-%@ free trial"),
            period.value,
            unit
        )
    }

    private func savingsText(for product: Product) -> String? {
        guard ProductIdentifiers.isYearly(product.id),
              let percent = purchases.yearlySavingsPercent else { return nil }
        return bilingualString(korean: "\(percent)% 절약", english: "Save \(percent)%")
    }

    private func logPlanSelected(_ product: Product, isDefault: Bool) {
        analytics.planSelected(
            productId: product.id,
            source: source,
            price: product.price,
            currency: product.priceFormatStyle.currencyCode,
            isTrial: purchases.isEligibleForFreeTrial(product),
            isDefault: isDefault,
            previewTemplate: preview?.template.rawValue
        )
    }

    private var ctaTitle: String {
        guard let product = selectedProduct else { return "" }
        if purchases.isEligibleForFreeTrial(product),
           let period = purchases.freeTrial(for: product) {
            return bilingualString(
                korean: "\(period.value)\(periodUnit(period.unit)) 무료로 시작",
                english: "Start \(period.value)-\(periodUnit(period.unit)) free trial"
            )
        }
        switch ProductIdentifiers.Kind(productId: product.id) {
        case .yearly:
            return bilingualString(korean: "연 \(product.displayPrice)로 시작", english: "Start for \(product.displayPrice)/year")
        case .monthly:
            return bilingualString(korean: "월 \(product.displayPrice)로 시작", english: "Start for \(product.displayPrice)/month")
        case .lifetime:
            return bilingualString(korean: "\(product.displayPrice) 한 번 결제", english: "\(product.displayPrice) one-time purchase")
        case nil:
            return product.displayPrice
        }
    }

    private var ctaDetail: String? {
        guard let product = selectedProduct else { return nil }
        if purchases.isEligibleForFreeTrial(product) {
            if ProductIdentifiers.isYearly(product.id) {
                return bilingualString(
                    korean: "오늘 결제 없음 · 이후 연 \(product.displayPrice), 언제든 취소",
                    english: "No payment today · Then \(product.displayPrice)/year, cancel anytime"
                )
            }
            if product.id == ProductIdentifiers.monthly {
                return bilingualString(
                    korean: "오늘 결제 없음 · 이후 월 \(product.displayPrice), 언제든 취소",
                    english: "No payment today · Then \(product.displayPrice)/month, cancel anytime"
                )
            }
        }
        if product.id == ProductIdentifiers.lifetime {
            return appString(localized: "product.oneTimeNoRenewal", defaultValue: "Pay once · No subscription · Ad-free forever")
        }
        return nil
    }

    private func periodUnit(_ unit: Product.SubscriptionPeriod.Unit) -> String {
        switch unit {
        case .day: return bilingualString(korean: "일", english: "day")
        case .week: return bilingualString(korean: "주", english: "week")
        case .month: return bilingualString(korean: "개월", english: "month")
        case .year: return bilingualString(korean: "년", english: "year")
        @unknown default: return ""
        }
    }

    private static var photoQuickSampleState: PhotoQuickActionsActivityState {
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
            title: appString(localized: "paywall.sampleRoutineTitle", defaultValue: "Daily routine"),
            anchorDate: nil
        )
    }
}

private struct TrialTimelineStep: View {
    let icon: String
    let tint: Color
    let title: String
    let detail: String
    let showsConnector: Bool

    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(tint)
                    .frame(width: 24, height: 24)
                    .background(tint.opacity(0.14), in: Circle())
                if showsConnector {
                    Rectangle()
                        .fill(palette.border)
                        .frame(width: 2, height: 18)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(palette.textPrimary)
                Text(detail)
                    .font(.caption2)
                    .foregroundStyle(palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct BenefitRow: View {
    let icon: String
    let title: String
    let detail: String?

    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon)
                .foregroundStyle(palette.accent)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(palette.textPrimary)
                if let detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(palette.textSecondary)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }
}

private struct ProductCard: View {
    let product: Product
    let isSelected: Bool
    let badge: String?
    let trialText: String?
    let savingsText: String?
    let onTap: () -> Void

    @Environment(\.palette) private var palette

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 14) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .foregroundStyle(isSelected ? palette.accent : palette.textTertiary)
                    .imageScale(.large)

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(title)
                            .font(.headline)
                            .foregroundStyle(palette.textPrimary)
                        if let badge {
                            Text(badge)
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(palette.accent, in: Capsule())
                                .foregroundStyle(palette.onPrimary)
                        }
                    }
                    if let trialText {
                        Text(trialText)
                            .font(.caption)
                            .foregroundStyle(palette.success)
                    }
                    if let savingsText {
                        Text(savingsText)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(palette.accent)
                    }
                    if let subtitle {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(palette.textTertiary)
                    }
                }

                Spacer(minLength: 0)
                Text(product.displayPrice)
                    .font(.headline)
                    .foregroundStyle(palette.textPrimary)
            }
            .padding(16)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(isSelected ? palette.accentSoft : palette.surface)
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
    }

    private var title: String {
        switch ProductIdentifiers.Kind(productId: product.id) {
        case .monthly: appString(localized: "product.monthly", defaultValue: "Monthly")
        case .yearly: appString(localized: "product.yearly", defaultValue: "Yearly")
        case .lifetime: appString(localized: "product.lifetime", defaultValue: "Lifetime")
        case nil: product.displayName
        }
    }

    private var subtitle: String? {
        if ProductIdentifiers.isYearly(product.id) {
            let monthly = product.price / 12
            let formatted = monthly.formatted(product.priceFormatStyle)
            return String(
                format: appString(localized: "product.perMonth", defaultValue: "%@ per month"),
                formatted
            )
        }
        if product.id == ProductIdentifiers.lifetime {
            return appString(localized: "product.oneTime", defaultValue: "One-time purchase")
        }
        return nil
    }
}
