import Foundation
#if canImport(Darwin)
import Darwin
#endif

/// Compile-time duration policy for per-template Rewarded Ad Passes.
///
/// - Debug builds: fixed 60 seconds (1 minute) for rapid QA verification.
/// - Release builds: fixed 86,400 seconds (24 hours) — cannot be overridden at runtime.
public enum RewardedAdPassPolicy {
    #if DEBUG
    public static let durationSeconds: TimeInterval = 60
    public static let isDebugShortDuration = true
    #else
    public static let durationSeconds: TimeInterval = 24 * 60 * 60
    public static let isDebugShortDuration = false
    #endif
}

/// Persistent per-template Rewarded Ad Pass store backed by the App Group so
/// the main app, Widget Extension, Live Activity, and App Intents evaluate the
/// exact same per-template unlock state and expiration timestamps.
public struct TemplateAdPassStore: Sendable {
    public enum Keys {
        public static let recordsJSON = "locktodonote.template_ad_passes.v1"
        public static let usedRewardTokens = "locktodonote.template_ad_passes.tokens.v1"
    }

    public struct Record: Codable, Equatable, Sendable {
        public let templateKey: String
        public var grantedAt: TimeInterval
        public var expiresAt: TimeInterval
        public var highWaterWallClock: TimeInterval
        public var grantMonotonicSeconds: TimeInterval
        public var grantBootID: String?
        public var grantCount: Int
        public var lastRewardToken: String
        public var expirationReported: Bool
    }

    public struct State: Equatable, Sendable {
        public let template: LockScreenTemplate
        public let isActive: Bool
        public let grantedAt: Date?
        public let expiresAt: Date?
        public let remainingSeconds: TimeInterval
        public let grantCount: Int
        public let wasEverGranted: Bool
        public let hasExpiredUnreported: Bool
        public let clockRollbackDetected: Bool
    }

    public let store: AppGroupStore

    public init(store: AppGroupStore = AppGroupStore()) {
        self.store = store
    }

    private func loadRecords() -> [String: Record] {
        guard let data = store.defaults?.data(forKey: Keys.recordsJSON),
              let decoded = try? JSONDecoder().decode([String: Record].self, from: data)
        else { return [:] }
        return decoded
    }

    private func saveRecords(_ records: [String: Record]) {
        guard let defaults = store.defaults,
              let data = try? JSONEncoder().encode(records)
        else { return }
        defaults.set(data, forKey: Keys.recordsJSON)
        defaults.synchronize()
    }

    private func loadUsedTokens() -> [String] {
        store.defaults?.stringArray(forKey: Keys.usedRewardTokens) ?? []
    }

    private func recordUsedToken(_ token: String) {
        guard let defaults = store.defaults else { return }
        var tokens = loadUsedTokens()
        tokens.append(token)
        if tokens.count > 100 {
            tokens = Array(tokens.suffix(100))
        }
        defaults.set(tokens, forKey: Keys.usedRewardTokens)
    }

