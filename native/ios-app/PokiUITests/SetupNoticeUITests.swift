import XCTest

@MainActor
final class SetupNoticeUITests: XCTestCase {
    func testClashWarnsAboutRemovedLoopbackInLightMode() {
        checkClashCompatibility(style: "Light")
    }

    func testClashWarnsAboutRemovedLoopbackInDarkMode() {
        checkClashCompatibility(style: "Dark")
    }

    private func checkClashCompatibility(style: String) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-pokiScreen", "setup", "-pokiSetupStep", "2",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
                               "-appearance", style.lowercased()]
        app.launch()

        let all = app.buttons["loopback.showAll"]
        XCTAssertTrue(all.waitForExistence(timeout: 15))
        all.tap()
        let clash = app.buttons["loopback.pick.clash-ios"]
        for _ in 0..<4 where !clash.isHittable { app.swipeUp() }
        XCTAssertTrue(clash.isHittable)
        clash.tap()

        let warning = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "1.0.21 (247)")).firstMatch
        for _ in 0..<3 where !warning.isHittable { app.swipeUp() }
        capture("Clash compatibility " + style, in: app)
        XCTAssertTrue(warning.isHittable, "Affected Clash iOS versions need a visible warning")
        XCTAssertFalse(app.buttons["loopback.copySnippet"].exists)
        XCTAssertFalse(app.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "loopback-address:")).firstMatch.exists)
        XCTAssertFalse(app.staticTexts["Clash for iOS 1.0.14 or later."].exists)
        XCTAssertFalse(app.buttons["Open Clash for iOS"].exists)
        XCTAssertFalse(app.staticTexts["Not yet. Finish step 2 in Clash for iOS, then come back. This turns green by itself."].exists)

        // Clash Mi is a separate app; its existing setup must remain available.
        for _ in 0..<4 where !all.isHittable { app.swipeDown() }
        XCTAssertTrue(all.isHittable)
        all.tap()
        let clashMi = app.buttons["loopback.pick.clashmi"]
        for _ in 0..<4 where !clashMi.isHittable { app.swipeUp() }
        XCTAssertTrue(clashMi.isHittable)
        clashMi.tap()
        let copy = app.buttons["loopback.copySnippet"]
        for _ in 0..<4 where !copy.isHittable { app.swipeUp() }
        XCTAssertTrue(copy.isHittable)
    }

    private func capture(_ name: String, in app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testDecliningLocationLeavesInlineInstructionsInsteadOfAnotherAlert() {
        let app = XCUIApplication()
        app.launchArguments = ["-pokiScreen", "setup", "-pokiSetupStep", "5", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.resetAuthorizationStatus(for: .location)
        app.launch()

        let location = app.buttons["background.location"]
        XCTAssertTrue(location.waitForExistence(timeout: 15))
        location.tap()

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        let decline = springboard.buttons.matching(NSPredicate(format: "label MATCHES %@", "Don.t Allow")).firstMatch
        XCTAssertTrue(decline.waitForExistence(timeout: 10))
        decline.tap()

        let help = app.staticTexts["Set Location to Always in Settings to finish this step. Poki never records your location."]
        XCTAssertTrue(help.waitForExistence(timeout: 5))
        XCTAssertFalse(app.alerts["Choose Always"].exists)
    }
}
