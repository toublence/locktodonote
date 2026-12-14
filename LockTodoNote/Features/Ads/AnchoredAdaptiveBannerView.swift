import GoogleMobileAds
import SwiftUI
import UIKit

/// Bottom Anchored Adaptive Banner for free users (`ads.isBannerEligible`).
///
/// Mounted once across the primary content tabs (Today, Calendar, Automations) and
/// hidden on Settings, during inline keyboard editing, and during modal/full-screen
/// overlays without tearing down the underlying `BannerView`, avoiding duplicate
/// requests and preserving Show Rate.
struct AnchoredAdaptiveBannerView: View {
    var isTabEligible: Bool = true

    @EnvironmentObject private var ads: AdService
    @EnvironmentObject private var analytics: AnalyticsService
    @Environment(\.palette) private var palette

    @State private var availableWidth: CGFloat = 0
    @State private var hasLoadedAd = false

    private var isVisible: Bool {
        isTabEligible && !ads.isBannerVisuallySuppressed
    }

    var body: some View {
        if ads.isBannerEligible {
            let measuredWidth = availableWidth
            let effectiveWidth = max(320, measuredWidth > 0 ? measuredWidth : fallbackWindowWidth)
            let adSize = currentOrientationAnchoredAdaptiveBanner(width: effectiveWidth)
            let showsContainer = isVisible && hasLoadedAd

            VStack(spacing: 0) {
                if showsContainer {
                    Divider()
                        .overlay(palette.border)
                }
                AnchoredAdaptiveBannerRepresentable(
                    adUnitID: AdPolicy.bannerUnitID,
                    adSize: adSize,
                    isMeasured: measuredWidth > 0,
                    isVisible: isVisible,
                    ads: ads,
                    analytics: analytics,
                    hasLoadedAd: $hasLoadedAd
                )
                .frame(width: adSize.size.width, height: adSize.size.height)
                .frame(maxWidth: .infinity)
                .frame(height: showsContainer ? adSize.size.height : 0, alignment: .top)
                .clipped()
                .opacity(showsContainer ? 1 : 0)
                .allowsHitTesting(showsContainer)
            }
            .frame(maxWidth: .infinity)
            .background(showsContainer ? palette.background : Color.clear)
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
            .accessibilityIdentifier(showsContainer ? "ads.anchoredAdaptiveBanner" : "ads.anchoredAdaptiveBanner.hidden")
        }
    }

    private var fallbackWindowWidth: CGFloat {
        TopViewControllerResolver.activeAppWindow()?.bounds.width ?? 320
    }
}

private struct AnchoredAdaptiveBannerRepresentable: UIViewRepresentable {
    let adUnitID: String
    let adSize: AdSize
    let isMeasured: Bool
    let isVisible: Bool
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
        bannerView.isHidden = !isVisible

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
        if bannerView.isHidden == isVisible {
            bannerView.isHidden = !isVisible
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
        #if DEBUG
        if AdPolicy.qaPresentationBlocked { return }
        #endif
        guard isMeasured, isVisible else { return }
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
