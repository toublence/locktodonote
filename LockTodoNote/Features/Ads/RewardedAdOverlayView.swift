import SwiftUI

/// Non-modal overlay for Rewarded Ad loading and failure states.
///
/// Rendered via `.overlay` instead of a UIKit `.alert` or `.sheet` so that
/// when the ad finishes loading, `TopViewControllerResolver` never encounters
/// a dismissing alert/sheet transition collision that would cause zero impressions.
struct RewardedAdOverlayView: View {
    var screenToken: UUID? = nil

    @EnvironmentObject private var ads: AdService
    @Environment(\.palette) private var palette

    var body: some View {
        Group {
            switch ads.rewardedUIState {
            case .hidden:
                EmptyView()
            case .loading:
                overlayBackdrop {
                    VStack(spacing: 16) {
                        ProgressView()
                            .controlSize(.large)
                            .tint(palette.accent)
                        VStack(spacing: 6) {
                            Text(appString(localized: "ad.rewarded.loading.title", defaultValue: "Loading ad"))
                                .font(.headline)
                                .foregroundStyle(palette.textPrimary)
                                .multilineTextAlignment(.center)
                            Text(appString(localized: "ad.rewarded.loading.message", defaultValue: "Preparing your ad."))
                                .font(.subheadline)
                                .foregroundStyle(palette.textSecondary)
                                .multilineTextAlignment(.center)
                        }
                        Button(role: .cancel) {
                            ads.cancelRewardedAd(screenToken: nil, reason: "user_cancelled")
                        } label: {
                            Text(appString(localized: "common.cancel", defaultValue: "Cancel"))
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .frame(height: 44)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("rewardedAd.cancel")
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("rewardedAd.loadingOverlay")
                }
            case .failed:
                overlayBackdrop {
                    VStack(spacing: 16) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.title2)
                            .foregroundStyle(palette.warning)
                        VStack(spacing: 6) {
                            Text(appString(localized: "ad.rewarded.failed.title", defaultValue: "Couldn't load ad"))
                                .font(.headline)
                                .foregroundStyle(palette.textPrimary)
                                .multilineTextAlignment(.center)
                            Text(appString(localized: "ad.rewarded.failed.message", defaultValue: "Please try again in a moment."))
                                .font(.subheadline)
                                .foregroundStyle(palette.textSecondary)
                                .multilineTextAlignment(.center)
                        }
                        HStack(spacing: 10) {
                            Button {
                                ads.dismissRewardedFailureUI()
                            } label: {
                                Text(appString(localized: "common.close", defaultValue: "Close"))
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityIdentifier("rewardedAd.close")

                            Button {
                                ads.retryRewardedAd(screenToken: screenToken)
                            } label: {
                                Text(appString(localized: "common.retry", defaultValue: "Try again"))
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(palette.accent)
                            .accessibilityIdentifier("rewardedAd.retry")
                        }
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("rewardedAd.failedOverlay")
                }
            }
        }
        .animation(.easeInOut(duration: 0.2), value: ads.rewardedUIState)
    }

    private func overlayBackdrop<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        ZStack {
            Color.black.opacity(0.42)
                .ignoresSafeArea()
            content()
                .padding(22)
                .frame(maxWidth: 320)
                .background(palette.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .stroke(palette.border, lineWidth: 1)
                )
                .shadow(color: .black.opacity(0.2), radius: 20, y: 8)
                .padding(.horizontal, 24)
        }
    }
}
