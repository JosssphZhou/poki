import XCTest

final class ScenarioTests: XCTestCase {
    @MainActor
    func testOpeningAnotherScenarioStartsWithFreshState() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        app.buttons["menu-alert"].tap()
        app.buttons["Show alert"].tap()
        app.alerts.buttons["OK"].tap()
        XCTAssertEqual(app.staticTexts["state"].label, "state: OK tapped")

        try checkApproval(app)
    }

    @MainActor
    func testLeavingInterruptBeforeItsAlertDoesNotChangeTheNextScenario() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "pokigym://interrupt")))
        XCTAssertTrue(app.buttons["item-1"].waitForExistence(timeout: 5))
        try checkApproval(app)
        XCTAssertFalse(app.alerts.firstMatch.waitForExistence(timeout: 2.5))
        XCTAssertEqual(app.staticTexts["state"].label, "state: ready")
    }

    @MainActor
    private func checkApproval(_ app: XCUIApplication) throws {
        XCUIDevice.shared.system.open(try XCTUnwrap(URL(string: "pokigym://approval")))
        XCTAssertTrue(app.buttons["Pay now"].waitForExistence(timeout: 5))
        XCTAssertEqual(app.staticTexts["title"].label, "Gym: approval")
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.lifetime = .keepAlways
        add(shot)
        XCTAssertEqual(app.staticTexts["state"].label, "state: ready")
    }
}
