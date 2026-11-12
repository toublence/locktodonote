import Foundation

/// The app shows one ad format only: an app open ad every time the app
/// launches or returns from the background. The single rule for who sees it:
/// free users do, Pro users never do.
enum AdPolicy {
    static let productionAppOpenUnitID = "ca-app-pub-6169297934919363/1667809967"
    #if DEBUG
    static let isTest = true
    /// Google's official app open test unit keeps development traffic out of production.
    static let appOpenUnitID = "ca-app-pub-3940256099942544/5575463023"
    #else
    static let isTest = false
    static let appOpenUnitID = productionAppOpenUnitID
    #endif
    static let placement = "app_open"

    /// Google invalidates a loaded app open ad after four hours.
    static let appOpenLifetime: TimeInterval = 4 * 60 * 60
    /// How long the launch cover waits for an ad that is still loading before
    /// revealing the app, so a launch with no ad from AdMob (no fill, offline)
    /// never leaves the user on a blank screen. A late ad is kept for the next
    /// app open. A cold launch measured about 4s from cover to impression on
    /// the simulator, most of it the SDK's own WebKit start-up.
    static let appOpenMaxWait: TimeInterval = 8

    /// Always true in Release. Debug builds turn the test ad off for automated
    /// UI tests, which would otherwise find every screen covered by it.
    static var isEnabled: Bool {
        #if DEBUG
        let arguments = ProcessInfo.processInfo.arguments
        if arguments.contains("-device-qa") { return arguments.contains("-device-qa-ads") }
        return !arguments.contains("-disable-test-ads")
            && !arguments.contains(where: { $0.hasPrefix("-uitest-") })
        #else
        return true
        #endif
    }
}
