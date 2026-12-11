#if targetEnvironment(simulator) && canImport(StoreKitTest)
import FirebaseAnalytics
import Foundation
import StoreKit
import StoreKitTest
import Testing

@testable import LockTodoNote
@testable import LockTodoNoteShared

/// End-to-end StoreKit 2 verification using Xcode's local SKTestSession:
/// - Yearly 7-day introductory free trial eligibility (eligible vs ineligible)
/// - Free trial start (ad-free + Pro features unlocked)
/// - Trial -> paid subscription conversion
/// - Subscription cancellation (`willAutoRenew == false`) & expiration back to Free
/// - Existing purchase restoration & Paid priority over 24h Rewarded Ad Pass
@Suite("StoreKit 7-day free trial lifecycle", .serialized)
@MainActor
struct StoreKitFreeTrialTests {
    private static let subscriptionGroupID = "21482901"

    private func writeStoreKitConfig() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("LockTodoNote-Trial-\(UUID().uuidString).storekit")
        let document: [String: Any] = [
            "identifier": UUID().uuidString,
            "nonRenewingSubscriptions": [],
            "products": [
                [
                    "displayPrice": "19.99",
                    "familyShareable": false,
                    "internalID": "10000001",
                    "localizations": [[
                        "description": "Lifetime Pro access",
                        "displayName": "Pro Lifetime",
                        "locale": "en_US",
                    ]],
                    "productID": ProductIdentifiers.lifetime,
                    "referenceName": "Pro Lifetime",
                    "type": "NonConsumable",
                ],
            ],
            "settings": [
                "_failTransactionsEnabled": false,
                "_locale": "en_US",
                "_storefront": "USA",
                "_storeKitErrors": [],
            ],
            "subscriptionGroups": [
                [
                    "id": Self.subscriptionGroupID,
                    "localizations": [],
                    "name": "LockTodoNote Pro",
                    "subscriptions": [
                        [
                            "adHocOffers": [],
                            "codeOffers": [],
                            "displayPrice": "2.99",
                            "familyShareable": false,
                            "groupNumber": 1,
                            "internalID": "20000001",
                            "introductoryOffer": NSNull(),
                            "localizations": [[
                                "description": "Monthly Pro subscription",
                                "displayName": "Pro Monthly",
                                "locale": "en_US",
                            ]],
                            "productID": ProductIdentifiers.monthly,
                            "recurringSubscriptionPeriod": "P1M",
                            "referenceName": "Pro Monthly",
                            "subscriptionGroupID": Self.subscriptionGroupID,
                            "type": "RecurringSubscription",
                        ],
                        [
                            "adHocOffers": [],
                            "codeOffers": [],
                            "displayPrice": "14.99",
                            "familyShareable": false,
                            "groupNumber": 2,
                            "internalID": "20000002",
                            "introductoryOffer": [
                                "internalID": "30000001",
                                "paymentMode": "free",
                                "subscriptionPeriod": "P1W",
                            ],
                            "localizations": [[
                                "description": "Yearly Pro subscription with 7-day free trial",
                                "displayName": "Pro Yearly",
                                "locale": "en_US",
                            ]],
                            "productID": ProductIdentifiers.yearlyLegacy,
                            "recurringSubscriptionPeriod": "P1Y",
                            "referenceName": "Pro Yearly",
                            "subscriptionGroupID": Self.subscriptionGroupID,
                            "type": "RecurringSubscription",
                        ],
                    ],
                ],
            ],
            "version": ["major": 3, "minor": 0],
        ]
        try JSONSerialization.data(withJSONObject: document).write(to: url, options: .atomic)
        return url
    }

    private func waitForCondition(
        attempts: Int = 30,
        _ condition: @MainActor () async -> Bool
    ) async throws {
        for _ in 0..<attempts {
            if await condition() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    @Test @available(iOS 17.2, *)
    func yearlyFreeTrialStartConversionCancellationExpirationAndIneligibility() async throws {
        let suite = "test.storekit.trial.\(UUID().uuidString)"
        let store = AppGroupStore(suiteName: suite)
        let configURL = try writeStoreKitConfig()
        Analytics.setAnalyticsCollectionEnabled(false)
        defer {
            Analytics.setAnalyticsCollectionEnabled(true)
            store.defaults?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: configURL)
        }

        let session = try SKTestSession(contentsOf: configURL)
        session.disableDialogs = true
        session.clearTransactions()
        defer { session.clearTransactions() }

        let service = PurchaseService(store: store)
        await service.loadProducts()

        // 1) Product loading & eligibility: only Yearly has the 7-day free trial, and fresh user is eligible.
        let yearly = try #require(service.yearlyProduct)
        let monthly = try #require(service.monthlyProduct)
        let lifetime = try #require(service.lifetimeProduct)
        #expect(yearly.id == ProductIdentifiers.yearlyLegacy)
        #expect(service.freeTrial(for: yearly)?.unit == .week)
        #expect(service.freeTrial(for: yearly)?.value == 1)
        #expect(service.isEligibleForFreeTrial(yearly))
        #expect(!service.isEligibleForFreeTrial(monthly))
        #expect(!service.isEligibleForFreeTrial(lifetime))

        // 2) Start StoreKit 7-day free trial.
        let trialTx = try await session.buyProduct(identifier: ProductIdentifiers.yearlyLegacy)
        await trialTx.finish()

        try await waitForCondition {
            await service.refreshEntitlement()
            return service.hasPaidEntitlement && service.isStoreKitFreeTrial
        }

        #expect(service.hasProFeatures)
        #expect(service.hasPaidEntitlement)
        #expect(service.isStoreKitFreeTrial)
        #expect(service.hasAdFreeAccess, "StoreKit free trial users must be completely ad-free")
        #expect(!service.canWatchRewardedAd, "StoreKit free trial users must not see rewarded ad prompts")
        #expect(service.entitlement.accessTier == .storeKitFreeTrial)
        #expect(service.entitlement.entitlementStateLabel == "storekit_trial")
        #expect(service.subscriptionWillAutoRenew == true)

        // 3) Convert trial -> paid yearly renewal.
        try session.forceRenewalOfSubscription(productIdentifier: ProductIdentifiers.yearlyLegacy)
        try await waitForCondition {
            await service.refreshEntitlement()
            return service.hasPaidEntitlement && !service.isStoreKitFreeTrial
        }

        #expect(service.hasProFeatures)
        #expect(service.hasPaidEntitlement)
        #expect(!service.isStoreKitFreeTrial, "After renewal, subscription must convert from free trial to paid")
        #expect(service.hasAdFreeAccess)
        #expect(service.entitlement.accessTier == .paidPro)
        #expect(service.entitlement.entitlementStateLabel == "paid_yearly")

        // 4) Cancel auto-renewal while subscription is still active.
        let activeTransactions = session.allTransactions()
        let latestTxID = try #require(activeTransactions.map(\.identifier).max())
        try session.disableAutoRenewForTransaction(identifier: latestTxID)
        try await waitForCondition {
            await service.refreshEntitlement()
            return service.subscriptionWillAutoRenew == false
        }
        #expect(service.hasPaidEntitlement, "Cancelled subscription keeps access until expirationDate")
        #expect(service.subscriptionWillAutoRenew == false)

        // 5) Expire subscription -> returns cleanly to Free, and 7-day trial is no longer eligible.
        try session.expireSubscription(productIdentifier: ProductIdentifiers.yearlyLegacy)
        try await waitForCondition {
            await service.refreshEntitlement()
            return !service.hasPaidEntitlement
        }

        #expect(!service.hasPaidEntitlement)
        #expect(!service.hasProFeatures)
        #expect(!service.hasAdFreeAccess)
        #expect(service.canWatchRewardedAd, "Expired user can use 24h Rewarded Ad Pass again")
        #expect(service.entitlement.accessTier == .free)

        await service.refreshIntroOfferEligibility()
        #expect(!service.isEligibleForFreeTrial(yearly), "User who already used the 7-day trial must not see trial eligibility again")
    }

    @Test @available(iOS 17.2, *)
    func restoreAndPaidEntitlementSupersedeActiveAdPassWhilePreservingLegacyStarterTrial() async throws {
        let suite = "test.storekit.restore.\(UUID().uuidString)"
        let store = AppGroupStore(suiteName: suite)
        let configURL = try writeStoreKitConfig()
        Analytics.setAnalyticsCollectionEnabled(false)
        defer {
            Analytics.setAnalyticsCollectionEnabled(true)
            store.defaults?.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: configURL)
        }

        let session = try SKTestSession(contentsOf: configURL)
        session.disableDialogs = true
        session.clearTransactions()
        defer { session.clearTransactions() }

        let service = PurchaseService(store: store)
        // Fresh install must NOT auto-grant legacy 7-day Starter Trial.
        #expect(!service.hasStarterTrial)
        #expect(!service.hasProFeatures)

        // Grant a per-template Rewarded Ad Pass for D-Day: unlocks ONLY D-Day, keeps ads active.
        let grantOutcome = service.grantTemplateAdPass(for: .ddayMemo, rewardToken: "sk-test-token-1")
        if case .granted = grantOutcome {
            // expected
        } else {
            Issue.record("Expected template Ad Pass grant, got \(grantOutcome)")
        }
        #expect(service.canUse(template: .ddayMemo))
        #expect(!service.canUse(template: .memoTodo), "Unlocking D-Day must NOT unlock Memo+Todo")
        #expect(!service.hasProFeatures, "Template pass must NOT unlock global Pro features")
        #expect(!service.hasAdFreeAccess, "Template pass must keep App Open Ad policy")

        // Purchase Lifetime & restore -> Paid Pro unlocks everything and removes all ads.
        let lifetimeTx = try await session.buyProduct(identifier: ProductIdentifiers.lifetime)
        await lifetimeTx.finish()

        #expect(await service.restore() == .restored)
        #expect(service.hasPaidEntitlement)
        #expect(service.hasProFeatures)
        #expect(service.canUse(template: .memoTodo))
        #expect(service.hasAdFreeAccess)
        #expect(!service.canWatchRewardedAd(for: .ddayMemo), "Paid users must NEVER see rewarded ads")
        #expect(service.entitlement.productId == ProductIdentifiers.lifetime)

        // Relaunch preserves paid entitlement.
        let relaunched = PurchaseService(store: store)
        #expect(relaunched.hasPaidEntitlement)
        #expect(relaunched.hasAdFreeAccess)
    }
}
#endif
