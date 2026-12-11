import XCTest

final class ShortcutCaptureUITests: XCTestCase {
    @MainActor
    func testAddShortcutOpensEditableSheetAndCancelReturnsHome() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-pokiScreen", "chat", "-pokiChat", "empty", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let add = app.buttons["shortcut.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 15))
        attach("home", app: app)
        add.tap()
        let sentence = app.descendants(matching: .any)["shortcut.edit.sentence"].firstMatch
        let save = app.buttons["shortcut.edit.save"]
        XCTAssertTrue(sentence.waitForExistence(timeout: 5))
        XCTAssertFalse(save.isEnabled)
        attach("editor", app: app)
        sentence.tap()
        sentence.typeText("Find my grocery list")
        XCTAssertTrue(save.isEnabled)
        app.buttons["shortcut.edit.cancel"].tap()
        XCTAssertTrue(add.waitForExistence(timeout: 5))
    }

    @MainActor
    private func attach(_ name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
