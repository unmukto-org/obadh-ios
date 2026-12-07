#if DEBUG
import ObjectiveC
import XCTest

/// Swipe typing with real touches: a finger path synthesized by XCTest, sent
/// through the system to the keyboard extension in a host app's text field.
///
/// Before running, on the same simulator: enable Obadh
/// (`KeyboardPresentationUITests/testEnableAndPresentKeyboard`), then turn the
/// preference on in the extension with `scripts/sim-kbd.py debug swipe:on`.
/// The simulator gives the app and the extension separate preferences, so the
/// switch in the app's settings cannot reach the keyboard there.
@MainActor
final class KeyboardSwipeTypingUITests: XCTestCase {
    private func selectObadh(_ app: XCUIApplication) {
        let globe = app.buttons["Next keyboard"].firstMatch
        XCTAssertTrue(globe.waitForExistence(timeout: 10), app.debugDescription)
        globe.press(forDuration: 1)
        let choice = app.staticTexts["Obadh"].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5), app.debugDescription)
        choice.tap()
    }

    private func center(_ title: String, _ app: XCUIApplication) -> CGPoint {
        let key = app.buttons.matching(NSPredicate(format: "label ==[c] %@", title)).firstMatch
        XCTAssertTrue(key.waitForExistence(timeout: 5), "Missing key: \(title)\n" + app.debugDescription)
        return CGPoint(x: key.frame.midX, y: key.frame.midY)
    }

    private func tap(_ title: String, _ app: XCUIApplication) {
        let point = center(title, app)
        app.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: point.x - app.frame.minX, dy: point.y - app.frame.minY)).tap()
    }

    /// One finger down at the first key, across the rest at `speed` points a
    /// second, and up at the last. XCTest's public gestures only draw straight
    /// lines between two points, so this builds the event path directly.
    private func swipe(_ letters: String, _ app: XCUIApplication, speed: CGFloat = 520) throws {
        let keys = letters.map { center(String($0), app) }
        let pathClass: AnyClass = try XCTUnwrap(NSClassFromString("XCPointerEventPath"))
        let recordClass: AnyClass = try XCTUnwrap(NSClassFromString("XCSynthesizedEventRecord"))
        typealias Begin = @convention(c) (AnyObject, Selector, CGPoint, Double) -> AnyObject
        typealias Move = @convention(c) (AnyObject, Selector, CGPoint, Double) -> Void
        typealias Lift = @convention(c) (AnyObject, Selector, Double) -> Void
        typealias MakeRecord = @convention(c) (AnyObject, Selector, NSString, Int) -> AnyObject
        typealias Add = @convention(c) (AnyObject, Selector, AnyObject) -> Void
        typealias Send = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>?) -> Bool
        func implementation<T>(_ type: AnyClass, _ name: String, as: T.Type) throws -> (Selector, T) {
            let selector = NSSelectorFromString(name)
            XCTAssertTrue(type.instancesRespond(to: selector), "XCTest no longer has \(name)")
            let method = try XCTUnwrap(class_getMethodImplementation(type, selector))
            return (selector, unsafeBitCast(method, to: T.self))
        }
        func allocate(_ type: AnyClass) throws -> AnyObject {
            try XCTUnwrap((type as AnyObject).perform(NSSelectorFromString("alloc"))).takeUnretainedValue()
        }
        let begin = try implementation(pathClass, "initForTouchAtPoint:offset:", as: Begin.self)
        let move = try implementation(pathClass, "moveToPoint:atOffset:", as: Move.self)
        let lift = try implementation(pathClass, "liftUpAtOffset:", as: Lift.self)
        let make = try implementation(recordClass, "initWithName:interfaceOrientation:", as: MakeRecord.self)
        let add = try implementation(recordClass, "addPointerEventPath:", as: Add.self)
        let send = try implementation(recordClass, "synthesizeWithError:", as: Send.self)

        let path = begin.1(try allocate(pathClass), begin.0, keys[0], 0)
        var time = 0.06
        for index in 1..<keys.count {
            let from = keys[index - 1], to = keys[index]
            let distance = hypot(to.x - from.x, to.y - from.y)
            let steps = max(1, Int(distance / speed * 60))
            for step in 1...steps {
                let fraction = CGFloat(step) / CGFloat(steps)
                time += 1.0 / 60
                move.1(path, move.0, CGPoint(x: from.x + (to.x - from.x) * fraction,
                                             y: from.y + (to.y - from.y) * fraction), time)
            }
            // A finger eases off at each key it means.
            time += 0.04
        }
        lift.1(path, lift.0, time + 0.03)
        let record = make.1(try allocate(recordClass), make.0, "swipe \(letters)" as NSString,
                            UIInterfaceOrientation.portrait.rawValue)
        add.1(record, add.0, path)
        var error: NSError?
        XCTAssertTrue(send.1(record, send.0, &error), "\(String(describing: error))")
    }

    private func value(_ field: XCUIElement) -> String { field.value as? String ?? "" }

    private func waitFor(_ field: XCUIElement, toRead expected: String, _ message: String = "") {
        let deadline = Date().addingTimeInterval(4)
        while value(field) != expected, Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        XCTAssertEqual(value(field), expected, message)
    }

    func testSwipedWordsSpacingBackspaceAndTapsInAHostField() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--keyboard-field-test"]
        app.launch()
        defer { app.terminate() }
        selectObadh(app)
        let prose = app.textFields["field-prose"]
        prose.tap()
        _ = center("a", app)

        try swipe("ami", app)
        waitFor(prose, toRead: "আমি ", "Swipe typing must be on in the extension: scripts/sim-kbd.py debug swipe:on")
        try swipe("tomake", app)
        waitFor(prose, toRead: "আমি তোমাকে ")
        try swipe("bhalobasi", app)
        waitFor(prose, toRead: "আমি তোমাকে ভালোবাসি ")
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = "swiped-sentence"
        attachment.lifetime = .keepAlways
        add(attachment)

        // Backspace takes the last swiped word whole, then single characters.
        tap("Delete", app)
        waitFor(prose, toRead: "আমি তোমাকে ")
        tap("Delete", app)
        waitFor(prose, toRead: "আমি তোমাকে")

        // Tapping goes on working, and a swipe after a tapped word keeps apart.
        tap("Space", app)
        for key in ["k", "i"] { tap(key, app) }
        waitFor(prose, toRead: "আমি তোমাকে কি")
        try swipe("korechi", app)
        waitFor(prose, toRead: "আমি তোমাকে কি করেছি ")

        // A short slide onto the next key is still a slide, not a swipe.
        let k = center("k", app), l = center("l", app)
        let origin = app.coordinate(withNormalizedOffset: .zero)
        origin.withOffset(CGVector(dx: k.x - app.frame.minX, dy: k.y - app.frame.minY))
            .press(forDuration: 0.05, thenDragTo: origin.withOffset(CGVector(dx: l.x - app.frame.minX, dy: l.y - app.frame.minY)))
        waitFor(prose, toRead: "আমি তোমাকে কি করেছি ল")
    }

    func testAnAddressFieldIsTypedByTappingEvenWhenTheFingerTravels() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--keyboard-field-test"]
        app.launch()
        defer { app.terminate() }
        selectObadh(app)
        let email = app.textFields["field-email"]
        email.tap()
        _ = center("a", app)
        try swipe("ami", app)
        waitFor(email, toRead: "i", "A slide types the key the finger lifts from, as it always has")
    }
}
#endif
