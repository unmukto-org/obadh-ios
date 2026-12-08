import ObjectiveC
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

    /// The simulator's own sample thread: the only kind the simulator can send
    /// in (a new thread to another number cannot send, and Messages does not
    /// match contact cards to the sample threads).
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
            // iPhone shows one pane; iPad keeps the list beside the thread.
            let back = messages.navigationBars.buttons["BackButton"].firstMatch
            if back.exists { back.tap() }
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
        try sendConversation()
    }

    /// Simulator Messages keeps a thread only for the life of its process, so a
    /// scene that wants a conversation behind it sends `SHOT_MESSAGES` (lines
    /// separated by `|`) itself, typed with Obadh. A trailing space on a line
    /// lets the last word's correction apply before sending.
    private func sendConversation() throws {
        let lines = (env["SHOT_MESSAGES"] ?? "").split(separator: "|").map(String.init)
        var sent: [String] = []
        for line in lines {
            type(line)
            pause(0.6)
            sent.append(fieldText)
            let send = messages.buttons["sendButton"].firstMatch
            XCTAssertTrue(send.waitForExistence(timeout: 5), messages.debugDescription)
            send.tap()
            pause(1.5)
        }
        if !sent.isEmpty { try note("sent", sent.joined(separator: "\n")) }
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
            // Avro capitals (S, O, T, ...) are typed with Shift, as a person would.
            if character.isUppercase {
                let shift = key("Shift")
                XCTAssertTrue(shift.waitForExistence(timeout: 5), "No Shift key")
                shift.tap()
            }
            var label = character == " " ? "Space" : String(character).lowercased()
            if character.isUppercase, key(String(character)).waitForExistence(timeout: 1) { label = String(character) }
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

    /// Sends `SHOT_MESSAGES` and stops: a check of what the lines type as.
    func testSendMessages() throws {
        try openThread()
    }

    private func searchKlipy() -> XCUIElement {
        for query in [messages.otherElements["Search KLIPY"], messages.buttons["Search KLIPY"], messages.searchFields["Search KLIPY"]]
        where query.firstMatch.exists { return query.firstMatch }
        XCTFail("No KLIPY search field\n\(messages.debugDescription)")
        return messages.otherElements["Search KLIPY"].firstMatch
    }

    private func openMediaPanel() {
        let emojiKey = key("Emoji")
        XCTAssertTrue(emojiKey.waitForExistence(timeout: 5), messages.debugDescription)
        emojiKey.tap()
        pause(1.5)
        let entry = messages.buttons["GIFs and stickers"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout: 5), messages.debugDescription)
        entry.tap()
        pause(1.5)
        let turnOn = messages.buttons["Turn On"].firstMatch
        if turnOn.exists { turnOn.tap(); pause(1) }
    }

    /// GIFs or stickers (`SHOT_TAB`), searched for `SHOT_QUERY` (EN/বাং with
    /// `SHOT_TOGGLE_BN=1`). With `SHOT_SEND_INDEX=n` the n-th result (from 0)
    /// is copied, pasted and sent first, and the panel opened again for the shot.
    func testMediaPanel() throws {
        let suffix = env["SHOT_SUFFIX"] ?? "light"
        let tab = env["SHOT_TAB"] ?? "GIFs"
        try openThread()
        if let draft = env["SHOT_SENTENCE"] { type(draft) }
        // The panel remembers the search language, so switch it once.
        var needsBangla = env["SHOT_TOGGLE_BN"] == "1"
        func search(_ query: String) {
            searchKlipy().tap()
            pause(1)
            if needsBangla {
                needsBangla = false
                // The language button lives inside the search field, which is one
                // accessibility element, so tap it by position: left of the hidden
                // clear button and the KLIPY mark (SHOT_LANG_DX points from the
                // field's trailing edge).
                let field = messages.searchFields["Search KLIPY"].firstMatch
                XCTAssertTrue(field.waitForExistence(timeout: 3), messages.debugDescription)
                let dx = env["SHOT_LANG_DX"].flatMap(Double.init) ?? 148
                field.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                    .withOffset(CGVector(dx: -dx, dy: 0)).tap()
                pause(0.5)
            }
            type(query)
            pause(1)
            let enter = messages.buttons.matching(NSPredicate(format: "label IN %@", ["Search", "search", "Done", "done", "Return", "return"])).firstMatch
            if enter.exists { enter.tap() }
            pause(Double(env["SHOT_MEDIA_WAIT"] ?? "8") ?? 8)
        }
        openMediaPanel()
        let tabButton = messages.buttons[tab].firstMatch
        XCTAssertTrue(tabButton.waitForExistence(timeout: 5), messages.debugDescription)
        tabButton.tap()
        pause(2)
        if let index = env["SHOT_SEND_INDEX"].flatMap(Int.init) {
            search(env["SHOT_SEND_QUERY"] ?? env["SHOT_QUERY"] ?? "")
            let tile = messages.cells.matching(NSPredicate(format: "label CONTAINS[c] %@", tab == "Stickers" ? "sticker" : "GIF")).element(boundBy: index)
            XCTAssertTrue(tile.waitForExistence(timeout: 10), messages.debugDescription)
            tile.tap()
            pause(3)
            field.tap()
            pause(1)
            var paste = messages.menuItems["Paste"]
            if !paste.waitForExistence(timeout: 2) { field.tap(); pause(1); paste = messages.menuItems["Paste"] }
            XCTAssertTrue(paste.waitForExistence(timeout: 3), messages.debugDescription)
            paste.tap()
            pause(3)
            messages.buttons["sendButton"].firstMatch.tap()
            pause(4)
            if env["SHOT_AFTER_SEND"] == "keyboard" {
                if let draft = env["SHOT_SENTENCE_AFTER"] { type(draft) }
                settle()
                try note("media-\(suffix)", messages.debugDescription)
                try shot("media-\(suffix)")
                clearField()
                return
            }
            if !messages.buttons[tab].firstMatch.exists { openMediaPanel() }
            messages.buttons[tab].firstMatch.tap()
            pause(2)
        }
        if let query = env["SHOT_QUERY"] { search(query) } else { pause(Double(env["SHOT_MEDIA_WAIT"] ?? "8") ?? 8) }
        try note("media-\(suffix)", messages.debugDescription)
        try shot("media-\(suffix)", delay: Double(env["SHOT_DELAY"] ?? "0") ?? 0)
    }

    /// One swipe across `SHOT_SWIPE` (letters), slow enough that the host
    /// captures the trail mid-word (`SHOT_SWIPE_AT` seconds in). Needs the
    /// swipe switch on (Settings > Swipe to Type, or the DEBUG channel).
    func testSwipe() throws {
        let suffix = env["SHOT_SUFFIX"] ?? "light"
        try openThread()
        if let draft = env["SHOT_SENTENCE"] { type(draft) }
        settle()
        let letters = env["SHOT_SWIPE"] ?? "bhalo"
        try shot("swipe-\(suffix)", delay: Double(env["SHOT_SWIPE_AT"] ?? "1.2") ?? 1.2, wait: false)
        try swipe(letters, speed: CGFloat(Double(env["SHOT_SWIPE_SPEED"] ?? "160") ?? 160))
        try waitForShot("swipe-\(suffix)")
        pause(1.5)
        try note("swipe-\(suffix)", "field after swipe=\(fieldText)")
        if env["SHOT_SWIPE_AFTER"] == "1" {
            settle()
            try shot("swipe-after-\(suffix)")
        }
        clearField()
    }

    private func keyCenter(_ title: String) -> CGPoint {
        let element = messages.buttons.matching(NSPredicate(format: "label ==[c] %@", title)).firstMatch
        XCTAssertTrue(element.waitForExistence(timeout: 5), "Missing key \(title)")
        return CGPoint(x: element.frame.midX, y: element.frame.midY)
    }

    /// One finger down at the first letter, through the rest at `speed` points
    /// a second, and up at the last. XCTest's public gestures only draw straight
    /// lines, so this builds the event path (as KeyboardSwipeTypingUITests does).
    private func swipe(_ letters: String, speed: CGFloat) throws {
        let keys = letters.map { keyCenter(String($0)) }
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
            let steps = max(1, Int(hypot(to.x - from.x, to.y - from.y) / speed * 60))
            for step in 1...steps {
                let fraction = CGFloat(step) / CGFloat(steps)
                time += 1.0 / 60
                move.1(path, move.0, CGPoint(x: from.x + (to.x - from.x) * fraction, y: from.y + (to.y - from.y) * fraction), time)
            }
            time += 0.04
        }
        lift.1(path, lift.0, time + 0.03)
        let record = make.1(try allocate(recordClass), make.0, "swipe \(letters)" as NSString, UIInterfaceOrientation.portrait.rawValue)
        add.1(record, add.0, path)
        var error: NSError?
        XCTAssertTrue(send.1(record, send.0, &error), String(describing: error))
    }

    /// Taps keys for `text` as one synthesized event sequence at a human pace,
    /// for video (XCTest's own taps take over a second each). Key centres are
    /// read once, unshifted; capitals tap Shift first.
    /// `SHOT_TYPE_INTERVAL` sets the requested gap between keys; the synthesized
    /// record plays back at about twice the requested pace, so 0.34 lands near
    /// 0.17 s a key.
    private func typeFast(_ text: String, interval: Double? = nil) throws {
        let interval = interval ?? Double(env["SHOT_TYPE_INTERVAL"] ?? "0.17") ?? 0.17
        var centres: [String: CGPoint] = [:]
        func centre(_ label: String) -> CGPoint {
            if let point = centres[label] { return point }
            let element = key(label)
            XCTAssertTrue(element.waitForExistence(timeout: 5), "No key \(label)")
            let point = CGPoint(x: element.frame.midX, y: element.frame.midY)
            centres[label] = point
            return point
        }
        var taps: [(CGPoint, Double)] = []
        var time = 0.05
        var seed: UInt32 = 7
        func jitter() -> Double { seed = seed &* 1_103_515_245 &+ 12_345; return Double(seed % 1000) / 1000 * 0.08 - 0.03 }
        for character in text {
            if character.isUppercase {
                taps.append((centre("Shift"), time)); time += interval * 0.8
            }
            let label = character == " " ? "Space" : String(character).lowercased()
            taps.append((centre(label), time))
            time += interval + jitter() + (character == " " ? 0.12 : 0)
        }
        try synthesizeTaps(taps, name: "type \(text)")
        pause(time + 0.3)
    }

    private func synthesizeTaps(_ taps: [(CGPoint, Double)], name: String) throws {
        let pathClass: AnyClass = try XCTUnwrap(NSClassFromString("XCPointerEventPath"))
        let recordClass: AnyClass = try XCTUnwrap(NSClassFromString("XCSynthesizedEventRecord"))
        typealias Begin = @convention(c) (AnyObject, Selector, CGPoint, Double) -> AnyObject
        typealias Lift = @convention(c) (AnyObject, Selector, Double) -> Void
        typealias MakeRecord = @convention(c) (AnyObject, Selector, NSString, Int) -> AnyObject
        typealias Add = @convention(c) (AnyObject, Selector, AnyObject) -> Void
        typealias Send = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>?) -> Bool
        func implementation<T>(_ type: AnyClass, _ selectorName: String, as: T.Type) throws -> (Selector, T) {
            let selector = NSSelectorFromString(selectorName)
            let method = try XCTUnwrap(class_getMethodImplementation(type, selector))
            return (selector, unsafeBitCast(method, to: T.self))
        }
        func allocate(_ type: AnyClass) throws -> AnyObject {
            try XCTUnwrap((type as AnyObject).perform(NSSelectorFromString("alloc"))).takeUnretainedValue()
        }
        let begin = try implementation(pathClass, "initForTouchAtPoint:offset:", as: Begin.self)
        let lift = try implementation(pathClass, "liftUpAtOffset:", as: Lift.self)
        let make = try implementation(recordClass, "initWithName:interfaceOrientation:", as: MakeRecord.self)
        let add = try implementation(recordClass, "addPointerEventPath:", as: Add.self)
        let send = try implementation(recordClass, "synthesizeWithError:", as: Send.self)
        let record = make.1(try allocate(recordClass), make.0, name as NSString, UIInterfaceOrientation.portrait.rawValue)
        for (point, offset) in taps {
            let path = begin.1(try allocate(pathClass), begin.0, point, offset)
            lift.1(path, lift.0, offset + 0.06)
            add.1(record, add.0, path)
        }
        var error: NSError?
        XCTAssertTrue(send.1(record, send.0, &error), String(describing: error))
    }

    /// Video footage: runs `SHOT_STEPS`, steps separated by `|`:
    /// `type:<roman>`, `send`, `wait:<s>`, `swipe:<letters>`, `mark:<name>`,
    /// `media:<GIFs|Stickers>`, `query:<roman>` (Bangla search), `tile:<n>`,
    /// `paste`, `voice:<seconds on the voice screen>`, `key:<identifier>`, `emoji:<roman>`, `pick:<label>`, `field:<name>`, `dump:<name>`. Each `mark` records the wall-clock time in `marks.txt`, so the
    /// host can cut the recording.
    func testVideo() throws {
        try openThread()
        var marks: [String] = []
        func mark(_ name: String) { marks.append("\(name) \(Date().timeIntervalSince1970)") }
        var tab = "GIFs"
        mark("start")
        for step in (env["SHOT_STEPS"] ?? "").split(separator: "|").map(String.init) {
            let parts = step.split(separator: ":", maxSplits: 1).map(String.init)
            let arg = parts.count > 1 ? parts[1] : ""
            switch parts[0] {
            case "type": try typeFast(arg)
            case "send":
                messages.buttons["sendButton"].firstMatch.tap(); pause(1.2)
            case "wait": pause(Double(arg) ?? 1)
            case "globe":
                // The system's Next keyboard button: cycles to the native keyboard
                // and back, for side-by-side comparisons.
                messages.buttons["Next keyboard"].firstMatch.tap(); pause(1.5)
            case "shot":
                try XCUIScreen.main.screenshot().pngRepresentation
                    .write(to: shotsDir.appendingPathComponent(arg + ".png"))
            case "swipe": try swipe(arg, speed: 700); pause(0.8)
            case "mark": mark(arg)
            case "emoji":
                // The emoji panel's own search, in Bangla, typed like a person.
                key("Emoji").tap()
                pause(1.0)
                let search = messages.staticTexts["Search Emoji"].firstMatch
                XCTAssertTrue(search.waitForExistence(timeout: 5), messages.debugDescription)
                search.tap()
                pause(0.8)
                let en = messages.buttons["EN"].firstMatch
                if en.exists { en.tap(); pause(0.5) }
                try typeFast(arg)
                pause(Double(env["SHOT_EMOJI_WAIT"] ?? "1.2") ?? 1.2)
            case "pick":
                // An emoji (or any element) by its accessibility label.
                let item = messages.descendants(matching: .any)[arg].firstMatch
                XCTAssertTrue(item.waitForExistence(timeout: 5), messages.debugDescription)
                item.tap()
                pause(0.6)
            case "dump":
                try note("dump-" + arg, messages.debugDescription)
            case "field":
                try note("field-" + (arg.isEmpty ? "now" : arg), "field=" + ((field.value as? String) ?? ""))
            case "key":
                // One key by its identifier (layer switches, punctuation). A
                // trailing `~` makes it optional (the layer may have switched back).
                let optional = arg.hasSuffix("~")
                let k = key(optional ? String(arg.dropLast()) : arg)
                if optional && !k.waitForExistence(timeout: 1) { break }
                XCTAssertTrue(k.waitForExistence(timeout: 5), "No key \(arg)")
                k.tap()
                pause(Double(env["SHOT_KEY_GAP"] ?? "0.22") ?? 0.22)
            case "voice":
                // Obadh's mic at the start of the suggestion strip (not the
                // system dictation key); it opens the app's voice screen.
                let mic = messages.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH %@", "Voice typing")).firstMatch
                XCTAssertTrue(mic.waitForExistence(timeout: 5), messages.debugDescription)
                mic.tap()
                let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"].firstMatch
                if allow.waitForExistence(timeout: 2) { allow.tap() }
                XCTAssertTrue(obadh.buttons["voice.cancel"].waitForExistence(timeout: 10), obadh.debugDescription)
                pause(Double(arg) ?? 4)
            case "media":
                tab = arg.isEmpty ? "GIFs" : arg
                openMediaPanel()
                let button = messages.buttons[tab].firstMatch
                XCTAssertTrue(button.waitForExistence(timeout: 5), messages.debugDescription)
                button.tap(); pause(1.5)
            case "query":
                searchKlipy().tap(); pause(0.8)
                let search = messages.searchFields["Search KLIPY"].firstMatch
                XCTAssertTrue(search.waitForExistence(timeout: 3), messages.debugDescription)
                search.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                    .withOffset(CGVector(dx: -(env["SHOT_LANG_DX"].flatMap(Double.init) ?? 148), dy: 0)).tap()
                pause(0.5)
                try typeFast(arg)
                // Submit with the keyboard's Search key, as a person would.
                let enter = messages.buttons.matching(NSPredicate(format: "label IN %@", ["Search", "search", "Done", "done", "Return", "return"])).firstMatch
                if enter.exists { enter.tap() }
                pause(Double(env["SHOT_MEDIA_WAIT"] ?? "6") ?? 6)
            case "tile":
                let tile = messages.cells.matching(NSPredicate(format: "label CONTAINS[c] %@", tab == "Stickers" ? "sticker" : "GIF")).element(boundBy: Int(arg) ?? 0)
                XCTAssertTrue(tile.waitForExistence(timeout: 10), messages.debugDescription)
                tile.tap(); pause(1.5)
            case "paste":
                field.tap(); pause(0.8)
                var paste = messages.menuItems["Paste"]
                if !paste.waitForExistence(timeout: 2) { field.tap(); pause(0.8); paste = messages.menuItems["Paste"] }
                XCTAssertTrue(paste.waitForExistence(timeout: 3), messages.debugDescription)
                paste.tap(); pause(2)
            default: XCTFail("Unknown step \(step)")
            }
        }
        mark("end")
        try note("marks", marks.joined(separator: "\n"))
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
        // A photo theme is found by its name (`SHOT_THEME_NAME`), as a person would.
        let target = env["SHOT_THEME_NAME"].map {
            obadh.buttons.matching(NSPredicate(format: "label CONTAINS %@", $0)).firstMatch
        } ?? obadh.buttons["theme-" + theme]
        if let name = env["SHOT_SEGMENT"] ?? (theme.hasPrefix("illustrated") ? "Illustrated" : nil) {
            let segment = obadh.segmentedControls.buttons[name]
            for _ in 0..<6 where !(segment.exists && segment.isHittable) { obadh.swipeUp() }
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

    /// Makes a keyboard theme from a photo, the way a person would: Appearance,
    /// Create from a Photo, pick it, crop, style the keys, use it.
    /// `SHOT_PHOTO_AT` is where to tap in the system picker; `SHOT_PHOTO_NAME`
    /// names the theme; `SHOT_AUTO_STYLE=1` taps Auto Style.
    func testPhotoTheme() throws {
        launchApp()
        finishOnboardingIfNeeded()
        obadh.buttons["appearance-settings"].tap()
        let add = obadh.buttons["add-photo-theme"]
        for _ in 0..<10 where !(add.exists && add.isHittable) { obadh.swipeUp() }
        XCTAssertTrue(add.waitForExistence(timeout: 5), obadh.debugDescription)
        pause(Double(env["SHOT_HOLD"] ?? "1.2") ?? 1.2)
        add.tap()
        // The system picker runs out of process; its cells show up under the app.
        // Its grid is not reachable as elements, so tap the cell by position
        // (`SHOT_PHOTO_AT`, normalized; default the first cell, newest photo).
        pause(Double(env["SHOT_PICKER_WAIT"] ?? "4") ?? 4)
        let at = (env["SHOT_PHOTO_AT"] ?? "0.14,0.36").split(separator: ",").compactMap { Double($0) }
        obadh.coordinate(withNormalizedOffset: CGVector(dx: at[0], dy: at[1])).tap()
        let next = obadh.buttons["next-photo-theme"]
        XCTAssertTrue(next.waitForExistence(timeout: 20), obadh.debugDescription)
        pause(1.5)
        if let name = env["SHOT_PHOTO_NAME"] {
            let field = obadh.textFields["photo-theme-name"]
            if field.waitForExistence(timeout: 3) {
                field.tap()
                field.press(forDuration: 1.0)
                if obadh.menuItems["Select All"].waitForExistence(timeout: 2) { obadh.menuItems["Select All"].tap() }
                field.typeText(name)
            }
        }
        next.tap()
        let save = obadh.buttons["save-photo-theme"]
        XCTAssertTrue(save.waitForExistence(timeout: 10), obadh.debugDescription)
        pause(1.5)
        let auto = obadh.buttons["suggest-photo-key-style"]
        if env["SHOT_AUTO_STYLE"] == "1", auto.exists { auto.tap(); pause(4) }
        pause(1.2)
        if env["SHOT_SNAP"] == "1" {
            try shot("photo-editor")
            obadh.swipeUp(velocity: .slow); pause(1.0)
            try shot("photo-editor-keys")
        }
        if env["SHOT_NO_SAVE"] == "1" {
            obadh.buttons["Cancel"].firstMatch.tap(); pause(1)
            obadh.terminate(); return
        }
        save.tap()
        pause(Double(env["SHOT_AFTER"] ?? "2") ?? 2)
        obadh.terminate()
    }

    /// The key controls of a photo theme, moved slowly by hand for film footage:
    /// Transparency swept, Key Borders on, Border Definition swept. Cancels at the
    /// end so no extra theme is saved.
    func testPhotoKeys() throws {
        launchApp()
        finishOnboardingIfNeeded()
        obadh.buttons["appearance-settings"].tap()
        let add = obadh.buttons["add-photo-theme"]
        for _ in 0..<10 where !(add.exists && add.isHittable) { obadh.swipeUp() }
        XCTAssertTrue(add.waitForExistence(timeout: 5), obadh.debugDescription)
        add.tap()
        pause(Double(env["SHOT_PICKER_WAIT"] ?? "4") ?? 4)
        let at = (env["SHOT_PHOTO_AT"] ?? "0.14,0.36").split(separator: ",").compactMap { Double($0) }
        obadh.coordinate(withNormalizedOffset: CGVector(dx: at[0], dy: at[1])).tap()
        let next = obadh.buttons["next-photo-theme"]
        XCTAssertTrue(next.waitForExistence(timeout: 20), obadh.debugDescription)
        pause(2)
        next.tap()
        XCTAssertTrue(obadh.buttons["save-photo-theme"].waitForExistence(timeout: 10), obadh.debugDescription)
        pause(1.5)
        func sweep(_ slider: XCUIElement, _ from: Double, _ to: Double, steps: Int = 14) {
            for i in 0...steps {
                slider.adjust(toNormalizedSliderPosition: CGFloat(from + (to - from) * Double(i) / Double(steps)))
                pause(0.08)
            }
        }
        let transparency = obadh.sliders["Key Transparency"]
        XCTAssertTrue(transparency.waitForExistence(timeout: 5), obadh.debugDescription)
        sweep(transparency, 0.0, 1.0)
        pause(0.6)
        sweep(transparency, 1.0, 0.55, steps: 7)
        pause(1)
        let borders = obadh.switches["Key Borders"].firstMatch
        if borders.exists {
            borders.coordinate(withNormalizedOffset: CGVector(dx: 0.93, dy: 0.5)).tap()
            pause(1.2)
            let strength = obadh.sliders["Border Definition"]
            if strength.waitForExistence(timeout: 3) {
                sweep(strength, 0.0, 1.0)
                pause(0.5)
                sweep(strength, 1.0, 0.6, steps: 6)
            }
        }
        pause(1.5)
        try note("photo-keys", obadh.debugDescription)
        obadh.buttons["Cancel"].firstMatch.tap()
        pause(1)
        obadh.terminate()
    }

    /// Browses the theme collections the way a person would, for film footage.
    /// `SHOT_SEGMENTS` is a `|` list of collection names to visit in order.
    func testBrowseThemes() throws {
        launchApp()
        finishOnboardingIfNeeded()
        obadh.buttons["appearance-settings"].tap()
        pause(1.5)
        let picker = obadh.segmentedControls["theme-collection"]
        for name in (env["SHOT_SEGMENTS"] ?? "Daylight|After Dark|Illustrated|Colors").split(separator: "|") {
            let seg = obadh.segmentedControls.buttons[String(name)]
            for _ in 0..<6 where !(seg.exists && seg.isHittable) { obadh.swipeUp() }
            XCTAssertTrue(seg.waitForExistence(timeout: 5), obadh.debugDescription)
            seg.tap()
            pause(1.4)
            if env["SHOT_SNAP"] == "1" { try shot("themes-" + name.lowercased().replacingOccurrences(of: " ", with: "-")) }
            if env["SHOT_SCROLL"] == "1" { obadh.swipeUp(velocity: .slow); pause(1.0) }
        }
        _ = picker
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
        // A punctuation key tapped after speaking, as a person would (`Question mark`).
        if let mark = env["SHOT_VOICE_TAP"] {
            let key = obadh.buttons[mark].firstMatch
            if key.waitForExistence(timeout: 2) { key.tap(); pause(0.6) }
        }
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
        // SHOT_VOICE_PREPARE=1: download the model and allow the microphone,
        // as a user would, so the voice screen can listen.
        if env["SHOT_VOICE_PREPARE"] == "1" {
            let download = obadh.buttons["Download"].firstMatch
            if download.waitForExistence(timeout: 3) { download.tap() }
            // Installed: the row reads "Bangla Voice, <size>".
            let installed = obadh.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Bangla Voice, ")).firstMatch
            XCTAssertTrue(installed.waitForExistence(timeout: 300), obadh.debugDescription)
            let allow = obadh.buttons["Allow Microphone"].firstMatch
            if allow.waitForExistence(timeout: 3) {
                allow.tap()
                let system = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow"].firstMatch
                if system.waitForExistence(timeout: 5) { system.tap() }
            }
        }
        settle()
        try note("voice-settings-\(suffix)", obadh.debugDescription)
        try shot("voice-settings-\(suffix)")
    }

    /// Sets the settings switch labelled `SHOT_SWITCH` to `SHOT_SWITCH_ON`
    /// (1 or 0) in the app, as a user would.
    func testSetSwitch() throws {
        let label = env["SHOT_SWITCH"] ?? "Swipe Typing"
        let want = env["SHOT_SWITCH_ON"] ?? "1"
        launchApp()
        finishOnboardingIfNeeded()
        let toggle = obadh.switches[label].firstMatch
        for _ in 0..<8 where !(toggle.exists && toggle.isHittable) { obadh.swipeUp() }
        XCTAssertTrue(toggle.isHittable, obadh.debugDescription)
        if ((toggle.value as? String) == "1") != (want == "1") {
            toggle.switches.firstMatch.exists ? toggle.switches.firstMatch.tap() : toggle.tap()
        }
        pause(1)
        XCTAssertEqual(toggle.value as? String, want, obadh.debugDescription)
        obadh.terminate()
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
