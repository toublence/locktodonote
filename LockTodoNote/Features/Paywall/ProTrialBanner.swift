import SwiftUI

/// While a free trial runs: how long is left, and the way to keep Pro.
struct ProTrialBanner: View {
    @EnvironmentObject private var purchases: PurchaseService
    @EnvironmentObject private var environment: AppEnvironment
    @Environment(\.palette) private var palette

    var body: some View {
        if !Self.hiddenForStoreShots, let remaining = purchases.trialTimeRemaining {
            // One slim line: what is running, how long is left, and the way in.
            HStack(spacing: 8) {
                Image(systemName: "gift.fill")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(palette.accent)
                Text(String(format: appString(localized: "trial.title", defaultValue: "Pro free trial · %1$@"), locale: appLocale(), String(describing: Self.left(remaining))))
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(palette.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 4)
                Button {
                    environment.requestPaywall(source: "trial_banner")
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
            .onTapGesture { environment.requestPaywall(source: "trial_banner") }
        }
    }

    private static var hiddenForStoreShots: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("-store-shot-seed")
        #else
        false
        #endif
    }

    private static func left(_ remaining: TimeInterval) -> String {
        let hours = Int(remaining / 3600)
        if hours >= 24 {
            let days = hours / 24, rest = hours % 24
            return String(format: appString(localized: "trial.daysLeft", defaultValue: "%1$@d %2$@h left"), locale: appLocale(), String(describing: days), String(describing: rest))
        }
        if hours > 0 { return String(format: appString(localized: "trial.hoursLeft", defaultValue: "%1$@h left"), locale: appLocale(), String(describing: hours)) }
        let minutes = max(1, Int(remaining / 60))
        return String(format: appString(localized: "trial.minutesLeft", defaultValue: "%1$@m left"), locale: appLocale(), String(describing: minutes))
    }
}
