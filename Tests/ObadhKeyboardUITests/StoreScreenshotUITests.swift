import XCTest

/// App Store screenshot capture tool, not a regression test.
///
/// Each test drives one real scene (Messages, the Obadh app, Settings) into the
/// state a store screenshot shows, then hands off to the host for the capture:
/// it writes `<SHOTS_DIR>/<name>.ready` and waits until the host has written
/// `<name>.png` (`xcrun simctl io <udid> screenshot`, so the status bar override
/// and the exact device frame are what the store gets). The host script is
/// `scripts/store-screenshots.sh`. Every test skips when `SHOTS_DIR` is unset,
/// so a normal suite run never touches the simulator's Messages or theme.
///
/// Run against a Release build (no debug surfaces):
///
///     xcodebuild build-for-testing -scheme ObadhKeyboardUITests -configuration Release ...
///     TEST_RUNNER_SHOTS_DIR=/path TEST_RUNNER_SHOT_CONTACT='+1 (888) 555-1212' \
///       xcodebuild test-without-building ... -only-testing:ObadhKeyboardUITests/StoreScreenshotUITests/testCasualSpelling
@MainActor
final class StoreScreenshotUITests: XCTestCase {
    private let messages = XCUIApplication(bundleIdentifier: "com.apple.MobileSMS")
    private let obadh = XCUIApplication()

    private var env: [String: String] { ProcessInfo.processInfo.environment }

    private var shotsDir: URL {
        get throws {
            guard let path = env["SHOTS_DIR"], !path.isEmpty else {
                throw XCTSkip("Store screenshot capture runs only with SHOTS_DIR set")
            }
            return URL(fileURLWithPath: path, isDirectory: true)
        }
    }

    override func setUp() async throws {
        continueAfterFailure = false
        _ = try shotsDir
    }

    // MARK: Host handshake

    /// Asks the host to capture now (after `delay` seconds) and waits for the file.
    private func shot(_ name: String, delay: Double = 0, wait: Bool = true) throws {
        let dir = try shotsDir
        let png = dir.appendingPathComponent(name + ".png")
        try? FileManager.default.removeItem(at: png)
        try String(delay).write(to: dir.appendingPathComponent(name + ".ready"), atomically: true, encoding: .utf8)
        if wait { try waitForShot(name) }
    }

    private func waitForShot(_ name: String, timeout: TimeInterval = 90) throws {
        let png = try shotsDir.appendingPathComponent(name + ".png")
        let deadline = Date().addingTimeInterval(timeout)
        while !FileManager.default.fileExists(atPath: png.path) {
            guard Date() < deadline else { XCTFail("Host never captured \(name)"); return }
            Thread.sleep(forTimeInterval: 0.25)
        }
    }

    /// Records what the scene actually shows, so every caption is checked against
    /// real engine output rather than assumed.
    private func note(_ name: String, _ text: String) throws {
        try text.write(to: shotsDir.appendingPathComponent(name + ".txt"), atomically: true, encoding: .utf8)
    }

