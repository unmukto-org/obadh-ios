import XCTest

@MainActor
final class PrivacySettingsUITests: XCTestCase {
    /// The clear runs off the main thread and reports back: the confirmation
    /// leads to the cleared footer, and the screen stays responsive.
    func testClearLearnedWordsReportsTheResult() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--screen=settings"]
        app.launch()
        let privacy = app.buttons["Privacy"]
        for _ in 0..<6 where !(privacy.exists && privacy.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(privacy.waitForExistence(timeout: 10))
        privacy.tap()

        let clear = app.buttons["Clear Learned Words"]
        for _ in 0..<6 where !(clear.exists && clear.isHittable) {
            app.swipeUp()
        }
        XCTAssertTrue(clear.waitForExistence(timeout: 10))
        clear.tap()
        let confirm = app.buttons["Clear"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.tap()

        let cleared = app.staticTexts["Learned words cleared. Obadh starts fresh the next time you type."]
        XCTAssertTrue(cleared.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Learned words could not be cleared. Please try again."].exists)
        XCTAssertTrue(clear.isEnabled, "The button comes back once the clear has finished")
    }
}
