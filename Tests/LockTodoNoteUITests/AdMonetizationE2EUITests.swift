import XCTest

/// Device E2E for onboarding, Lock Screen apply, and all 4 AdMob formats
/// (Anchored Adaptive Banner, High-Intent Interstitial, App Open, and On-Demand Rewarded).
/// Debug build + Google's official test ad units only (`-device-qa-ads`, never
/// `-qa-production-ads`). Each test starts from a wiped App Group as a free user.
@MainActor
final class AdMonetizationE2EUITests: XCTestCase {
    private let closeLabels = NSPredicate(
        format: "label ==[c] 'Close Advertisement' OR label ==[c] 'Continue to app' OR label ==[c] 'Close ad'"
    )

    override func setUp() {
        super.setUp()
        continueAfterFailure = false
    }

    // MARK: - Helpers

    private func launch(
        language: String = "en",
        onboarding: Bool = false,
        reset: Bool = true,
        bypassAppOpen: Bool = false
    ) -> XCUIApplication {
        let app = XCUIApplication()
        var args = ["-device-qa", "-device-qa-ads", "-qa-entitlement", "free",
                    "-AppleLanguages", "(\(language))", "-AppleLocale", language == "ko" ? "ko_KR" : "en_US"]
        if reset { args.append("-uitest-reset") }
        if !onboarding { args.append("-uitest-skip-onboarding") }
        if bypassAppOpen { args.append("-qa-bypass-app-open-throttle") }
        app.launchArguments = args
        app.launch()
        return app
    }

    private func ads(_ app: XCUIApplication) -> String {
        let element = app.staticTexts["qa.ads"]
        return element.exists ? element.label : "qa.ads missing"
    }

    private func log(_ step: String, _ app: XCUIApplication) {
        print("E2E \(step): \(ads(app))")
    }

    private func wait(_ element: XCUIElement, _ text: String, _ timeout: TimeInterval = 10) {
        let result = XCTWaiter.wait(
            for: [XCTNSPredicateExpectation(predicate: NSPredicate(format: "label CONTAINS %@", text), object: element)],
            timeout: timeout
        )
        XCTAssertEqual(result, .completed, "Expected \(text), actual \(element.exists ? element.label : "missing")")
    }

    private func shot(_ name: String) {
        let file = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        file.name = name
        file.lifetime = .keepAlways
        add(file)
    }

    private func dismissStartupSheets(_ app: XCUIApplication) {
        if app.buttons["paywall.close"].waitForExistence(timeout: 2) { app.buttons["paywall.close"].tap() }
    }

    private func hideKeyboard(_ app: XCUIApplication) {
        let hide = app.buttons["Hide keyboard"]
        if hide.exists { hide.tap() }
    }

    private func scrollTo(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<6 where !(element.exists && element.isHittable) {
            if element.exists, element.frame.midY < app.frame.midY { app.swipeDown() } else { app.swipeUp() }
        }
    }

    private func save(_ title: String, _ app: XCUIApplication) {
        app.buttons["navigation.today"].tap()
        let field = app.textFields["today.quickCapture"]
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        scrollTo(field, in: app)
        field.tap()
        field.typeText(title)
        app.buttons["today.quickCapture.save"].tap()
        hideKeyboard(app)
    }

    private var fullScreenAdVisible: (XCUIApplication) -> Bool {
        { [closeLabels] app in
            app.buttons.matching(closeLabels).allElementsBoundByIndex.contains { $0.exists }
        }
    }

