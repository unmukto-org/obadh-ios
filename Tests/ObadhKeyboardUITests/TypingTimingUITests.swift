#if DEBUG
import XCTest

/// Targeted recording helper. During its setup window, the Mac-side debug
/// channel can enable timing. All character actions are real XCTest gestures.
@MainActor
final class TypingTimingUITests: XCTestCase {
    func testRealTouchesForTiming() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--keyboard-test", "--solid"]
        app.launch()
        let a = app.buttons.matching(NSPredicate(format: "label == %@", "a")).firstMatch
        XCTAssertTrue(a.waitForExistence(timeout: 10), app.debugDescription)
        let letters = "amibanglaamibangla"
        let appFrame = app.frame
        let origin = app.coordinate(withNormalizedOffset: .zero)
        var points: [Character: CGVector] = [:]
        // Resolve the static layout once. Each gesture still enters through
        // UIKit touches; repeated accessibility tree queries are not the task.
        for letter in Set(letters) {
            let key = app.buttons.matching(NSPredicate(format: "label ==[c] %@", String(letter))).firstMatch
            XCTAssertTrue(key.exists)
            let frame = key.frame
            points[letter] = CGVector(dx: frame.midX - appFrame.minX, dy: frame.midY - appFrame.minY)
        }
        NSLog("OBADH-TIMING-SAMPLE ready")
        // This runner has no UI work during the external command windows.
        Thread.sleep(forTimeInterval: 5)
        for letter in letters {
            origin.withOffset(points[letter]!).press(forDuration: 0.05)
        }
        NSLog("OBADH-TIMING-SAMPLE finished")
        Thread.sleep(forTimeInterval: 8)
    }
}
#endif