    public func state(
        for template: LockScreenTemplate,
        at now: Date = Date(),
        monotonicNow: TimeInterval? = nil,
        bootID: String? = nil
    ) -> State {
        let canonical = template.adPassKey
        let records = loadRecords()
        guard let record = records[canonical.rawValue],
              record.grantedAt > 0,
              record.expiresAt > record.grantedAt
        else {
            return State(
                template: canonical,
                isActive: false,
                grantedAt: nil,
                expiresAt: nil,
                remainingSeconds: 0,
                grantCount: 0,
                wasEverGranted: false,
                hasExpiredUnreported: false,
                clockRollbackDetected: false
            )
        }

        let duration = record.expiresAt - record.grantedAt
        let maxAllowedDuration = max(duration, RewardedAdPassPolicy.durationSeconds)
        let clampedExpires = min(record.expiresAt, record.grantedAt + maxAllowedDuration)
        let wallNow = now.timeIntervalSince1970
        var effectiveNow = wallNow
        var rollbackDetected = false

        if wallNow < record.grantedAt - 10 {
            rollbackDetected = true
            effectiveNow = max(effectiveNow, max(record.grantedAt, record.highWaterWallClock))
        } else if record.highWaterWallClock > 0, wallNow < record.highWaterWallClock - 10 {
            rollbackDetected = true
            effectiveNow = max(effectiveNow, record.highWaterWallClock)
        }

        let currentBoot = bootID ?? RewardedAdPassStore.currentBootSessionUUID()
        let currentMonotonic = monotonicNow ?? RewardedAdPassStore.currentMonotonicSeconds()
        if let storedBoot = record.grantBootID,
           let currentBoot,
           storedBoot == currentBoot,
           record.grantMonotonicSeconds > 0,
           currentMonotonic >= record.grantMonotonicSeconds {
            let monotonicElapsed = currentMonotonic - record.grantMonotonicSeconds
            let monotonicWall = record.grantedAt + monotonicElapsed
            if monotonicWall > effectiveNow + 5 {
                rollbackDetected = true
                effectiveNow = max(effectiveNow, monotonicWall)
            }
        }

        let remaining = min(clampedExpires - record.grantedAt, max(0, clampedExpires - effectiveNow))
        let isActive = remaining > 0

        return State(
            template: canonical,
            isActive: isActive,
            grantedAt: Date(timeIntervalSince1970: record.grantedAt),
            expiresAt: Date(timeIntervalSince1970: clampedExpires),
            remainingSeconds: remaining,
            grantCount: record.grantCount,
            wasEverGranted: record.grantCount > 0,
            hasExpiredUnreported: !isActive && !record.expirationReported,
            clockRollbackDetected: rollbackDetected
        )
    }

    public func allStates(
        at now: Date = Date(),
        monotonicNow: TimeInterval? = nil,
        bootID: String? = nil
    ) -> [LockScreenTemplate: State] {
        let keys: [LockScreenTemplate] = [.photoQuickActions, .memoTodo, .dateTodo, .imageTodo, .ddayMemo]
        var result: [LockScreenTemplate: State] = [:]
        for key in keys {
            result[key] = state(for: key, at: now, monotonicNow: monotonicNow, bootID: bootID)
        }
        return result
    }

    public func activeTemplates(
        at now: Date = Date(),
        monotonicNow: TimeInterval? = nil,
        bootID: String? = nil
    ) -> [LockScreenTemplate: Date] {
        var result: [LockScreenTemplate: Date] = [:]
        for (template, s) in allStates(at: now, monotonicNow: monotonicNow, bootID: bootID) where s.isActive {
            if let expiresAt = s.expiresAt {
                result[template] = expiresAt
            }
        }
        return result
    }

    public func observeClock(now: Date = Date()) {
        var records = loadRecords()
        guard !records.isEmpty else { return }
        let wallNow = now.timeIntervalSince1970
        var changed = false
        for (key, var record) in records {
            if wallNow > record.highWaterWallClock, wallNow >= record.grantedAt {
                let capped = min(wallNow, record.expiresAt + 1)
                if capped > record.highWaterWallClock {
                    record.highWaterWallClock = capped
                    records[key] = record
                    changed = true
                }
            }
        }
        if changed {
            saveRecords(records)
        }
    }