    /// Waits for a full-screen ad, then closes it with the SDK close control only.
    @discardableResult
    private func expectAndCloseFullScreenAd(
        _ name: String,
        in app: XCUIApplication,
        appearTimeout: TimeInterval = 15,
        minWatch: TimeInterval = 4
    ) -> Bool {
        let appeared = Date().addingTimeInterval(appearTimeout)
        while Date() < appeared, !fullScreenAdVisible(app) { Thread.sleep(forTimeInterval: 0.5) }
        guard fullScreenAdVisible(app) else {
            print("E2E \(name) tree: \(app.debugDescription.prefix(3000))")
            XCTFail("\(name): full-screen ad did not appear")
            return false
        }
        shot("\(name)-showing")
        Thread.sleep(forTimeInterval: minWatch)
        let deadline = Date().addingTimeInterval(90)
        var taps = 0
        while Date() < deadline {
            if app.state != .runningForeground { app.activate() }
            if app.buttons["navigation.today"].isHittable, !fullScreenAdVisible(app) {
                print("E2E \(name) closed after \(taps) tap(s)")
                shot("\(name)-closed")
                return true
            }
            if let close = app.buttons.matching(closeLabels).allElementsBoundByIndex.first(where: { $0.exists }) {
                // The SDK may report its close control at (0,0) while the visible X sits
                // top-right; alternate between the two like a finger would (as test12 does).
                let window = app.windows.firstMatch.frame
                let frame = close.frame
                let point = taps % 2 == 0 ? CGVector(dx: window.maxX - 22, dy: 36) : CGVector(dx: frame.midX, dy: frame.midY)
                app.coordinate(withNormalizedOffset: .zero).withOffset(point).tap()
                taps += 1
                Thread.sleep(forTimeInterval: 2)
                continue
            }
            Thread.sleep(forTimeInterval: 2)
        }
        print("E2E \(name) tree: \(app.debugDescription.prefix(4000))")
        XCTFail("\(name) did not close")
        return false
    }

