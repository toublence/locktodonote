import Foundation

/// App Store product identifiers.
///
/// `yealy` is a typo that shipped and is now the live identifier — correcting
/// it would orphan every existing subscriber. The corrected spelling is queried
/// alongside it because the Flutter build did the same, so whichever one App
/// Store Connect actually holds will resolve.
public enum ProductIdentifiers {
    public static let monthly = "com.namslab.glancecard.monthly"
    public static let yearlyLegacy = "com.namslab.glancecard.yealy"
    public static let yearlyCorrected = "com.namslab.glancecard.yearly"
    public static let lifetime = "com.namslab.glancecard.lifetime"

    public static let yearlyValues: Set<String> = [yearlyLegacy, yearlyCorrected]

    /// Query order also drives paywall ordering.
    public static let all: [String] = [monthly, yearlyLegacy, yearlyCorrected, lifetime]
    public static let allSet = Set(all)

    public static func isYearly(_ id: String) -> Bool { yearlyValues.contains(id) }
    public static func isSupported(_ id: String) -> Bool { allSet.contains(id) }

    /// Lifetime outranks yearly outranks monthly when several are held.
    public static func priority(_ id: String) -> Int {
        if id == lifetime { return 3 }
        if isYearly(id) { return 2 }
        if id == monthly { return 1 }
        return 0
    }

    public enum Kind: Sendable {
        case monthly
        case yearly
        case lifetime

        public init?(productId: String) {
            if productId == ProductIdentifiers.monthly { self = .monthly }
            else if ProductIdentifiers.isYearly(productId) { self = .yearly }
            else if productId == ProductIdentifiers.lifetime { self = .lifetime }
            else { return nil }
        }
    }
}

/// User access tier separating free usage, ad-supported 24h Pro access,
/// remaining legacy starter trials, StoreKit introductory trials, and paid Pro.
public enum UserAccessTier: String, Equatable, Sendable {
    case free
    case adPass
    case starterTrial
    case storeKitFreeTrial
    case paidPro
}

/// The Pro state the app trusts. Derived from StoreKit, never from a local flag
/// alone — a cached `isPro` is a fallback for offline launches only.
///
/// Feature access (`hasProFeatures`) and ad removal (`hasAdFreeAccess`) are
/// deliberately separate: Rewarded Ad Pass grants full Pro features for 24 hours
/// while keeping the free App Open Ad policy intact.
public struct Entitlement: Equatable, Sendable {
    /// Verified StoreKit entitlement (monthly, yearly, lifetime, or StoreKit intro free trial).
    public var isPro: Bool
    public var productId: String?
    public var purchasedAt: Date?
    public var expirationDate: Date?
    public var source: String
    /// True when the active StoreKit subscription is currently in its introductory free trial.
    public var isStoreKitFreeTrial: Bool = false

    /// Legacy one-time 24-hour preview. Kept read-only for upgrading users whose
    /// window has not yet ended; no longer newly granted.
    public var temporaryTrialActive: Bool
    public var temporaryTrialExpiresAt: Date? = nil
    /// Legacy 7-day starter trial from earlier builds. Preserved for existing
    /// users until their stored expiry; never granted to new installs.
    public var starterTrialActive: Bool = false
    public var starterTrialExpiresAt: Date? = nil
    /// Rewarded Ad 24-hour global Pass (legacy). Read-only for existing users
    /// who already hold an unexpired pass; no longer newly granted.
    public var adPassActive: Bool = false
    public var adPassExpiresAt: Date? = nil
    /// Active per-template Rewarded Ad Passes keyed by `LockScreenTemplate.adPassKey`.
    /// Unlocks ONLY the specific template(s) listed here — never other templates or Pro features.
    public var unlockedTemplates: [LockScreenTemplate: Date] = [:]

    public static let none = Entitlement(
        isPro: false,
        productId: nil,
        purchasedAt: nil,
        expirationDate: nil,
        source: "",
        temporaryTrialActive: false
    )