    @discardableResult
    public func grant(
        for template: LockScreenTemplate,
        rewardToken: String,
        duration: TimeInterval = RewardedAdPassPolicy.durationSeconds,
        now: Date = Date(),
        monotonicNow: TimeInterval? = nil,
        bootID: String? = nil
    ) -> RewardedAdPassStore.GrantOutcome {
        let canonical = template.adPassKey
        guard canonical.supportsRewardedAdUnlock else {
            return .duplicateRewardToken
        }
        let trimmedToken = rewardToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else { return .duplicateRewardToken }

        if loadUsedTokens().contains(trimmedToken) {
            return .duplicateRewardToken
        }

        let current = state(for: canonical, at: now, monotonicNow: monotonicNow, bootID: bootID)
        if current.isActive, let expiresAt = current.expiresAt {
            return .alreadyActive(expiresAt: expiresAt)
        }

        var records = loadRecords()
        let previousCount = records[canonical.rawValue]?.grantCount ?? 0
        let nextCount = previousCount + 1
        let wallNow = now.timeIntervalSince1970
        let expires = wallNow + max(1, duration)
        let mono = monotonicNow ?? RewardedAdPassStore.currentMonotonicSeconds()
        let boot = bootID ?? RewardedAdPassStore.currentBootSessionUUID()

        records[canonical.rawValue] = Record(
            templateKey: canonical.rawValue,
            grantedAt: wallNow,
            expiresAt: expires,
            highWaterWallClock: wallNow,
            grantMonotonicSeconds: mono,
            grantBootID: boot,
            grantCount: nextCount,
            lastRewardToken: trimmedToken,
            expirationReported: false
        )
        recordUsedToken(trimmedToken)
        saveRecords(records)

        return .granted(
            isRenewal: nextCount > 1,
            expiresAt: Date(timeIntervalSince1970: expires),
            grantCount: nextCount
        )
    }

    public func markExpirationReported(for template: LockScreenTemplate) {
        let canonical = template.adPassKey
        var records = loadRecords()
        guard var record = records[canonical.rawValue], !record.expirationReported else { return }
        record.expirationReported = true
        records[canonical.rawValue] = record
        saveRecords(records)
    }
}

/// Persistent legacy 24-hour global Rewarded Ad Pass stored in the App Group.
/// Retained read-only so existing users with an active global pass keep their
/// remaining duration after updating to per-template passes.
public struct RewardedAdPassStore: Sendable {
    public static let passDuration: TimeInterval = 24 * 60 * 60

    public enum Keys {
        public static let grantedAt = "locktodonote.ad_pass.granted_at.v1"
        public static let expiresAt = "locktodonote.ad_pass.expires_at.v1"
        public static let highWaterWallClock = "locktodonote.ad_pass.high_water_wall_clock.v1"
        public static let grantMonotonicSeconds = "locktodonote.ad_pass.grant_monotonic.v1"
        public static let grantBootID = "locktodonote.ad_pass.grant_boot_id.v1"
        public static let grantCount = "locktodonote.ad_pass.grant_count.v1"
        public static let lastRewardToken = "locktodonote.ad_pass.last_reward_token.v1"
        public static let expirationReported = "locktodonote.ad_pass.expiration_reported.v1"
    }

    public struct State: Equatable, Sendable {
        public let isActive: Bool
        public let grantedAt: Date?
        public let expiresAt: Date?
        public let remainingSeconds: TimeInterval
        public let grantCount: Int
        public let wasEverGranted: Bool
        public let hasExpiredUnreported: Bool
        public let clockRollbackDetected: Bool

        public static let inactive = State(
            isActive: false,
            grantedAt: nil,
            expiresAt: nil,
            remainingSeconds: 0,
            grantCount: 0,
            wasEverGranted: false,
            hasExpiredUnreported: false,
            clockRollbackDetected: false
        )
    }

    public enum GrantOutcome: Equatable, Sendable {
        case granted(isRenewal: Bool, expiresAt: Date, grantCount: Int)
        case duplicateRewardToken
        case alreadyActive(expiresAt: Date)
    }

    public let store: AppGroupStore

    public init(store: AppGroupStore = AppGroupStore()) {
        self.store = store
    }

