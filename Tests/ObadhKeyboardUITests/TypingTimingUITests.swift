#if DEBUG
import ObjectiveC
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

    /// Ten sentences typed into the prose field with real touches, for the
    /// typing-path signposts (docs/typing-timing.md). Each press is one
    /// synthesized touch: letters are held 60 ms and the space
    /// `OBADH_SPACE_HOLD_MS` (80 by default; give xcodebuild
    /// `TEST_RUNNER_OBADH_SPACE_HOLD_MS`), with 250 ms from one touch-down to
    /// the next. Obadh must be enabled on the simulator.
    func testRealSpacesForTiming() throws {
        continueAfterFailure = false
        let hold = Double(ProcessInfo.processInfo.environment["OBADH_SPACE_HOLD_MS"] ?? "") ?? 80
        let app = XCUIApplication()
        app.launchArguments = ["--keyboard-field-test"]
        app.launch()
        defer { app.terminate() }
        let globe = app.buttons["Next keyboard"].firstMatch
        XCTAssertTrue(globe.waitForExistence(timeout: 10), app.debugDescription)
        globe.press(forDuration: 1)
        let choice = app.staticTexts["Obadh"].firstMatch
        XCTAssertTrue(choice.waitForExistence(timeout: 5), app.debugDescription)
        choice.tap()
        app.textFields["field-prose"].tap()
        var centres: [Character: CGPoint] = [:]
        let sentences = ["ami ajke office e jabo na", "tumi kemon acho", "amar bari dhakay", "bhat kheye ghumabo",
                         "kalke onek brishti hoyeche", "ei boi ta onek valo", "amra sobai mile khelbo",
                         "ma amake dakche", "rastay onek jam", "shuvo jonmodin bondhu"]
        for character in Set(sentences.joined()) {
            let label = character == " " ? "Space" : String(character)
            let key = app.buttons.matching(NSPredicate(format: "label ==[c] %@", label)).firstMatch
            XCTAssertTrue(key.waitForExistence(timeout: 5), "Missing key: \(label)\n" + app.debugDescription)
            centres[character] = CGPoint(x: key.frame.midX, y: key.frame.midY)
        }
        let touch = try SynthesizedTouch()
        Thread.sleep(forTimeInterval: 2)
        for sentence in sentences {
            for character in sentence + " " {
                let started = Date()
                try touch.press(at: centres[character]!, for: (character == " " ? hold : 60) / 1000)
                Thread.sleep(forTimeInterval: max(0, 0.25 - Date().timeIntervalSince(started)))
            }
        }
        Thread.sleep(forTimeInterval: 2)
    }
}

/// One finger down at a point and up after a given time, through XCTest's
/// event synthesis, which the public API offers only for whole gestures.
@MainActor
private struct SynthesizedTouch {
    private typealias Begin = @convention(c) (AnyObject, Selector, CGPoint, Double) -> AnyObject
    private typealias Lift = @convention(c) (AnyObject, Selector, Double) -> Void
    private typealias MakeRecord = @convention(c) (AnyObject, Selector, NSString, Int) -> AnyObject
    private typealias Add = @convention(c) (AnyObject, Selector, AnyObject) -> Void
    private typealias Send = @convention(c) (AnyObject, Selector, UnsafeMutablePointer<NSError?>?) -> Bool
    private let pathClass: AnyClass
    private let recordClass: AnyClass
    private let begin: (Selector, Begin)
    private let lift: (Selector, Lift)
    private let make: (Selector, MakeRecord)
    private let add: (Selector, Add)
    private let send: (Selector, Send)

    init() throws {
        pathClass = try XCTUnwrap(NSClassFromString("XCPointerEventPath"))
        recordClass = try XCTUnwrap(NSClassFromString("XCSynthesizedEventRecord"))
        func implementation<T>(_ type: AnyClass, _ name: String, as: T.Type) throws -> (Selector, T) {
            let selector = NSSelectorFromString(name)
            XCTAssertTrue(type.instancesRespond(to: selector), "XCTest no longer has \(name)")
            let method = try XCTUnwrap(class_getMethodImplementation(type, selector))
            return (selector, unsafeBitCast(method, to: T.self))
        }
        begin = try implementation(pathClass, "initForTouchAtPoint:offset:", as: Begin.self)
        lift = try implementation(pathClass, "liftUpAtOffset:", as: Lift.self)
        make = try implementation(recordClass, "initWithName:interfaceOrientation:", as: MakeRecord.self)
        add = try implementation(recordClass, "addPointerEventPath:", as: Add.self)
        send = try implementation(recordClass, "synthesizeWithError:", as: Send.self)
    }

    private func allocate(_ type: AnyClass) throws -> AnyObject {
        try XCTUnwrap((type as AnyObject).perform(NSSelectorFromString("alloc"))).takeUnretainedValue()
    }

    func press(at point: CGPoint, for seconds: Double) throws {
        let path = begin.1(try allocate(pathClass), begin.0, point, 0)
        lift.1(path, lift.0, seconds)
        let record = make.1(try allocate(recordClass), make.0, "press" as NSString, UIInterfaceOrientation.portrait.rawValue)
        add.1(record, add.0, path)
        var error: NSError?
        XCTAssertTrue(send.1(record, send.0, &error), "\(String(describing: error))")
    }
}
#endif
