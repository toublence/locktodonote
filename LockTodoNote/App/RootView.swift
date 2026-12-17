import StoreKit
import SwiftUI
import UIKit
import LockTodoNoteShared

struct RootView: View {
    @EnvironmentObject private var environment: AppEnvironment
    @EnvironmentObject private var themeStore: ThemeStore
    @EnvironmentObject private var ads: AdService
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.scenePhase) private var scenePhase

    @State private var selectedDestination: PrimaryDestination = .today
    @State private var adPassToastMessage: String?

    var body: some View {
        let palette = themeStore.palette(for: colorScheme)

        content(palette: palette)
            // RootView observes ThemeStore directly, so changing the picker
            // updates the whole app immediately instead of only after relaunch.
            .preferredColorScheme(themeStore.mode.colorScheme)
            #if DEBUG
            .overlay(alignment: .bottomLeading) {
                if DeviceQASupport.isEnabled, !ProcessInfo.processInfo.arguments.contains("-store-shot-seed") { DeviceQADiagnosticsView() }
            }
            #endif
            .overlay {
                if environment.paywallRequest == nil && !environment.isProInfoPresented && !ads.isPaywallActive {
                    RewardedAdOverlayView()
                        .environment(\.palette, palette)
                }
            }
            .overlay {
                if ads.isAppOpenLoadingCoverVisible {
                    AppOpenLoadingCoverView()
                }
            }
            .tint(palette.accent)
            .environment(\.palette, palette)
            .background(palette.background)
            .safeAreaInset(edge: .top, spacing: 0) {
                StorageWarningBanner()
                    .environment(\.palette, palette)
            }
            .onChange(of: selectedDestination) { destination in
                ads.setSettingsOrPermissionActive(destination == .settings)
            }
            .onChange(of: ads.adPassGrantNotification) { notification in
                guard let notification else { return }
                // Paywall handles its own confirmation when open; RootView handles direct Settings/Today/Template grants.
                guard environment.paywallRequest == nil && !ads.isPaywallActive else { return }
                let templateName = notification.template.displayName
                let durationText = AdPassTimeFormatter.durationLabel
                adPassToastMessage = notification.restoredPreferences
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
                appString(localized: "adPass.templateGrantedTitle", defaultValue: "Template unlocked"),
                isPresented: Binding(
                    get: { adPassToastMessage != nil },
                    set: { if !$0 { adPassToastMessage = nil } }
                )
            ) {
                Button(appString(localized: "common.ok", defaultValue: "OK")) { adPassToastMessage = nil }
            } message: {
                Text(adPassToastMessage ?? "")
            }
            .sheet(item: $environment.quickAddRequest) { request in
                QuickAddSheet(mode: request.mode, date: request.date, source: request.source)
                    .environment(\.palette, palette)
            }
            .sheet(item: $environment.paywallRequest) { request in
                PaywallView(source: request.source)
                    .environment(\.palette, palette)
            }
            .sheet(item: $environment.memoEditorRequest) { card in
                MemoEditorSheet(card: card)
                    .environment(\.palette, palette)
            }
            .alert(
                bilingualString(
                    korean: "빠른 추가를 자주 사용하시나요?",
                    english: "Enjoying Quick Add?"
                ),
                isPresented: $environment.showShortcutLimitPrompt
            ) {
                Button(bilingualString(korean: "Pro 보기", english: "View Pro")) {
                    environment.offerPaywallForShortcutLimit()
                }
                Button(bilingualString(korean: "나중에", english: "Later"), role: .cancel) {}
            } message: {
                Text(bilingualString(
                    korean: "Pro에서는 횟수 제한 없이 사용할 수 있어요.",
                    english: "With Pro, you can add without limits."
                ))
            }
            .confirmationDialog(
                bilingualString(korean: "언제 오늘 할 일을 알려드릴까요?", english: "When should we remind you about today's tasks?"),
                isPresented: $environment.showReminderSuggestion,
                titleVisibility: .visible
            ) {
                Button(bilingualString(korean: "아침 8시", english: "8:00 AM")) {
                    Task { await environment.enableSuggestedReminder(morning: true) }
                }
                Button(bilingualString(korean: "저녁 9시", english: "9:00 PM")) {
                    Task { await environment.enableSuggestedReminder(morning: false) }
                }
                Button(appString(localized: "common.notNow", defaultValue: "Not now"), role: .cancel) {
                    environment.dismissReminderSuggestion()
                }
            }
            .alert(
                environment.deepLinkError ?? "",
                isPresented: Binding(
                    get: { environment.deepLinkError != nil },
                    set: { if !$0 { environment.deepLinkError = nil } }
                )
            ) {
                Button(appString(localized: "common.ok", defaultValue: "OK")) {
                    environment.deepLinkError = nil
                }
            }
            .onChange(of: environment.pendingDeepLink) { _ in
                routePendingDeepLink()
            }
            // A sheet opened under the app open ad would lose its keyboard
            // focus, so links opened with the app wait for the ad to finish.
            .onChange(of: ads.isAppOpenInProgress) { _ in
                routePendingDeepLink()
            }
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                environment.refreshFromBackgroundWork()
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                environment.refreshFromBackgroundWork()
            }
            .onChange(of: scenePhase) { phase in
                guard phase == .active else {
                    return
                }
                Task { await prepareAdvertisingIfPossible() }
                // Returning from an external capture or completion is a core
                // interaction, not an opportunity for an automatic review prompt.
            }
            .fullScreenCover(isPresented: $environment.needsOnboarding) {
                OnboardingView { skipped in
                    environment.completeOnboarding(skipped: skipped)
                }
                    .environment(\.palette, palette)
            }
            .task(id: ads.eligibilityRevision) {
                await prepareAdvertisingIfPossible()
            }
    }

    private func content(palette: AppPalette) -> some View {
        AppShellView(selection: $selectedDestination)
    }

    private func routePendingDeepLink() {
        guard let link = environment.pendingDeepLink, !ads.isAppOpenInProgress else { return }
        route(link)
        environment.pendingDeepLink = nil
    }

    private func route(_ link: DeepLink) {
        switch link {
        case .quickMemo:
            selectedDestination = .today
            environment.requestQuickAdd(.memo, source: link.source ?? "app")
        case .quickTodo:
            selectedDestination = .today
            environment.requestQuickAdd(.todo, source: link.source ?? "app")
        case .dashboard:
            selectedDestination = .today
        case .card(let id):
            selectedDestination = .calendar
            environment.openCard(id: id)
        }
    }

    @MainActor
    private func prepareAdvertisingIfPossible() async {
        guard scenePhase == .active else { return }
        await ads.prepareIfNeeded()
    }
}

enum QuickAddMode: String, Identifiable {
    case todo
    case memo

    var id: String { rawValue }
}