    public func state(
        at now: Date = Date(),
        monotonicNow: TimeInterval? = nil,
        bootID: String? = nil
    ) -> State {
        guard let defaults = store.defaults else { return .inactive }
        let grantCount = defaults.integer(forKey: Keys.grantCount)
        let rawGranted = defaults.double(forKey: Keys.grantedAt)
        let rawExpires = defaults.double(forKey: Keys.expiresAt)
        guard rawGranted > 0, rawExpires > rawGranted else {
            return State(
                isActive: false,
                grantedAt: nil,
                expiresAt: nil,
                remainingSeconds: 0,
                grantCount: grantCount,
                wasEverGranted: grantCount > 0,
                hasExpiredUnreported: false,
                clockRollbackDetected: false
            )
        }

        // Clamp stored expiration to at most passDuration after grant.
        let clampedExpires = min(rawExpires, rawGranted + Self.passDuration)
        let grantedAt = Date(timeIntervalSince1970: rawGranted)
        let expiresAt = Date(timeIntervalSince1970: clampedExpires)
        let wallNow = now.timeIntervalSince1970
        let highWater = defaults.double(forKey: Keys.highWaterWallClock)

        var effectiveNow = wallNow
        var rollbackDetected = false

        // 1. Detect backward wall-clock rollback against grant time or high-water mark.
        if wallNow < rawGranted - 60 {
            rollbackDetected = true
            effectiveNow = max(effectiveNow, max(rawGranted, highWater))
        } else if highWater > 0, wallNow < highWater - 60 {
            rollbackDetected = true
            effectiveNow = max(effectiveNow, highWater)
        }

        // 2. If still in the same device boot session, verify continuous monotonic elapsed time.
        let currentBoot = bootID ?? Self.currentBootSessionUUID()
        let currentMonotonic = monotonicNow ?? Self.currentMonotonicSeconds()
        if let storedBoot = defaults.string(forKey: Keys.grantBootID),
           let currentBoot,
           storedBoot == currentBoot {
            let grantMono = defaults.double(forKey: Keys.grantMonotonicSeconds)
            if grantMono > 0, currentMonotonic >= grantMono {
                let monotonicElapsed = currentMonotonic - grantMono
                let monotonicWall = rawGranted + monotonicElapsed
                if monotonicWall > effectiveNow + 60 {
                    rollbackDetected = true
                    effectiveNow = max(effectiveNow, monotonicWall)
                }
            }
        }

        let remaining = min(Self.passDuration, max(0, clampedExpires - effectiveNow))
        let isActive = remaining > 0
        let expirationReported = defaults.bool(forKey: Keys.expirationReported)

        return State(
            isActive: isActive,
            grantedAt: grantedAt,
            expiresAt: expiresAt,
            remainingSeconds: remaining,
            grantCount: grantCount,
            wasEverGranted: grantCount > 0,
            hasExpiredUnreported: !isActive && !expirationReported,
            clockRollbackDetected: rollbackDetected
        )
    }

    /// Updates the persisted high-water wall clock while an Ad Pass is active,
    /// preventing subsequent backward clock adjustments from extending it.
    public func observeClock(now: Date = Date()) {
        guard let defaults = store.defaults else { return }
        let rawGranted = defaults.double(forKey: Keys.grantedAt)
        let rawExpires = defaults.double(forKey: Keys.expiresAt)
        guard rawGranted > 0, rawExpires > rawGranted else { return }
        let wallNow = now.timeIntervalSince1970
        let previousHighWater = defaults.double(forKey: Keys.highWaterWallClock)
        if wallNow > previousHighWater, wallNow >= rawGranted {
            // Never push high-water beyond expiresAt + 1 so an innocent transient
            // forward glitch cannot break future grants, while still expiring the current pass.
            defaults.set(min(wallNow, rawExpires + 1), forKey: Keys.highWaterWallClock)
        }
    }

