import LockTodoNoteShared
import SwiftUI

/// Formatter and duration helpers matching `RewardedAdPassPolicy` automatically:
/// - Debug builds: 1 minute (60s), ticks every 1 second, displays seconds.
/// - Release builds: 24 hours (86,400s), ticks every 60 seconds, displays hours & minutes.
enum AdPassTimeFormatter {
    static var tickInterval: TimeInterval {
        RewardedAdPassPolicy.isDebugShortDuration ? 1 : 60
    }

    static var durationLabel: String {
        if RewardedAdPassPolicy.isDebugShortDuration {
            return appString(localized: "adPass.duration.debug1m", defaultValue: "1 min")
        }
        return appString(localized: "adPass.duration.release24h", defaultValue: "24 hours")
    }

    static var watchTemplateCTA: String {
        if RewardedAdPassPolicy.isDebugShortDuration {
            return appString(localized: "adPass.templateWatchCTA.debug1m", defaultValue: "Watch an ad for 1 min")
        }
        return appString(localized: "adPass.templateWatchCTA.release24h", defaultValue: "Watch an ad for 24 hours")
    }

    static var watchTemplateRenewCTA: String {
        if RewardedAdPassPolicy.isDebugShortDuration {
            return appString(localized: "adPass.templateRenewCTA.debug1m", defaultValue: "Watch an ad to renew (1 min)")
        }
        return appString(localized: "adPass.templateRenewCTA.release24h", defaultValue: "Watch an ad to renew (24h)")
    }

    static func remaining(_ remaining: TimeInterval) -> String {
        if RewardedAdPassPolicy.isDebugShortDuration {
            let totalSeconds = max(1, Int(ceil(remaining)))
            let minutes = totalSeconds / 60
            let seconds = totalSeconds % 60
            if minutes > 0 {
                return String(
                    format: appString(localized: "adPass.remainingMinutesSeconds", defaultValue: "%1$@m %2$@s left"),
                    locale: appLocale(),
                    String(minutes),
                    String(seconds)
                )
            }
            return String(
                format: appString(localized: "adPass.remainingSeconds", defaultValue: "%1$@s left"),
                locale: appLocale(),
                String(seconds)
            )
        }
        return remainingHoursMinutes(remaining)
    }

    static func remainingHoursMinutes(_ remaining: TimeInterval) -> String {
        let clamped = max(60, remaining)
        let totalMinutes = Int(clamped / 60)
        let hours = totalMinutes / 60
        let minutes = totalMinutes % 60
        if hours > 0 && minutes > 0 {
            return String(
                format: appString(localized: "adPass.remainingHoursMinutes", defaultValue: "%1$@h %2$@m left"),
                locale: appLocale(),
                String(hours),
                String(minutes)
            )
        }
        if hours > 0 {
            return String(
                format: appString(localized: "trial.hoursLeft", defaultValue: "%1$@h left"),
                locale: appLocale(),
                String(hours)
            )
        }
        return String(
            format: appString(localized: "trial.minutesLeft", defaultValue: "%1$@m left"),
            locale: appLocale(),
            String(max(1, minutes))
        )
    }

    static func remainingShort(_ remaining: TimeInterval) -> String {
        Self.remaining(remaining)
    }
}

/// While a per-template Ad Pass, legacy global Ad Pass, or legacy Starter Trial runs:
/// displays remaining time (1s cadence in Debug, 60s cadence in Release) and direct
/// entry to Paid Pro. Never shown to Paid Pro or StoreKit Free Trial users.
struct ProTrialBanner: View {
    @EnvironmentObject private var purchases: PurchaseService
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.palette) private var palette

    var body: some View {
        if !Self.hiddenForStoreShots && !purchases.hasPaidEntitlement {
            TimelineView(.periodic(from: .now, by: AdPassTimeFormatter.tickInterval)) { context in
                if let remaining = purchases.adPassTimeRemaining(at: context.date) {
                    bannerRow(
                        icon: "play.rectangle.fill",
                        text: String(
                            format: appString(localized: "adPass.bannerTitle", defaultValue: "Ad Pass active · %1$@"),
                            locale: appLocale(),
                            AdPassTimeFormatter.remainingHoursMinutes(remaining)
                        ),
                        source: "ad_pass_banner"
                    )
                } else if let firstActive = purchases.activeTemplatePasses(at: context.date).first {
                    let allActive = purchases.activeTemplatePasses(at: context.date)
                    let name = firstActive.template.compactDisplayName
                    let extra = allActive.count > 1 ? " +\(allActive.count - 1)" : ""
                    bannerRow(
                        icon: "play.rectangle.fill",
                        text: String(
                            format: appString(localized: "adPass.templateBannerTitle", defaultValue: "%1$@ active · %2$@"),
                            locale: appLocale(),
                            name + extra,
                            AdPassTimeFormatter.remaining(firstActive.remainingSeconds)
                        ),
                        source: "ad_pass_banner"
                    )
                } else if let remaining = purchases.trialTimeRemaining {
                    bannerRow(
                        icon: "gift.fill",
                        text: String(
                            format: appString(localized: "trial.title", defaultValue: "Pro free trial · %1$@"),
                            locale: appLocale(),
                            Self.legacyTrialLeft(remaining)
                        ),
                        source: "trial_banner"
                    )
                }
            }
        }
    }

    private func bannerRow(icon: String, text: String, source: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(palette.accent)
            Text(text)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(palette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 4)
            Button {
                environment.requestPaywall(source: source)
            } label: {
                Text(appString(localized: "trial.seePro", defaultValue: "See Pro"))
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(palette.accent, in: Capsule())
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(palette.accentSoft, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .onTapGesture { environment.requestPaywall(source: source) }
    }

    private static var hiddenForStoreShots: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-store-shot-seed")
        #else
        false
        #endif
    }

    private static func legacyTrialLeft(_ remaining: TimeInterval) -> String {
        let hours = Int(remaining / 3600)
        if hours >= 24 {
            let days = hours / 24, rest = hours % 24
            return String(format: appString(localized: "trial.daysLeft", defaultValue: "%1$@d %2$@h left"), locale: appLocale(), String(describing: days), String(describing: rest))
        }
        return AdPassTimeFormatter.remainingHoursMinutes(remaining)
    }
}
