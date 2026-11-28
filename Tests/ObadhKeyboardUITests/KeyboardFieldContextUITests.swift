import XCTest

@MainActor
final class KeyboardFieldContextUITests: XCTestCase {
    private func selectObadh(_ app: XCUIApplication) {
        select("Obadh", app)
    }

    private func select(_ name: String, _ app: XCUIApplication) {
        let globe = app.buttons["Next keyboard"].firstMatch
        XCTAssertTrue(globe.waitForExistence(timeout: 10), app.debugDescription)
        // A fresh iPad covers the keyboard once with a "Quickly Change
        // Keyboards" tip.
        let tip = app.buttons["Continue"].firstMatch
        if app.staticTexts["Quickly Change Keyboards"].firstMatch.exists, tip.exists { tip.tap() }
        globe.press(forDuration: 1)
        let choice = app.staticTexts[name].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5), app.debugDescription)
        choice.tap()
    }

    func testNativeReturnInTheSameHost() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--keyboard-field-test"]
        app.launch()
        defer { app.terminate() }
        select("English (US)", app)
        let predicate = NSPredicate(format: "label ==[c] %@", "send")
        let key = app.keyboards.descendants(matching: .any).matching(predicate).firstMatch
        XCTAssertTrue(key.waitForExistence(timeout: 5), app.debugDescription)
        key.tap()
        XCTAssertTrue(app.staticTexts["field-action-status"].label.hasPrefix("field-prose:"), app.debugDescription)
        app.textFields["field-search"].tap()
        let go = app.keyboards.descendants(matching: .any)
            .matching(NSPredicate(format: "label ==[c] %@", "go")).firstMatch
        XCTAssertTrue(go.waitForExistence(timeout: 5), app.debugDescription)
    }

    private func press(_ title: String, _ app: XCUIApplication) {
        let key = app.buttons[title].firstMatch
        XCTAssertTrue(key.waitForExistence(timeout: 5), "Missing key: \(title)\n" + app.debugDescription)
        XCTAssertTrue(key.isEnabled)
        // The transparent touch surface intentionally covers semantic buttons.
        // XCTest's element.tap can fall back to accessibility instead of a finger.
        // Coordinates exercise the actual touch resolver at the visible key centre.
        XCTAssertGreaterThan(key.frame.width, 8)
        XCTAssertGreaterThan(key.frame.height, 8)
        key.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
    }

    /// Points per second for cursor drags that should not accelerate.
    private static let slowDrag = XCUIGestureVelocity(30)

    private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    func testLongPressingALetterTypesTheChosenBanglaCharacter() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--keyboard-field-test"]
        app.launch()
        defer { app.terminate() }
        selectObadh(app)
        let prose = app.textFields["field-prose"]
        prose.tap()
        press("k", app)
        XCTAssertEqual(prose.value as? String, "ক")

        // Hold t past the 0.375 s long press and lift where it was pressed: the
        // first choice, drawn just above the key, is the one selected.
        let t = app.buttons["t"].firstMatch
        XCTAssertTrue(t.waitForExistence(timeout: 5), app.debugDescription)
        let point = t.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        point.press(forDuration: 0.8, thenDragTo: point)
        let value = prose.value as? String ?? ""
        XCTAssertTrue(value.hasPrefix("ক") && value.count == 2, "Got \(value)")
        XCTAssertNotEqual(value, "কত", "A long press must not just type t")
    }

    /// The same drags on native iPadOS 26.5 type q, q, 1 and q: a letter's
    /// secondary needs more than 45 pt of downward travel, and a flick key
    /// never slides to its neighbour.
    func testPadFlickNeedsNativeTravelAndNeverTypesANeighbour() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("Flick-down is iPad only") }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--keyboard-field-test"]
        app.launch()
        defer { app.terminate() }
        selectObadh(app)
        let email = app.textFields["field-email"]
        email.tap()
        let q = app.buttons["q"].firstMatch
        XCTAssertTrue(q.waitForExistence(timeout: 5), app.debugDescription)
        func drag(dx: CGFloat, dy: CGFloat) {
            let start = q.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.3))
            start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: dx, dy: dy)),
                        withVelocity: 300, thenHoldForDuration: 0)
        }
        drag(dx: 0, dy: 20)
        drag(dx: 0, dy: 42)
        drag(dx: 0, dy: 48)
        drag(dx: 100, dy: 0)
        XCTAssertEqual(email.value as? String, "qq1q")
    }

    func testSpacebarHoldDragMovesInsertionPointInHostField() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--keyboard-field-test"]
        app.launch()
        defer { app.terminate() }
        selectObadh(app)
        let email = app.textFields["field-email"]
        email.tap()
        for key in ["a", "b", "c", "d"] { press(key, app) }
        XCTAssertEqual(email.value as? String, "abcd")

        let space = app.buttons["Space"].firstMatch
        XCTAssertTrue(space.waitForExistence(timeout: 5), app.debugDescription)
        let start = space.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let end = start.withOffset(CGVector(dx: -30, dy: 0))
        // Slowly, so native cursor acceleration stays negligible and each 10 pt
        // is one character.
        start.press(forDuration: 0.6, thenDragTo: end, withVelocity: Self.slowDrag, thenHoldForDuration: 0.1)

        XCTAssertEqual(email.value as? String, "abcd", "A cursor drag must not insert a space")
        press("x", app)
        XCTAssertEqual(email.value as? String, "axbcd")
    }

    func testSpacebarDragCrossesWholeClustersInHostFields() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--keyboard-field-test", "--cursor-cluster-test"]
        app.launch()
        defer { app.terminate() }
        selectObadh(app)

        for (name, original, expected) in [
            ("field-latin", "aক্ষx", "aqক্ষx"),
            ("field-code", "a👩🏽‍💻x", "aq👩🏽‍💻x")
        ] {
            let field = app.textFields[name]
            field.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).tap()
            XCTAssertEqual(field.value as? String, original)
            let space = app.buttons["Space"].firstMatch
            XCTAssertTrue(space.waitForExistence(timeout: 5), app.debugDescription)
            let start = space.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            start.press(forDuration: 0.6, thenDragTo: start.withOffset(CGVector(dx: -20, dy: 0)),
                        withVelocity: Self.slowDrag, thenHoldForDuration: 0.1)
            XCTAssertEqual(field.value as? String, original)
            press("q", app)
            XCTAssertEqual(field.value as? String, expected)
        }
    }

    func testBothSmileAliasesOfferEmojiAndLiteralBeforeAutomaticReplacement() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--keyboard-field-test"]
        app.launch()
        defer { app.terminate() }
        selectObadh(app)
        let prose = app.textFields["field-prose"]
        press("123", app)
        for key in [":", ")"] { press(key, app) }
        XCTAssertEqual(prose.value as? String, ":)")
        XCTAssertTrue(app.buttons["😃"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons[":)"].exists, app.debugDescription)
        capture("emoticon-smile-before-space", app)
        press("Space", app)
        XCTAssertEqual(prose.value as? String, "😃 ")
        press("Delete", app)
        XCTAssertEqual(prose.value as? String, ":)")
        press("Space", app)
        XCTAssertEqual(prose.value as? String, ":) ")
        // Space after typing on the numbers page returns to letters, as native does.
        press("123", app)
        for key in [":", "-", ")"] { press(key, app) }
        XCTAssertEqual(prose.value as? String, ":) :-)")
        XCTAssertTrue(app.buttons["😃"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertTrue(app.buttons[":-)"].exists, app.debugDescription)
        capture("emoticon-nose-before-space", app)
        // Accept the exact literal through the real suggestion control.
        app.buttons[":-)"].tap()
        XCTAssertEqual(prose.value as? String, ":) :-) ")
        // Accepting a suggestion keeps the numbers page.
        for key in [":", "-", ")"] { press(key, app) }
        press("Space", app)
        XCTAssertEqual(prose.value as? String, ":) :-) 😃 ")
        press("123", app)
        for key in [":", ")"] { press(key, app) }
        app.buttons["😃"].tap()
        XCTAssertEqual(prose.value as? String, ":) :-) 😃 😃 ")
    }

    func testReturnActionOnNativeTextField() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--keyboard-field-test"]
        app.launch()
        defer { app.terminate() }
        selectObadh(app)
        for key in ["b", "u", "s"] { press(key, app) }
        press("Send", app)
        capture("custom-return-action", app)
        let verify = {
            XCTAssertEqual(app.staticTexts["field-action-status"].label, "field-prose: বাস")
            XCTAssertEqual(app.textFields["field-prose"].value as? String, "বাস")
        }
        let version = ProcessInfo.processInfo.operatingSystemVersion
        if version.majorVersion == 26 && version.minorVersion == 5 {
            // Keep the expected failure narrow: arbitrary lost/mutated text or a
            // different host status must still fail qualification normally.
            let text = app.textFields["field-prose"].value as? String
            XCTAssertTrue(text == "বাস" || text == "বাস ", "Unexpected Return mutation: \(text ?? "nil")")
            let status = app.staticTexts["field-action-status"].label
            XCTAssertTrue(status == "Ready" || status == "field-prose: বাস", status)
            XCTExpectFailure("KI-005: iOS 26.5 converts the public proxy newline to a space instead of invoking UITextField Return; native reference passes", failingBlock: verify)
        } else {
            verify()
        }
    }

    // Obadh must already be enabled; the existing presentation test enables it.
    func testFieldHintsCrossTheRealKeyboardServiceAndPreserveInput() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["--keyboard-field-test"]
        app.launch()
        defer { app.terminate() }
        selectObadh(app)
        let prose = app.textFields["field-prose"]
        for key in ["b", "u", "s"] { press(key, app) }
        XCTAssertTrue(app.buttons["Send"].exists)
        press("Space", app)
        XCTAssertEqual(prose.value as? String, "বাস ")
        capture("field-prose", app)
        press("a", app) // Switch away with a live phonetic word still owned.
        let proseBeforeFocusChange = try XCTUnwrap(prose.value as? String)
        XCTAssertEqual(proseBeforeFocusChange, "বাস আ")

        let email = app.textFields["field-email"]
        email.tap()
        for key in ["a", "@", "b", ".", "c"] { press(key, app) }
        XCTAssertEqual(email.value as? String, "a@b.c")
        XCTAssertEqual(prose.value as? String, proseBeforeFocusChange)
        XCTAssertTrue(app.buttons["Next"].exists)
        capture("field-email", app)

        let url = app.textFields["field-url"]
        url.tap()
        for key in ["a", ".com", "/", "b"] { press(key, app) }
        XCTAssertEqual(url.value as? String, "a.com/b")
        XCTAssertTrue(app.buttons["Go"].exists)
        capture("field-url", app)

        let number = app.textFields["field-number"]
        number.tap()
        for key in ["1", "2", "0"] { press(key, app) }
        XCTAssertEqual(number.value as? String, "120")
        XCTAssertFalse(app.buttons["a"].exists)
        press("Delete", app)
        XCTAssertEqual(number.value as? String, "12")
        capture("field-number", app)

        let decimal = app.textFields["field-decimal"]
        decimal.tap()
        for key in ["1", ".", "2"] { press(key, app) }
        XCTAssertEqual(decimal.value as? String, "1.2")

        let search = app.textFields["field-search"]
        search.tap()
        // UIKit's web-search keyboard exposes Go, including on native English,
        // even though this host assigns returnKeyType = .search.
        XCTAssertTrue(app.buttons["Go"].waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["Go"].isEnabled)
        press("a", app)
        XCTAssertTrue(app.buttons["Go"].isEnabled)
        XCTAssertTrue(app.buttons["."].exists)

        let code = app.textFields["field-code"]
        code.tap()
        for key in ["b", "u", "s"] { press(key, app) }
        XCTAssertEqual(code.value as? String, "bus")
        XCTAssertTrue(app.buttons["Done"].exists)

        let latin = app.textFields["field-latin"]
        latin.tap()
        for key in ["H", "e", "l", "l", "o"] { press(key, app) }
        XCTAssertEqual(latin.value as? String, "Hello")

        let uncorrected = app.textFields["field-uncorrected"]
        uncorrected.tap()
        for key in ["b", "u", "s"] { press(key, app) }
        let literal = try XCTUnwrap(uncorrected.value as? String)
        press("Space", app)
        XCTAssertEqual(uncorrected.value as? String, literal + " ")
        XCTAssertNotEqual(literal, "বাস")

        let multiline = app.textViews["field-multiline"]
        multiline.tap()
        for key in ["b", "u", "s"] { press(key, app) }
        press("Return", app)
        XCTAssertEqual(multiline.value as? String, "বাস\n")
        capture("field-multiline-return", app)
    }
}