    /// Grants a 24-hour Rewarded Ad Pass after a verified SDK reward callback.
    /// Synchronizes immediately so force-killing right after reward still preserves the pass.
    @discardableResult
    public func grant(
        rewardToken: String,
        now: Date = Date(),
        monotonicNow: TimeInterval? = nil,
        bootID: String? = nil
    ) -> GrantOutcome {
        guard let defaults = store.defaults else {
            return .duplicateRewardToken
        }
        let trimmedToken = rewardToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedToken.isEmpty else { return .duplicateRewardToken }

        // Idempotency guard against duplicate reward callbacks for the same ad session.
        if defaults.string(forKey: Keys.lastRewardToken) == trimmedToken {
            return .duplicateRewardToken
        }

        let current = state(at: now, monotonicNow: monotonicNow, bootID: bootID)
        if current.isActive, let expiresAt = current.expiresAt {
            return .alreadyActive(expiresAt: expiresAt)
        }

        let wallNow = now.timeIntervalSince1970
        let expires = wallNow + Self.passDuration
        let nextCount = defaults.integer(forKey: Keys.grantCount) + 1
        let mono = monotonicNow ?? Self.currentMonotonicSeconds()
        let boot = bootID ?? Self.currentBootSessionUUID()

        defaults.set(wallNow, forKey: Keys.grantedAt)
        defaults.set(expires, forKey: Keys.expiresAt)
        defaults.set(wallNow, forKey: Keys.highWaterWallClock)
        defaults.set(mono, forKey: Keys.grantMonotonicSeconds)
        if let boot {
            defaults.set(boot, forKey: Keys.grantBootID)
        } else {
            defaults.removeObject(forKey: Keys.grantBootID)
        }
        defaults.set(nextCount, forKey: Keys.grantCount)
        defaults.set(trimmedToken, forKey: Keys.lastRewardToken)
        defaults.set(false, forKey: Keys.expirationReported)
        defaults.synchronize()

        return .granted(
            isRenewal: nextCount > 1,
            expiresAt: Date(timeIntervalSince1970: expires),
            grantCount: nextCount
        )
    }

    public func markExpirationReported() {
        store.defaults?.set(true, forKey: Keys.expirationReported)
        store.defaults?.synchronize()
    }

    /// Continuous monotonic clock (advances even while the device sleeps on Darwin).
    public static func currentMonotonicSeconds() -> TimeInterval {
        #if canImport(Darwin)
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        guard info.denom != 0 else { return ProcessInfo.processInfo.systemUptime }
        let ticks = mach_continuous_time()
        let nanos = (Double(ticks) * Double(info.numer)) / Double(info.denom)
        return nanos / 1_000_000_000.0
        #else
        return ProcessInfo.processInfo.systemUptime
        #endif
    }

    /// Unique UUID assigned by the kernel on each device boot.
    public static func currentBootSessionUUID() -> String? {
        #if canImport(Darwin)
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else {
            return nil
        }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else {
            return nil
        }
        let end = buffer.firstIndex(of: 0) ?? buffer.endIndex
        return String(decoding: buffer[..<end], as: UTF8.self)
        #else
        return nil
        #endif
    }
}

/// Single authoritative entitlement resolver shared by the main app, Widget
/// Extension, Live Activity, App Intents, Shortcuts, Smart Lock Screen, and Reminders.
public enum SharedEntitlementResolver {
    /// Kept identical to the previous build so existing Starter Trial users
    /// retain their remaining trial duration seamlessly after updating.
    public static let starterTrialExpiresKey = "locktodonote.starter_pro_trial.expires_at.v2"

    public static func resolve(
        from store: AppGroupStore = AppGroupStore(),
        now: Date = Date(),
        monotonicNow: TimeInterval? = nil,
        bootID: String? = nil
    ) -> Entitlement {
        resolve(defaults: store.defaults, store: store, now: now, monotonicNow: monotonicNow, bootID: bootID)
    }