    public init(
        isPro: Bool,
        productId: String?,
        purchasedAt: Date?,
        expirationDate: Date?,
        source: String,
        temporaryTrialActive: Bool = false,
        isStoreKitFreeTrial: Bool = false,
        starterTrialActive: Bool = false,
        starterTrialExpiresAt: Date? = nil,
        adPassActive: Bool = false,
        adPassExpiresAt: Date? = nil,
        temporaryTrialExpiresAt: Date? = nil,
        unlockedTemplates: [LockScreenTemplate: Date] = [:]
    ) {
        self.isPro = isPro
        self.productId = productId
        self.purchasedAt = purchasedAt
        self.expirationDate = expirationDate
        self.source = source
        self.isStoreKitFreeTrial = isStoreKitFreeTrial
        self.temporaryTrialActive = temporaryTrialActive
        self.temporaryTrialExpiresAt = temporaryTrialExpiresAt
        self.starterTrialActive = starterTrialActive
        self.starterTrialExpiresAt = starterTrialExpiresAt
        self.adPassActive = adPassActive
        self.adPassExpiresAt = adPassExpiresAt
        self.unlockedTemplates = unlockedTemplates
    }

    public var kind: ProductIdentifiers.Kind? {
        productId.flatMap(ProductIdentifiers.Kind.init(productId:))
    }

    /// True if the user holds a verified paid purchase, active subscription, or active StoreKit free trial.
    public var hasPaidEntitlement: Bool { isPro }

    /// True if an existing legacy starter trial is still running (superseded by Paid Pro).
    public var hasStarterTrial: Bool { starterTrialActive && !isPro }

    /// True if a 24-hour Rewarded Ad Pass is currently active (superseded by Paid Pro / Starter Trial).
    public var hasAdPass: Bool { adPassActive && !isPro && !starterTrialActive }

    /// True if the user can use all Pro features (Paid Pro, StoreKit Trial, Starter Trial, or Ad Pass).
    public var hasProFeatures: Bool { isPro || starterTrialActive || adPassActive }

    /// True if all ads (App Open and Rewarded prompts) must be completely suppressed.
    /// Paid Pro, StoreKit free trials, and remaining legacy Starter Trials are ad-free.
    /// Rewarded Ad Pass does NOT grant ad-free access.
    public var hasAdFreeAccess: Bool { isPro || starterTrialActive }

    /// True when the user is eligible to watch a Rewarded Ad (for preloading).
    /// Paid Pro, StoreKit free trial, remaining Starter Trial, and remaining legacy
    /// global Ad Pass users never see rewarded ads.
    public var canWatchRewardedAd: Bool { !isPro && !starterTrialActive && !adPassActive }

    /// True when the user can watch a Rewarded Ad to unlock a specific template.
    public func canWatchRewardedAd(for template: LockScreenTemplate) -> Bool {
        guard template.supportsRewardedAdUnlock else { return false }
        guard !hasAdFreeAccess && !adPassActive else { return false }
        return unlockedTemplates[template.adPassKey] == nil
    }

    /// True if a specific Lock Screen template is currently unlocked for use.
    public func canUse(template: LockScreenTemplate) -> Bool {
        if template == .weeklyRoutine { return canUse(.weeklyRoutineTemplate) }
        if template == .calendarItems {
            return true
        }
        if hasProFeatures || temporaryTrialActive {
            return true
        }
        return unlockedTemplates[template.adPassKey] != nil
    }

    /// True if Photo Quick Actions expanded features (2–4 buttons, timers, goals,
    /// reminders, custom header) are unlocked via Pro, legacy global Ad Pass, or
    /// the `.photoQuickActions` per-template Ad Pass.
    public var canUsePhotoQuickActionsPro: Bool {
        hasProFeatures || unlockedTemplates[.photoQuickActions] != nil
    }

    /// True if at least one per-template Ad Pass is currently active (without full Pro).
    public var hasAnyTemplateAdPass: Bool {
        !hasProFeatures && !unlockedTemplates.isEmpty
    }