    private func assertNoFullScreenAd(_ name: String, in app: XCUIApplication, for seconds: TimeInterval) {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            XCTAssertFalse(fullScreenAdVisible(app), "\(name): unexpected full-screen ad")
            Thread.sleep(forTimeInterval: 1)
        }
    }

    // MARK: - 1. Onboarding (P2)

    func test01OnboardingCompletesWithoutAds() {
        let app = launch(onboarding: true)
        let primary = app.buttons["onboarding.primary"]
        XCTAssertTrue(primary.waitForExistence(timeout: 30))
        XCTAssertTrue(app.buttons["onboarding.skip"].exists)
        let field = app.textFields["onboarding.todoField"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        XCTAssertFalse(primary.isEnabled)
        field.typeText("E2E first todo")
        XCTAssertTrue(primary.isEnabled)
        shot("01-onboarding-first-todo")
        primary.tap()
        XCTAssertTrue(app.staticTexts["E2E first todo"].waitForExistence(timeout: 10), "preview shows the todo")
        shot("01-onboarding-preview")
        assertNoFullScreenAd("onboarding", in: app, for: 5)
        log("onboarding preview", app)
        XCTAssertFalse(ads(app).contains("event=app_open_ad_impression"))
        // Finish through the primary path (activate). iPad has no Live Activities,
        // so completion must fall back cleanly.
        primary.tap()
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline, !app.buttons["navigation.today"].isHittable {
            if app.buttons["onboarding.secondary"].exists, app.buttons["onboarding.secondary"].isHittable {
                app.buttons["onboarding.secondary"].tap()
            } else if app.buttons["onboarding.skip"].exists, app.buttons["onboarding.skip"].isHittable {
                app.buttons["onboarding.skip"].tap()
            } else if app.buttons["paywall.close"].exists {
                app.buttons["paywall.close"].tap()
            } else if app.buttons["widget.setup.confirm"].exists {
                shot("01-onboarding-widget-fallback")
                app.buttons["widget.setup.confirm"].tap()
            }
            Thread.sleep(forTimeInterval: 1)
        }
        XCTAssertTrue(app.buttons["navigation.today"].isHittable, "onboarding ends in the main app")
        shot("01-after-onboarding")
        log("after onboarding", app)
    }

    func test02OnboardingSkip() {
        let app = launch(onboarding: true)
        let skip = app.buttons["onboarding.skip"]
        XCTAssertTrue(skip.waitForExistence(timeout: 30))
        skip.tap()
        XCTAssertTrue(app.buttons["navigation.today"].waitForExistence(timeout: 10))
        dismissStartupSheets(app)
        assertNoFullScreenAd("after skip", in: app, for: 5)
        shot("02-after-skip")
    }

    // MARK: - 2. Core features + Live Activity fallback (P0)

    func test03CoreFeaturesAndLockScreenApply() {
        let app = launch()
        XCTAssertTrue(app.buttons["navigation.today"].waitForExistence(timeout: 30))
        dismissStartupSheets(app)
        for index in 1...3 { save("E2E core \(index)", app) }
        for index in 1...3 {
            XCTAssertTrue(app.staticTexts["E2E core \(index)"].waitForExistence(timeout: 5) || app.buttons["E2E core \(index)"].exists)
        }
        // Free template change.
        let template = app.buttons["template.calendarItems"]
        scrollTo(template, in: app)
        if template.exists { template.tap() }
        // Any interstitial here is allowed (3 saves happened); close it if shown.
        if fullScreenAdVisible(app) { expectAndCloseFullScreenAd("03-interstitial", in: app) }
        shot("03-core-saved")
        // Apply to Lock Screen: iPad lacks Live Activities → widget guide fallback.
        let action = app.buttons["liveActivity.action"]
        scrollTo(action, in: app)
        XCTAssertTrue(action.waitForExistence(timeout: 10))
        // Live Activity works on this iPad (iPadOS 26): applying must keep it running.
        // Unsupported/disabled devices route to the widget guide (unit-tested).
        for attempt in 1...3 {
            scrollTo(action, in: app)
            action.tap()
            Thread.sleep(forTimeInterval: 2)
            if app.buttons["widget.setup.confirm"].exists {
                shot("03-widget-fallback-\(attempt)")
                app.buttons["widget.setup.confirm"].tap()
            }
            if fullScreenAdVisible(app) { expectAndCloseFullScreenAd("03-interstitial-\(attempt)", in: app) }
            XCTAssertEqual(app.alerts.count, 0, "no error alert on apply attempt \(attempt)")
        }
        let activity = app.staticTexts["qa.activity"].label
        print("E2E activity: \(activity)")
        print("E2E timelines: \(String(describing: app.staticTexts["qa.timelines"].value))")
        XCTAssertTrue(activity.contains("running") || activity.contains("unsupported"), activity)
        shot("03-lock-screen-applied")
        XCTAssertEqual(app.state, .runningForeground)
    }

    // MARK: - 3. Anchored Adaptive Banner (main content tabs only)

    func test04AdaptiveBannerOnMainTabsAndHiddenOnSettings() {
        let app = launch()
        XCTAssertTrue(app.buttons["navigation.today"].waitForExistence(timeout: 30))
        dismissStartupSheets(app)
        wait(app.staticTexts["qa.ads"], "eligible=true", 30)
        let banner = app.descendants(matching: .any)["ads.anchoredAdaptiveBanner"]
        XCTAssertTrue(banner.waitForExistence(timeout: 25), "adaptive banner should load on Today tab")
        shot("04-banner-today")
        for destination in ["calendar", "automation"] where app.buttons["navigation.\(destination)"].exists {
            app.buttons["navigation.\(destination)"].tap()
            Thread.sleep(forTimeInterval: 1.5)
            XCTAssertTrue(banner.exists, "banner stays mounted on \(destination)")
            shot("04-banner-\(destination)")
        }
        if app.buttons["navigation.settings"].exists {
            app.buttons["navigation.settings"].tap()
            Thread.sleep(forTimeInterval: 1.5)
            XCTAssertFalse(banner.exists, "banner must be hidden on Settings tab")
            shot("04-no-banner-settings")
        }
    }

    // MARK: - 4. Interstitial (P1)

    func test05InterstitialFirstActionProtectedThenCadenceAndCooldown() {
        let app = launch()
        XCTAssertTrue(app.buttons["navigation.today"].waitForExistence(timeout: 30))
        dismissStartupSheets(app)
        log("launch", app)
        // First action is protected; save 1 triggers high-intent preload; save 2 presents.
        save("E2E first", app)
        assertNoFullScreenAd("first protected save", in: app, for: 4)
        save("E2E save 1", app)
        assertNoFullScreenAd("save 1", in: app, for: 3)
        Thread.sleep(forTimeInterval: 8)
        save("E2E save 2", app)
        let start = Date()
        XCTAssertTrue(expectAndCloseFullScreenAd("05-interstitial", in: app, appearTimeout: 8))
        print("E2E interstitial appeared+closed in \(Date().timeIntervalSince(start))s")
        // Cooldown (90s): saves right after dismissal must not show another ad.
        for index in 3...4 { save("E2E save \(index)", app) }
        assertNoFullScreenAd("cooldown save cadence", in: app, for: 4)
        shot("05-cooldown-no-ad")
    }

    // MARK: - 5. App Open (P1)

    func test06AppOpenOnForegroundReturn() {
        let app = launch(bypassAppOpen: true)
        XCTAssertTrue(app.buttons["navigation.today"].waitForExistence(timeout: 30))
        dismissStartupSheets(app)
        let diagnostics = app.staticTexts["qa.ads"]
        wait(diagnostics, "event=app_open_ad_loaded", 60)
        log("app open loaded", app)
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        app.activate()
        XCTAssertTrue(expectAndCloseFullScreenAd("06-app-open", in: app, appearTimeout: 15))
        log("app open closed", app)
    }

    // MARK: - 6. Rewarded (P1)

    func test07RewardedOnDemandPreloadAndPass() {
        let app = launch()
        XCTAssertTrue(app.buttons["navigation.today"].waitForExistence(timeout: 30))
        dismissStartupSheets(app)
        let diagnostics = app.staticTexts["qa.ads"]
        wait(diagnostics, "eligible=true", 30)
        Thread.sleep(forTimeInterval: 10)
        log("idle home", app)
        XCTAssertTrue(diagnostics.label.contains("pSkip=none"), "no rewarded preload on plain launch")
        XCTAssertFalse(diagnostics.label.contains("rewarded=ready"), "rewarded must not preload on launch")
        // Foreground return must not preload either.
        XCUIDevice.shared.press(.home)
        Thread.sleep(forTimeInterval: 2)
        app.activate()
        if fullScreenAdVisible(app) { expectAndCloseFullScreenAd("07-app-open", in: app) }
        Thread.sleep(forTimeInterval: 5)
        log("after foreground", app)
        XCTAssertTrue(diagnostics.label.contains("pSkip=none"), "no rewarded preload on foreground")

        // Locked template sheet → on-demand preload.
        let photo = app.buttons["template.photoQuickActions"]
        scrollTo(photo, in: app)
        XCTAssertTrue(photo.waitForExistence(timeout: 10))
        photo.tap()
        let watch = app.buttons["templateSheet.watchRewardedAd"]
        XCTAssertTrue(watch.waitForExistence(timeout: 10))
        wait(diagnostics, "rewarded=ready", 60)
        log("sheet preloaded", app)
        shot("07-template-sheet")
        watch.tap()
        XCTAssertTrue(expectAndCloseFullScreenAd("07-rewarded", in: app, appearTimeout: 15, minWatch: 32))
        log("rewarded closed", app)
        let granted = app.alerts.firstMatch
        if granted.waitForExistence(timeout: 10) {
            shot("07-granted")
            print("E2E grant alert: \(granted.label)")
            granted.buttons.firstMatch.tap()
        }
        wait(app.staticTexts["qa.dashboard"], "photoQuickActions", 20)
        shot("07-pass-active")
    }

    // MARK: - 7. Localization

    func test08LocalizationKoreanAndEnglish() {
        for language in ["ko", "en"] {
            let app = launch(language: language, onboarding: true)
            XCTAssertTrue(app.buttons["onboarding.primary"].waitForExistence(timeout: 30))
            var raw = rawKeys(app)
            shot("08-\(language)-onboarding")
            app.buttons["onboarding.skip"].tap()
            XCTAssertTrue(app.buttons["navigation.today"].waitForExistence(timeout: 10))
            dismissStartupSheets(app)
            for destination in ["today", "calendar", "automation", "settings"] where app.buttons["navigation.\(destination)"].exists {
                app.buttons["navigation.\(destination)"].tap()
                Thread.sleep(forTimeInterval: 1)
                raw.formUnion(rawKeys(app))
                shot("08-\(language)-\(destination)")
            }
            let photo = app.buttons["template.photoQuickActions"]
            app.buttons["navigation.today"].tap()
            scrollTo(photo, in: app)
            if photo.exists {
                photo.tap()
                Thread.sleep(forTimeInterval: 2)
                raw.formUnion(rawKeys(app))
                shot("08-\(language)-template-sheet")
            }
            print("E2E raw keys [\(language)]: \(raw.sorted())")
            XCTAssertTrue(raw.isEmpty, "raw localization keys visible in \(language): \(raw.sorted())")
            app.terminate()
        }
    }

    private func rawKeys(_ app: XCUIApplication) -> Set<String> {
        let pattern = try! NSRegularExpression(pattern: "^[a-z][A-Za-z0-9]*(\\.[A-Za-z0-9]+)+$")
        var found = Set<String>()
        for element in app.staticTexts.allElementsBoundByIndex + app.buttons.allElementsBoundByIndex where element.exists {
            let label = element.label
            if label.hasPrefix("qa.") || label.contains("QA ") { continue }
            if pattern.firstMatch(in: label, range: NSRange(label.startIndex..., in: label)) != nil { found.insert(label) }
        }
        return found
    }
}