    public static func resolve(
        defaults: UserDefaults?,
        store: AppGroupStore = AppGroupStore(),
        now: Date = Date(),
        monotonicNow: TimeInterval? = nil,
        bootID: String? = nil
    ) -> Entitlement {
        var entitlement = Entitlement(
            cachedJSON: defaults?.string(forKey: FlutterPreferenceKeys.purchaseState),
            now: now
        )

        // Existing Starter Trial (read-only; never auto-created for new installs).
        if let stored = defaults?.string(forKey: starterTrialExpiresKey),
           let expiry = FlutterDate.parse(stored) {
            entitlement.starterTrialExpiresAt = expiry
            entitlement.starterTrialActive = expiry > now
        }

        // Legacy 24-hour temporary preview (read-only for existing unexpired windows).
        let legacyExpiry = defaults?.string(forKey: FlutterPreferenceKeys.temporaryProTrialExpiresAt)
            .flatMap(FlutterDate.parse)
        entitlement.temporaryTrialExpiresAt = legacyExpiry
        if let legacyExpiry, legacyExpiry > now {
            entitlement.temporaryTrialActive = true
        } else if let legacyDay = defaults?.string(forKey: FlutterPreferenceKeys.legacyTemporaryProDay),
                  legacyDay == FlutterDate.dateKey(now) {
            entitlement.temporaryTrialActive = true
        } else {
            entitlement.temporaryTrialActive = false
        }

        // Legacy global Rewarded Ad 24-hour Pass (read-only for existing unexpired passes).
        let passStore = RewardedAdPassStore(store: store)
        let passState = passStore.state(at: now, monotonicNow: monotonicNow, bootID: bootID)
        entitlement.adPassActive = passState.isActive
        entitlement.adPassExpiresAt = passState.expiresAt

        // Per-template Rewarded Ad Passes.
        let templatePassStore = TemplateAdPassStore(store: store)
        entitlement.unlockedTemplates = templatePassStore.activeTemplates(
            at: now,
            monotonicNow: monotonicNow,
            bootID: bootID
        )

        return entitlement
    }
}

/// Preserves Pro visual settings (template and accent theme) when Pro or Ad Pass
/// expires so renewing an Ad Pass or purchasing Pro restores them automatically
/// without deleting any user data.
public struct ProSettingsPreservationStore: Sendable {
    private enum Keys {
        static let savedProTemplate = "locktodonote.preserved_pro.template.v1"
        static let savedProColorTheme = "locktodonote.preserved_pro.color_theme.v1"
    }

    public let store: AppGroupStore

    public init(store: AppGroupStore = AppGroupStore()) {
        self.store = store
    }

    public var savedTemplate: LockScreenTemplate? {
        get {
            guard let raw = store.defaults?.string(forKey: Keys.savedProTemplate) else { return nil }
            let template = LockScreenTemplate(fromStored: raw)
            return template.requiresPro ? template : nil
        }
        nonmutating set {
            if let newValue, newValue.requiresPro {
                store.defaults?.set(newValue.rawValue, forKey: Keys.savedProTemplate)
            } else {
                store.defaults?.removeObject(forKey: Keys.savedProTemplate)
            }
        }
    }

    public var savedColorThemeRawValue: String? {
        get {
            guard let raw = store.defaults?.string(forKey: Keys.savedProColorTheme),
                  !raw.isEmpty, raw != "default" else { return nil }
            return raw
        }
        nonmutating set {
            if let newValue, !newValue.isEmpty, newValue != "default" {
                store.defaults?.set(newValue, forKey: Keys.savedProColorTheme)
            } else {
                store.defaults?.removeObject(forKey: Keys.savedProColorTheme)
            }
        }
    }

    public var hasSavedPreferences: Bool {
        savedTemplate != nil || savedColorThemeRawValue != nil
    }

    public func clearAll() {
        store.defaults?.removeObject(forKey: Keys.savedProTemplate)
        store.defaults?.removeObject(forKey: Keys.savedProColorTheme)
    }
}