    public var accessTier: UserAccessTier {
        if isPro {
            return isStoreKitFreeTrial ? .storeKitFreeTrial : .paidPro
        }
        if starterTrialActive { return .starterTrial }
        if adPassActive || !unlockedTemplates.isEmpty { return .adPass }
        return .free
    }

    /// Analytics-safe label describing the user's current entitlement state.
    public var entitlementStateLabel: String {
        if isPro {
            if isStoreKitFreeTrial { return "storekit_trial" }
            switch kind {
            case .lifetime: return "paid_lifetime"
            case .yearly: return "paid_yearly"
            case .monthly: return "paid_monthly"
            case nil: return "paid_pro"
            }
        }
        if starterTrialActive { return "starter_trial" }
        if adPassActive { return "ad_pass" }
        if !unlockedTemplates.isEmpty { return "template_ad_pass" }
        if temporaryTrialActive { return "legacy_temp_trial" }
        return "free"
    }

    public func canUse(_ feature: ProFeature) -> Bool {
        if hasProFeatures { return true }
        if temporaryTrialActive, feature.unlockedByTemporaryTrial { return true }
        switch feature {
        case .memoTodoTemplate:
            return unlockedTemplates[.memoTodo] != nil
        case .dateTemplate:
            return unlockedTemplates[.dateTodo] != nil
        case .imageMemoTemplate, .imageTodoTemplate:
            return unlockedTemplates[.imageTodo] != nil
        case .ddayMemoTemplate:
            return unlockedTemplates[.ddayMemo] != nil
        case .photoQuickActionsTemplate, .photoQuickMultipleButtons, .photoQuickTimerMode,
             .photoQuickDailyGoal, .photoQuickReminder, .photoQuickHeader:
            return unlockedTemplates[.photoQuickActions] != nil
        case .focusProgressTemplate, .dailyMantraTemplate, .weeklyRoutineTemplate,
             .themes, .unlimitedShortcuts, .cardCustomization, .displayStyle,
             .smartLockScreen, .appleReminders, .advancedRepeat, .multipleLayoutProfiles:
            return false
        }
    }

    /// Earliest future expiration timestamp across every active entitlement source,
    /// used by WidgetKit timelines and background refresh scheduling.
    public func nextExpirationDate(after now: Date = Date()) -> Date? {
        var candidates: [Date] = [
            isPro ? expirationDate : nil,
            starterTrialActive ? starterTrialExpiresAt : nil,
            adPassActive ? adPassExpiresAt : nil,
            temporaryTrialActive ? temporaryTrialExpiresAt : nil,
        ].compactMap { $0 }
        candidates.append(contentsOf: unlockedTemplates.values)
        return candidates
            .filter { $0 > now }
            .min()
    }

    // MARK: - Local cache (offline fallback)

    public init(cachedJSON: String?, now: Date = Date()) {
        guard
            let cachedJSON,
            let data = cachedJSON.data(using: .utf8),
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            self = .none
            return
        }
        let productId = object["productId"] as? String
        let expiration = FlutterDate.parse(object["expirationDate"] as? String)
        let expired = expiration.map { $0 <= now } ?? false
        let supported = productId.map(ProductIdentifiers.isSupported) ?? false
        let activePro = (object["isPro"] as? Bool ?? false) && supported && !expired
        self.init(
            isPro: activePro,
            productId: productId,
            purchasedAt: FlutterDate.parse(object["purchasedAt"] as? String),
            expirationDate: expiration,
            source: object["source"] as? String ?? "",
            isStoreKitFreeTrial: activePro && (object["isStoreKitFreeTrial"] as? Bool ?? false)
        )
    }

    public var cachedJSON: String? {
        var object: [String: Any] = ["isPro": isPro, "source": source]
        if let productId { object["productId"] = productId }
        if let purchasedAt { object["purchasedAt"] = FlutterDate.utcString(from: purchasedAt) }
        if let expirationDate { object["expirationDate"] = FlutterDate.utcString(from: expirationDate) }
        if isStoreKitFreeTrial { object["isStoreKitFreeTrial"] = true }
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