    private func pause(_ seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    // MARK: Messages + keyboard

    private var contact: String { env["SHOT_CONTACT"] ?? "+1 (888) 555-1212" }

    private var field: XCUIElement { messages.descendants(matching: .any)["messageBodyField"].firstMatch }

    private func key(_ label: String) -> XCUIElement {
        messages.descendants(matching: .any).matching(identifier: label).firstMatch
    }

    /// Opens the contact's thread in a fresh Messages process (no "◀ Obadh"
    /// breadcrumb) with Obadh presented.
    private func openThread() throws {
        messages.terminate()
        messages.launch()
        let title = messages.buttons["ConversationTitle"].firstMatch
        if title.waitForExistence(timeout: 4), title.label != contact {
            messages.navigationBars.buttons["BackButton"].firstMatch.tap()
        }
        if !(title.exists && title.label == contact) {
            let row = messages.staticTexts[contact].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 8), messages.debugDescription)
            row.tap()
        }
        XCTAssertTrue(field.waitForExistence(timeout: 8), messages.debugDescription)
        field.tap()
        try selectObadh()
        clearField()
    }

    private func selectObadh() throws {
        // A fresh simulator first shows the slide-to-type introduction.
        let intro = messages.buttons["Continue"].firstMatch
        if intro.waitForExistence(timeout: 2) { intro.tap(); pause(1) }
        let globe = messages.buttons["Next keyboard"].firstMatch
        XCTAssertTrue(globe.waitForExistence(timeout: 10), messages.debugDescription)
        // Obadh's keys are buttons; the system keyboard's are keys.
        if key("Space").exists, !messages.keys["a"].exists { return }
        globe.press(forDuration: 1)
        let choice = messages.staticTexts["Obadh"].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5), messages.debugDescription)
        choice.tap()
        XCTAssertTrue(key("a").waitForExistence(timeout: 10), messages.debugDescription)
    }

    private var fieldText: String {
        let value = field.value as? String ?? ""
        let placeholder = field.placeholderValue ?? ""
        return value == placeholder ? "" : value
    }

    private func clearField() {
        // A Delete right after an auto-inserted correction undoes it and teaches
        // Obadh to keep the typed spelling. Type a throwaway letter first so
        // clearing the draft never trains the keyboard.
        if !fieldText.isEmpty { key("a").tap() }
        let delete = key("Delete")
        for _ in 0..<80 where !fieldText.isEmpty {
            delete.tap()
        }
        XCTAssertEqual(fieldText, "", "Draft left in the thread")
    }

    private func type(_ text: String) {
        for character in text {
            let label = character == " " ? "Space" : String(character)
            let element = key(label)
            XCTAssertTrue(element.waitForExistence(timeout: 5), "No key \(label)")
            element.tap()
        }
    }

    private func stripContains(_ word: String, timeout: TimeInterval = 5) -> Bool {
        messages.descendants(matching: .any).matching(identifier: word).firstMatch.waitForExistence(timeout: timeout)
    }

    /// Lets transient chrome settle: key previews, the space bar's language label.
    private func settle() { pause(Double(env["SHOT_SETTLE"] ?? "4") ?? 4) }

    // MARK: Shots

    /// `valo` shows ভালো in the suggestion strip; then a whole sentence, committed.
    func testCasualSpelling() throws {
        let suffix = env["SHOT_SUFFIX"] ?? "light"
        try openThread()
        type("valo")
        let expected = env["SHOT_EXPECT"] ?? "ভালো"
        let found = stripContains(expected)
        try note("valo-\(suffix)", "field=\(fieldText)\nstrip has \(expected): \(found)\n\n\(messages.debugDescription)")
        XCTAssertTrue(found, "Strip does not offer \(expected)")
        settle()
        try shot("valo-\(suffix)")

        clearField()
        let sentence = env["SHOT_SENTENCE"] ?? "ami tomake valobashi "
        type(sentence)
        settle()
        try note("sentence-\(suffix)", "typed=\(sentence)\nfield=\(fieldText)\n\n\(messages.debugDescription)")
        try shot("sentence-\(suffix)")
        clearField()
    }

    /// The keyboard over a thread, for theme shots: a short typed message.
    func testThemedKeyboard() throws {
        let suffix = env["SHOT_SUFFIX"] ?? "light"
        let name = (env["SHOT_NAME"] ?? "theme") + "-" + suffix
        try openThread()
        type(env["SHOT_SENTENCE"] ?? "ajke akash ta khub sundor")
        settle()
        try note(name, "field=\(fieldText)\n\n\(messages.debugDescription)")
        try shot(name)
        clearField()
    }

    /// Long-press a letter: the Bangla choices popup, captured while held.
    func testLongPress() throws {
        let suffix = env["SHOT_SUFFIX"] ?? "light"
        try openThread()
        type(env["SHOT_SENTENCE"] ?? "ami ")
        settle()
        let letter = key(env["SHOT_KEY"] ?? "d")
        XCTAssertTrue(letter.waitForExistence(timeout: 5))
        // The popup lives only while the finger is down: the host captures
        // mid-press, then the release commits the first choice, which is cleared.
        try shot("longpress-\(suffix)", delay: 3.5, wait: false)
        letter.press(forDuration: 9)
        try waitForShot("longpress-\(suffix)")
        try note("longpress-\(suffix)", "field after release=\(fieldText)")
        clearField()
    }

    /// Emoji search in Bangla.
    func testEmojiSearch() throws {
        let suffix = env["SHOT_SUFFIX"] ?? "light"
        try openThread()
        let emojiKey = key("Emoji")
        XCTAssertTrue(emojiKey.waitForExistence(timeout: 5))
        emojiKey.tap()
        pause(1.5)
        try note("emoji-panel-\(suffix)", messages.debugDescription)
        // The search field is a plain hit area at the top of the panel.
        // The panel's own field, not the host's (iPad Messages has a Search field).
        let search = messages.staticTexts["Search Emoji"].firstMatch
        if search.exists {
            search.tap()
        } else {
            // Fall back to the top band of the keyboard: just above the first
            // emoji category row.
            let bottom = messages.buttons["Next keyboard"].firstMatch.frame
            let window = messages.windows.firstMatch.frame
            let y = env["SHOT_SEARCH_Y"].flatMap(Double.init) ?? Double(bottom.minY - 300)
            messages.coordinate(withNormalizedOffset: .zero)
                .withOffset(CGVector(dx: window.width / 2, dy: y)).tap()
        }
        pause(1)
        if let toggle = env["SHOT_TOGGLE_BN"], toggle == "1" {
            let en = messages.buttons["EN"].firstMatch
            if en.exists { en.tap() }
        }
        pause(1)
        type(env["SHOT_SENTENCE"] ?? "phul")
        settle()
        try note("emoji-search-\(suffix)", messages.debugDescription)
        try shot("emoji-search-\(suffix)")
    }

    // MARK: The app

    private func launchApp() {
        // Launching over another app leaves a "◀ App" breadcrumb in the status bar.
        messages.terminate()
        obadh.terminate()
        XCUIDevice.shared.press(.home)
        pause(1)
        obadh.launch()
    }

    /// First-run welcome (requires a fresh install).
    func testAppWelcome() throws {
        let suffix = env["SHOT_SUFFIX"] ?? "light"
        launchApp()
        XCTAssertTrue(obadh.buttons["Get Started"].waitForExistence(timeout: 10), obadh.debugDescription)
        settle()
        try shot("app-welcome-\(suffix)")
    }

    private func finishOnboardingIfNeeded() {
        for label in ["Get Started", "Continue", "Not now", "Done"] {
            let button = obadh.buttons[label].firstMatch
            if button.waitForExistence(timeout: 3) { button.tap(); pause(1) }
        }
        XCTAssertTrue(obadh.buttons["appearance-settings"].waitForExistence(timeout: 10), obadh.debugDescription)
    }

    /// The settings home.
    func testAppHome() throws {
        let suffix = env["SHOT_SUFFIX"] ?? "light"
        launchApp()
        finishOnboardingIfNeeded()
        settle()
        try shot("app-home-\(suffix)")
    }

    /// Applies `SHOT_THEME` (a preset id such as `illustrated_saffronSails`, or
    /// `system`) through the real Appearance screen.
    func testApplyTheme() throws {
        let theme = env["SHOT_THEME"] ?? "system"
        launchApp()
        finishOnboardingIfNeeded()
        obadh.buttons["appearance-settings"].tap()
        let target = obadh.buttons["theme-" + theme]
        if theme.hasPrefix("illustrated") {
            let segment = obadh.segmentedControls.buttons["Illustrated"]
            XCTAssertTrue(segment.waitForExistence(timeout: 5), obadh.debugDescription)
            segment.tap()
        }
        for _ in 0..<20 where !(target.exists && target.isHittable) { obadh.swipeUp() }
        XCTAssertTrue(target.isHittable, obadh.debugDescription)
        target.tap()
        let use = obadh.buttons["use-theme"]
        if use.waitForExistence(timeout: 5) {
            if env["SHOT_PREVIEW"] == "1" {
                settle()
                try shot("theme-preview-" + (env["SHOT_SUFFIX"] ?? "light"))
            }
            use.tap()
        }
        pause(1)
        obadh.terminate()
    }

    /// The voice screen, opened the way the keyboard's mic opens it.
    func testVoiceScreen() throws {
        let suffix = env["SHOT_SUFFIX"] ?? "light"
        launchApp()
        finishOnboardingIfNeeded()
        XCUIDevice.shared.system.open(URL(string: "obadh://voice?d=store-\(suffix)-\(Int(Date().timeIntervalSince1970))")!)
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"]
        if allow.waitForExistence(timeout: 3) { allow.tap() }
        XCTAssertTrue(obadh.buttons["voice.cancel"].waitForExistence(timeout: 10), obadh.debugDescription)
        pause(Double(env["SHOT_VOICE_WAIT"] ?? "6") ?? 6)
        try note("voice-\(suffix)", obadh.debugDescription)
        try shot("voice-\(suffix)")
        let cancel = obadh.buttons["voice.cancel"]
        if cancel.exists { cancel.tap() }
        let discard = obadh.buttons["Discard"]
        if discard.waitForExistence(timeout: 2) { discard.tap() }
    }

    /// Settings › Voice Typing with the model installed. `SHOT_VOICE_ON=1` turns
    /// the feature on first; `SHOT_VOICE_ON=0` turns it back off afterwards.
    func testVoiceSettings() throws {
        let suffix = env["SHOT_SUFFIX"] ?? "light"
        launchApp()
        finishOnboardingIfNeeded()
        let link = obadh.staticTexts["Voice Typing"].firstMatch
        XCTAssertTrue(link.waitForExistence(timeout: 5), obadh.debugDescription)
        link.tap()
        let toggle = obadh.switches["Voice Typing"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5), obadh.debugDescription)
        let isOn = (toggle.value as? String) == "1"
        let want = env["SHOT_VOICE_ON"] ?? "1"
        if (want == "1") != isOn { toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap() }
        if want == "0" { return }
        settle()
        try note("voice-settings-\(suffix)", obadh.debugDescription)
        try shot("voice-settings-\(suffix)")
    }

    // MARK: Setup

    /// Adds Obadh in Settings ▸ General ▸ Keyboard ▸ Keyboards (fresh install).
    func testEnableKeyboard() throws {
        let settings = XCUIApplication(bundleIdentifier: "com.apple.Preferences")
        settings.terminate()
        settings.launch()
        for _ in 0..<5 where settings.navigationBars.buttons["BackButton"].firstMatch.exists {
            settings.navigationBars.buttons["BackButton"].firstMatch.tap()
        }
        let general = settings.staticTexts["General"].firstMatch
        XCTAssertTrue(general.waitForExistence(timeout: 10))
        general.tap()
        let keyboard = settings.staticTexts["Keyboard"].firstMatch
        for _ in 0..<4 where !keyboard.isHittable { settings.swipeUp() }
        XCTAssertTrue(keyboard.waitForExistence(timeout: 5))
        keyboard.tap()
        let keyboards = settings.cells["KEYBOARDS"].firstMatch
        XCTAssertTrue(keyboards.waitForExistence(timeout: 5))
        keyboards.tap()
        if !settings.cells.containing(.staticText, identifier: "Obadh").firstMatch.exists {
            let addKeyboard = settings.cells["AddNewKeyboard"].firstMatch
            XCTAssertTrue(addKeyboard.waitForExistence(timeout: 5), settings.debugDescription)
            addKeyboard.tap()
            let obadhRow = settings.staticTexts["Obadh"].firstMatch
            XCTAssertTrue(obadhRow.waitForExistence(timeout: 5), settings.debugDescription)
            obadhRow.tap()
        }
        settings.terminate()
    }
}
