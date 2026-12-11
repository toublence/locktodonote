import GoogleMobileAds
import SwiftUI
import UIKit

/// Bottom Anchored Adaptive Banner for free users (`ads.isBannerEligible`).
/// Automatically hides during onboarding, paywall, photo picker, input sheets,
/// consent forms, and full-screen ad presentation.
struct AnchoredAdaptiveBannerView: View {
    @EnvironmentObject private var ads: AdService
    @EnvironmentObject private var analytics: AnalyticsService
    @Environment(\.palette) private var palette

    @State private var availableWidth: CGFloat = 0
    @State private var hasLoadedAd = false

    var body: some View {
        if ads.isBannerEligible {
            let effectiveWidth = max(320, availableWidth > 0 ? availableWidth : fallbackWindowWidth)
            let adSize = currentOrientationAnchoredAdaptiveBanner(width: effectiveWidth)

            VStack(spacing: 0) {
                if hasLoadedAd {
                    Divider()
                        .overlay(palette.border)
                }
                AnchoredAdaptiveBannerRepresentable(
                    adUnitID: AdPolicy.bannerUnitID,
                    adSize: adSize,
                    ads: ads,
                    analytics: analytics,
                    hasLoadedAd: $hasLoadedAd
                )
                .frame(width: adSize.size.width, height: hasLoadedAd ? adSize.size.height : 0)
                .clipped()
            }
            .frame(maxWidth: .infinity)
            .background(hasLoadedAd ? palette.background : Color.clear)
            .background(
                GeometryReader { proxy in
                    Color.clear
                        .onAppear {
                            if proxy.size.width > 0 {
                                availableWidth = proxy.size.width
                            }
                        }
                        .onChange(of: proxy.size.width) { newWidth in
                            if newWidth > 0 {
                                availableWidth = newWidth
                            }
                        }
                }
            )
            .accessibilityIdentifier("ads.anchoredAdaptiveBanner")
        }
    }

    private var fallbackWindowWidth: CGFloat {
        TopViewControllerResolver.activeAppWindow()?.bounds.width ?? 320
    }
}

private struct AnchoredAdaptiveBannerRepresentable: UIViewRepresentable {
    let adUnitID: String
    let adSize: AdSize
    let ads: AdService
    let analytics: AnalyticsService
    @Binding var hasLoadedAd: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(analytics: analytics, hasLoadedAd: $hasLoadedAd)
    }

    func makeUIView(context: Context) -> BannerView {
        let bannerView = BannerView(adSize: adSize)
        bannerView.adUnitID = adUnitID
        bannerView.rootViewController = TopViewControllerResolver.topMostViewController()
        bannerView.delegate = context.coordinator

        let coordinator = context.coordinator
        bannerView.paidEventHandler = { [weak coordinator] value in
            let amount = value.value.decimalValue
            let currency = value.currencyCode
            let precision = Int(value.precision.rawValue)
            Task { @MainActor in
                coordinator?.recordPaidEvent(
                    amount: amount,
                    currency: currency,
                    precision: precision
                )
            }
        }

        loadIfNeeded(bannerView, coordinator: context.coordinator)
        return bannerView
    }

    func updateUIView(_ bannerView: BannerView, context: Context) {
        if bannerView.rootViewController == nil {
            bannerView.rootViewController = TopViewControllerResolver.topMostViewController()
        }
        if abs(bannerView.adSize.size.width - adSize.size.width) > 1
            || abs(bannerView.adSize.size.height - adSize.size.height) > 1 {
            bannerView.adSize = adSize
        }
        if bannerView.adUnitID != adUnitID {
            bannerView.adUnitID = adUnitID
        }
        loadIfNeeded(bannerView, coordinator: context.coordinator)
    }

    private func loadIfNeeded(_ bannerView: BannerView, coordinator: Coordinator) {
        guard coordinator.shouldLoad(unitID: adUnitID, width: adSize.size.width) else { return }
        coordinator.beginRequest(unitID: adUnitID, width: adSize.size.width)
        ads.refreshMetaPrivacy()
        bannerView.load(Request())
    }

    @MainActor
    final class Coordinator: NSObject, BannerViewDelegate {
        private let analytics: AnalyticsService
        private let hasLoadedAd: Binding<Bool>
        private var loadedUnitID: String?
        private var loadedWidth: CGFloat = 0
        private var currentRequestId = UUID().uuidString
        private var lastAdapterName: String?

        init(analytics: AnalyticsService, hasLoadedAd: Binding<Bool>) {
            self.analytics = analytics
            self.hasLoadedAd = hasLoadedAd
        }

        func shouldLoad(unitID: String, width: CGFloat) -> Bool {
            loadedUnitID != unitID || abs(loadedWidth - width) > 1
        }

        func beginRequest(unitID: String, width: CGFloat) {
            loadedUnitID = unitID
            loadedWidth = width
            currentRequestId = UUID().uuidString
            lastAdapterName = nil
        }

        func recordPaidEvent(amount: Decimal, currency: String, precision: Int) {
            analytics.bannerAdPaid(
                requestId: currentRequestId,
                value: amount,
                currency: currency,
                precision: precision,
                adapterName: lastAdapterName
            )
        }

        func bannerViewDidReceiveAd(_ bannerView: BannerView) {
            let adapter = bannerView.responseInfo?.loadedAdNetworkResponseInfo?.adNetworkClassName
            lastAdapterName = adapter
            hasLoadedAd.wrappedValue = true
            analytics.bannerAdLoaded(requestId: currentRequestId, adapterName: adapter)
        }

        func bannerView(_ bannerView: BannerView, didFailToReceiveAdWithError error: Error) {
            let nsError = error as NSError
            hasLoadedAd.wrappedValue = false
            analytics.bannerAdLoadFailed(
                requestId: currentRequestId,
                errorCode: nsError.code,
                errorDomain: nsError.domain,
                reason: AdService.classifyAdError(nsError)
            )
        }

        func bannerViewDidRecordImpression(_ bannerView: BannerView) {
            let adapter = bannerView.responseInfo?.loadedAdNetworkResponseInfo?.adNetworkClassName ?? lastAdapterName
            lastAdapterName = adapter
            analytics.bannerAdImpression(requestId: currentRequestId, adapterName: adapter)
        }
    }
}
