import UIKit
import XCTest

/// Swipe typing through the production touch surface, controller, engine and
/// bundled vocabulary. The finger here is scripted; these tests are about
/// routing (what is a tap, what is a swipe, what reaches the document), not
/// about how well people's swipes decode. docs/swipe-typing.md has that.
@MainActor
final class KeyboardSwipeTypingTests: XCTestCase {
    private final class Finger: UITouch {
        var point: CGPoint
        var time: TimeInterval
        init(_ point: CGPoint, time: TimeInterval = 1) {
            self.point = point
            self.time = time
            super.init()
        }
        override func location(in view: UIView?) -> CGPoint { point }
        override var timestamp: TimeInterval { time }
    }

    private final class Recorder: KeyboardTouchSurfaceViewDelegate {
        var beginnings: [KeyboardKey] = []
        var moves: [KeyboardKey] = []
        var keys: [KeyboardKey] = []
        var cancellations = 0
        var swipeBeginnings: [[SwipePoint]] = []
        var swipeContinuations = 0
        var swipes: [[SwipePoint]] = []
        var fallbacks: [KeyboardKey?] = []
        var swipeCancellations = 0
        var cursorDragBeginnings = 0
        var allowsLongPress = false
        var longPressEnds = 0
        func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didBegin key: KeyboardKey) { beginnings.append(key) }
        func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didMoveTo key: KeyboardKey) { moves.append(key) }
        func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didUpdateFlickProgress progress: CGFloat, on key: KeyboardKey) {}
        func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didEnd key: KeyboardKey?, flickedDown: Bool) {
            if let key { keys.append(key) }
        }
        func keyboardTouchSurfaceDidCancel(_ view: KeyboardTouchSurfaceView) { cancellations += 1 }
        func keyboardTouchSurfaceDidBeginCursorDrag(_ view: KeyboardTouchSurfaceView) { cursorDragBeginnings += 1 }
        func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, shouldBeginLongPressOn key: KeyboardKey) -> Bool { allowsLongPress }
        func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didEndLongPressAt point: CGPoint) { longPressEnds += 1 }
        func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didBeginSwipe points: [SwipePoint]) {
            swipeBeginnings.append(points)
        }
        func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didContinueSwipe points: [SwipePoint]) {
            swipeContinuations += 1
        }
        func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didEndSwipe points: [SwipePoint], fallbackKey: KeyboardKey?) {
            swipes.append(points)
            fallbacks.append(fallbackKey)
        }
        func keyboardTouchSurfaceDidCancelSwipe(_ view: KeyboardTouchSurfaceView) { swipeCancellations += 1 }
    }

    // A 390 pt phone keyboard: letters 39 pt apart, rows 54 pt apart.
    private static let pitch: CGFloat = 39
    private static let rowHeight: CGFloat = 54

    private static func center(_ letter: Character) -> CGPoint {
        for (rowIndex, row) in ["qwertyuiop", "asdfghjkl", "zxcvbnm"].enumerated() {
            if let column = row.firstIndex(of: letter).map({ row.distance(from: row.startIndex, to: $0) }) {
                let inset: CGFloat = [0.5, 1.0, 2.0][rowIndex]
                return CGPoint(x: (inset + CGFloat(column)) * pitch, y: (CGFloat(rowIndex) + 0.5) * rowHeight)
            }
        }
        fatalError("not a letter")
    }

    private func surface(_ recorder: Recorder, swipes: Bool = true) -> KeyboardTouchSurfaceView {
        let view = KeyboardTouchSurfaceView(frame: CGRect(x: 0, y: 0, width: 390, height: 216))
        view.delegate = recorder
        var rows: [[KeyboardTouchKeyRegion]] = ["qwertyuiop", "asdfghjkl", "zxcvbnm"].map { row in
            row.map { letter in
                let center = Self.center(letter)
                return .init(key: .character(String(letter)),
                             visualFrame: CGRect(x: center.x - 17, y: center.y - 21, width: 34, height: 42))
            }
        }
        rows[2].insert(.init(key: .shift, visualFrame: CGRect(x: 2, y: 114, width: 44, height: 42)), at: 0)
        rows[2].append(.init(key: .backspace, visualFrame: CGRect(x: 344, y: 114, width: 44, height: 42)))
        rows.append([
            .init(key: .modeSwitch("123"), visualFrame: CGRect(x: 2, y: 168, width: 90, height: 42)),
            .init(key: .space, visualFrame: CGRect(x: 98, y: 168, width: 194, height: 42)),
            .init(key: .returnKey, visualFrame: CGRect(x: 298, y: 168, width: 90, height: 42))
        ])
        view.keyRows = rows
        view.forceCommitsOnNewContact = true
        view.swipeStartDistance = swipes ? Self.pitch * CGFloat(SwipeGestureTracker.startDistanceInKeyPitches) : nil
        return view
    }

    /// Moves `finger` in a straight line to `destination`, a few points at a time.
    private func drag(_ finger: Finger, to destination: CGPoint, on view: UIView, step: CGFloat = 5) {
        let start = finger.point
        let distance = hypot(destination.x - start.x, destination.y - start.y)
        let steps = max(1, Int((distance / step).rounded(.up)))
        for index in 1...steps {
            let fraction = CGFloat(index) / CGFloat(steps)
            finger.point = CGPoint(x: start.x + (destination.x - start.x) * fraction,
                                   y: start.y + (destination.y - start.y) * fraction)
            finger.time += 1.0 / 120
            view.touchesMoved([finger], with: nil)
        }
    }

    // MARK: Tap or swipe, at the touch surface

    func testATapAndASmallRollStillTypeTheKey() {
        let recorder = Recorder()
        let view = surface(recorder)
        let tap = Finger(Self.center("k"))
        view.touchesBegan([tap], with: nil)
        view.touchesEnded([tap], with: nil)
        let roll = Finger(Self.center("a"), time: 2)
        view.touchesBegan([roll], with: nil)
        drag(roll, to: CGPoint(x: roll.point.x + 9, y: roll.point.y + 6), on: view)
        view.touchesEnded([roll], with: nil)
        XCTAssertEqual(recorder.keys, [.character("k"), .character("a")])
        XCTAssertTrue(recorder.swipeBeginnings.isEmpty)
        XCTAssertTrue(recorder.swipes.isEmpty)
    }

    func testAShortSlideOntoTheNextKeyStillTypesThatKey() {
        let recorder = Recorder()
        let view = surface(recorder)
        let finger = Finger(Self.center("k"))
        view.touchesBegan([finger], with: nil)
        drag(finger, to: Self.center("l"), on: view)
        view.touchesEnded([finger], with: nil)
        XCTAssertEqual(recorder.beginnings, [.character("k")])
        XCTAssertEqual(recorder.moves, [.character("l")])
        XCTAssertEqual(recorder.keys, [.character("l")], "Drag-select is unchanged")
        XCTAssertTrue(recorder.swipeBeginnings.isEmpty)
    }

    func testTravelAcrossSeveralKeysIsOneSwipeAndTypesNoKey() throws {
        let recorder = Recorder()
        let view = surface(recorder)
        let finger = Finger(Self.center("a"))
        view.touchesBegan([finger], with: nil)
        drag(finger, to: Self.center("m"), on: view)
        drag(finger, to: Self.center("i"), on: view)
        view.touchesEnded([finger], with: nil)
        XCTAssertEqual(recorder.swipeBeginnings.count, 1)
        XCTAssertGreaterThan(recorder.swipeContinuations, 10)
        XCTAssertEqual(recorder.swipes.count, 1)
        XCTAssertTrue(recorder.keys.isEmpty, "A swipe is not a key press")
        XCTAssertEqual(recorder.fallbacks, [.character("i")])
        let path = try XCTUnwrap(recorder.swipes.first)
        XCTAssertEqual(CGFloat(path[0].x), Self.center("a").x, accuracy: 0.01)
        XCTAssertEqual(CGFloat(path[path.count - 1].x), Self.center("i").x, accuracy: 0.01)
        XCTAssertEqual(CGFloat(path[path.count - 1].y), Self.center("i").y, accuracy: 0.01)
        XCTAssertEqual(path[0].time, 0)
        XCTAssertGreaterThan(path[path.count - 1].time, 0.5, "Sample times run from touch-down")
        // The path handed over at the start is the beginning of the final one.
        let beginning = try XCTUnwrap(recorder.swipeBeginnings.first)
        XCTAssertEqual(Array(path.prefix(beginning.count)), beginning)
    }

    func testWithSwipeTypingOffALongSlideStillTypesTheKeyUnderTheFinger() {
        let recorder = Recorder()
        let view = surface(recorder, swipes: false)
        let finger = Finger(Self.center("a"))
        view.touchesBegan([finger], with: nil)
        drag(finger, to: Self.center("m"), on: view)
        drag(finger, to: Self.center("i"), on: view)
        view.touchesEnded([finger], with: nil)
        XCTAssertEqual(recorder.keys, [.character("i")])
        XCTAssertTrue(recorder.swipeBeginnings.isEmpty)
        XCTAssertTrue(recorder.swipes.isEmpty)
    }

    func testTwoThumbsTypingAreNeverASwipe() {
        let recorder = Recorder()
        let view = surface(recorder)
        let left = Finger(Self.center("a"))
        view.touchesBegan([left], with: nil)
        drag(left, to: CGPoint(x: left.point.x + 10, y: left.point.y), on: view)
        // The second thumb lands before the first has gone anywhere.
        let right = Finger(Self.center("p"), time: 1.2)
        view.touchesBegan([right], with: nil)
        // The first thumb, already typed, wanders on while it is still down.
        drag(left, to: Self.center("g"), on: view)
        view.touchesEnded([left], with: nil)
        view.touchesEnded([right], with: nil)
        XCTAssertEqual(recorder.keys, [.character("a"), .character("p")])
        XCTAssertTrue(recorder.swipeBeginnings.isEmpty)
    }

    func testASecondFingerEndsASwipeInProgressAndThenTypesItsOwnKey() {
        let recorder = Recorder()
        let view = surface(recorder)
        let finger = Finger(Self.center("a"))
        view.touchesBegan([finger], with: nil)
        drag(finger, to: Self.center("m"), on: view)
        XCTAssertEqual(recorder.swipeBeginnings.count, 1)
        let other = Finger(Self.center("p"), time: 3)
        view.touchesBegan([other], with: nil)
        XCTAssertEqual(recorder.swipes.count, 1, "The swipe is committed in touch-down order, before the tap")
        view.touchesEnded([other], with: nil)
        view.touchesEnded([finger], with: nil)
        XCTAssertEqual(recorder.keys, [.character("p")])
        XCTAssertEqual(recorder.swipes.count, 1)
    }

    func testSlidesFromSpaceDeleteAndShiftAreNotSwipes() {
        for start in [CGPoint(x: 195, y: 189), CGPoint(x: 366, y: 135), CGPoint(x: 24, y: 135)] {
            let recorder = Recorder()
            let view = surface(recorder)
            let finger = Finger(start)
            view.touchesBegan([finger], with: nil)
            drag(finger, to: Self.center("t"), on: view)
            view.touchesEnded([finger], with: nil)
            XCTAssertTrue(recorder.swipeBeginnings.isEmpty, "\(String(describing: recorder.beginnings.first))")
            XCTAssertTrue(recorder.swipes.isEmpty)
        }
    }

    func testAHeldSpaceStillBecomesTheCursorAndNeverASwipe() async throws {
        let recorder = Recorder()
        let view = surface(recorder)
        view.cursorDragHoldDuration = 0.02
        let finger = Finger(CGPoint(x: 195, y: 189))
        view.touchesBegan([finger], with: nil)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(recorder.cursorDragBeginnings, 1)
        drag(finger, to: CGPoint(x: 330, y: 150), on: view)
        view.touchesEnded([finger], with: nil)
        XCTAssertTrue(recorder.swipeBeginnings.isEmpty)
        XCTAssertTrue(recorder.keys.isEmpty)
    }

    func testALongPressPopupKeepsTheFingerEvenWhenItSlidesFar() async throws {
        let recorder = Recorder()
        recorder.allowsLongPress = true
        let view = surface(recorder)
        view.longPressDuration = 0.02
        let finger = Finger(Self.center("t"))
        view.touchesBegan([finger], with: nil)
        try await Task.sleep(for: .milliseconds(60))
        drag(finger, to: Self.center("p"), on: view)
        view.touchesEnded([finger], with: nil)
        XCTAssertEqual(recorder.longPressEnds, 1)
        XCTAssertTrue(recorder.swipeBeginnings.isEmpty)
        XCTAssertTrue(recorder.keys.isEmpty)
    }

    func testASwipeStartedBeforeTheLongPressDelayIsNotInterruptedByIt() async throws {
        let recorder = Recorder()
        recorder.allowsLongPress = true
        let view = surface(recorder)
        view.longPressDuration = 0.05
        let finger = Finger(Self.center("a"))
        view.touchesBegan([finger], with: nil)
        drag(finger, to: Self.center("f"), on: view)
        try await Task.sleep(for: .milliseconds(120))
        drag(finger, to: Self.center("k"), on: view)
        view.touchesEnded([finger], with: nil)
        XCTAssertEqual(recorder.swipes.count, 1)
        XCTAssertEqual(recorder.longPressEnds, 0)
    }

    func testACancelledSwipeIsReportedAndTypesNothing() {
        let recorder = Recorder()
        let view = surface(recorder)
        let finger = Finger(Self.center("a"))
        view.touchesBegan([finger], with: nil)
        drag(finger, to: Self.center("k"), on: view)
        view.touchesCancelled([finger], with: nil)
        XCTAssertEqual(recorder.swipeCancellations, 1)
        XCTAssertTrue(recorder.swipes.isEmpty)
        XCTAssertTrue(recorder.keys.isEmpty)

        let again = Finger(Self.center("a"), time: 5)
        view.touchesBegan([again], with: nil)
        drag(again, to: Self.center("k"), on: view)
        view.cancelTracking()
        XCTAssertEqual(recorder.swipeCancellations, 2)
        view.touchesEnded([again], with: nil)
        XCTAssertTrue(recorder.swipes.isEmpty)
    }

    func testALayoutPassUnderASwipingFingerDoesNotRetargetIt() {
        let recorder = Recorder()
        let view = surface(recorder)
        let finger = Finger(Self.center("a"))
        view.touchesBegan([finger], with: nil)
        drag(finger, to: Self.center("k"), on: view)
        var rows = view.keyRows
        rows[0][0] = .init(key: .character("q"), visualFrame: rows[0][0].visualFrame.offsetBy(dx: 0.5, dy: 0))
        view.keyRows = rows
        drag(finger, to: Self.center("i"), on: view)
        view.touchesEnded([finger], with: nil)
        XCTAssertEqual(recorder.swipes.count, 1)
        XCTAssertTrue(recorder.keys.isEmpty)
    }

    // MARK: The controller

    private func make(_ proxy: SwipeDocumentProxy, swipes: Bool = true) -> SwipeKeyboardController {
        let controller = SwipeKeyboardController(proxy: proxy)
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 393, height: 253)
        controller.view.layoutIfNeeded()
        let saved = KeyboardPreferences().swipeTypingEnabled
        controller.handleDebugCommand("swipe", argument: swipes ? "on" : "off")
        controller.view.layoutIfNeeded()
        addTeardownBlock { @MainActor in
            controller.textWillChange(nil)
            KeyboardPreferences().swipeTypingEnabled = saved
        }
        return controller
    }

    private func stored<T>(_ name: String, _ controller: KeyboardViewController, as: T.Type = T.self) throws -> T {
        var mirror: Mirror? = Mirror(reflecting: controller)
        while let current = mirror {
            if let value = current.children.first(where: { $0.label == name || $0.label == "$__lazy_storage_$_" + name })?.value as? T {
                return value
            }
            mirror = current.superclassMirror
        }
        throw NSError(domain: "Missing test state: \(name)", code: 1)
    }

    private func type(_ text: String, _ controller: KeyboardViewController) {
        controller.handleDebugCommand("tap", argument: text.map(String.init).joined(separator: ","))
    }

    private func backspace(_ controller: KeyboardViewController) {
        let surface = KeyboardTouchSurfaceView()
        controller.keyboardTouchSurface(surface, didBegin: .backspace)
        controller.keyboardTouchSurfaceDidCancel(surface)
    }

    /// Waits for the decode a swipe started, as the next touch would.
    private func settle(_ controller: KeyboardViewController) throws {
        // The session is made on first use; a keyboard that never allowed a
        // swipe has none, and so nothing to wait for.
        (try? stored("swipeSession", controller, as: SwipeTypingSession.self))?.finishPending()
    }

    private func suggestions(_ controller: KeyboardViewController) throws -> [String] {
        let bar: SuggestionBarView = try stored("suggestionBar", controller)
        let shown = Mirror(reflecting: bar).children.first { $0.label == "suggestions" }?.value as? [KeyboardSuggestion]
        return try XCTUnwrap(shown).map(\.text)
    }

    func testSwipeTypingIsOffUntilThePreferenceTurnsItOn() throws {
        let defaults = UserDefaults(suiteName: "swipe-preference-test-\(UUID().uuidString)")!
        XCTAssertFalse(KeyboardPreferences(defaults: defaults).swipeTypingEnabled, "Experimental: off by default")
        let proxy = SwipeDocumentProxy()
        let controller = make(proxy, swipes: false)
        let surface: KeyboardTouchSurfaceView = try stored("keyboardTouchSurface", controller)
        XCTAssertNil(surface.swipeStartDistance)
        controller.handleDebugCommand("swipe", argument: "ami")
        try settle(controller)
        XCTAssertEqual(proxy.text, "", "A swipe that somehow arrives with the feature off types nothing")
        controller.handleDebugCommand("swipe", argument: "on")
        controller.view.layoutIfNeeded()
        let distance = try XCTUnwrap(surface.swipeStartDistance)
        let geometry = try XCTUnwrap(SwipeKeyboardGeometry(rows: surface.keyRows))
        XCTAssertEqual(distance, CGFloat(geometry.keyPitch) * 1.15, accuracy: 0.1)
    }

    func testASwipedWordIsInsertedInBanglaWithASpaceAndItsOtherReadingsAreOffered() throws {
        let proxy = SwipeDocumentProxy()
        let controller = make(proxy)
        controller.handleDebugCommand("swipe", argument: "ami")
        try settle(controller)
        XCTAssertEqual(proxy.text, "আমি ")
        let offered = try suggestions(controller)
        XCTAssertFalse(offered.isEmpty, "Other readings of the gesture")
        XCTAssertFalse(offered.contains("আমি"))
        controller.handleDebugCommand("swipe", argument: "bhalo")
        try settle(controller)
        XCTAssertEqual(proxy.text, "আমি ভালো ")
    }

    func testBackspaceRightAfterASwipeRemovesTheWholeWordAndOnlyThatWord() throws {
        let proxy = SwipeDocumentProxy()
        let controller = make(proxy)
        controller.handleDebugCommand("swipe", argument: "ami")
        controller.handleDebugCommand("swipe", argument: "bhalo")
        try settle(controller)
        XCTAssertEqual(proxy.text, "আমি ভালো ")
        backspace(controller)
        XCTAssertEqual(proxy.text, "আমি ", "The swiped word and its space go together")
        backspace(controller)
        XCTAssertEqual(proxy.text, "আমি", "An earlier swipe is ordinary text by now")
    }

    func testASwipeAfterATappedWordFinishesThatWordAndKeepsThemApart() throws {
        let proxy = SwipeDocumentProxy()
        let controller = make(proxy)
        type("tumi", controller)
        XCTAssertEqual(proxy.text, "তুমি")
        controller.handleDebugCommand("swipe", argument: "bhalo")
        try settle(controller)
        XCTAssertEqual(proxy.text, "তুমি ভালো ")
        backspace(controller)
        XCTAssertEqual(proxy.text, "তুমি", "Backspace takes back the swipe, with the space it added before the word")
    }

    func testTappingAfterASwipeStartsANewWordAndBackspaceThenDeletesOneLetter() throws {
        let proxy = SwipeDocumentProxy()
        let controller = make(proxy)
        controller.handleDebugCommand("swipe", argument: "ami")
        try settle(controller)
        type("k", controller)
        XCTAssertEqual(proxy.text, "আমি ক")
        backspace(controller)
        XCTAssertEqual(proxy.text, "আমি ")
        backspace(controller)
        XCTAssertEqual(proxy.text, "আমি", "The swipe is no longer the last thing typed")
    }

    func testPunctuationAfterASwipeAttachesToTheWordAndTheNextSwipeIsSetOffAgain() throws {
        let proxy = SwipeDocumentProxy()
        let controller = make(proxy)
        controller.handleDebugCommand("swipe", argument: "ami")
        try settle(controller)
        controller.handleDebugCommand("sym", argument: ",")
        XCTAssertEqual(proxy.text, "আমি,")
        controller.handleDebugCommand("swipe", argument: "tumi")
        try settle(controller)
        XCTAssertEqual(proxy.text, "আমি, তুমি ")
        controller.handleDebugCommand("sym", argument: "(")
        XCTAssertEqual(proxy.text, "আমি, তুমি (", "An opening bracket starts something new and keeps the space")
    }

    func testTheSpaceKeyAfterASwipeIsTheSpaceAlreadyThereAndADoubleTapEndsTheSentence() throws {
        let proxy = SwipeDocumentProxy()
        let controller = make(proxy)
        controller.handleDebugCommand("swipe", argument: "ami")
        try settle(controller)
        controller.handleDebugCommand("tap", argument: "space")
        XCTAssertEqual(proxy.text, "আমি ", "No second space")
        controller.handleDebugCommand("swipe", argument: "bhalo")
        try settle(controller)
        controller.handleDebugCommand("tap", argument: "space,space")
        XCTAssertEqual(proxy.text, "আমি ভালো। ")
        // A third, later space is an ordinary space.
        controller.handleDebugCommand("tap", argument: "k")
        XCTAssertEqual(proxy.text, "আমি ভালো। ক")
    }

    func testChoosingAnotherReadingReplacesTheSwipedWord() throws {
        let proxy = SwipeDocumentProxy()
        let controller = make(proxy)
        controller.handleDebugCommand("swipe", argument: "kore")
        try settle(controller)
        XCTAssertEqual(proxy.text, "করে ")
        let offered = try suggestions(controller)
        let choice = try XCTUnwrap(offered.first)
        let bar: SuggestionBarView = try stored("suggestionBar", controller)
        controller.suggestionBar(bar, didSelect: KeyboardSuggestion(text: choice, source: .autocorrect))
        XCTAssertEqual(proxy.text, choice + " ")
        XCTAssertTrue(try suggestions(controller).contains("করে"), "The first reading stays on offer")
        backspace(controller)
        XCTAssertEqual(proxy.text, "", "The replacement is still one swiped word")
    }

    // MARK: Sentence context

    func testTheNextSwipeChangesTheWordBeforeItWhenThePairReadsClearlyBetter() throws {
        let proxy = SwipeDocumentProxy()
        let controller = make(proxy)
        // The path s-a-r-a is সারা (all) and সাড়া (response). Alone, the
        // commoner সারা is written.
        controller.handleDebugCommand("swipe", argument: "sara")
        try settle(controller)
        XCTAssertEqual(proxy.text, "সারা ")
        // দিয়েছে follows সাড়া (responded), and almost never সারা.
        controller.handleDebugCommand("swipe", argument: "diyeche")
        try settle(controller)
        XCTAssertEqual(proxy.text, "সাড়া দিয়েছে ")
        backspace(controller)
        XCTAssertEqual(proxy.text, "সাড়া ", "Backspace takes back the new word only")
        backspace(controller)
        XCTAssertEqual(proxy.text, "সাড়া", "The changed word is ordinary text by now")
    }

    func testAWordThatFitsEitherReadingLeavesThePreviousSwipeAlone() throws {
        let proxy = SwipeDocumentProxy()
        let controller = make(proxy)
        controller.handleDebugCommand("swipe", argument: "sara")
        controller.handleDebugCommand("swipe", argument: "bangladesh")
        try settle(controller)
        XCTAssertEqual(proxy.text, "সারা বাংলাদেশ ")
    }

    func testATappedWordAndASwipedWordTheUserTouchedAreNeverChangedByTheNextSwipe() throws {
        // Tapped: the same letters typed key by key.
        var proxy = SwipeDocumentProxy()
        var controller = make(proxy)
        type("sara", controller)
        controller.handleDebugCommand("swipe", argument: "diyeche")
        try settle(controller)
        XCTAssertEqual(proxy.text, "সারা দিয়েছে ")

        // Swiped, then the space key pressed: the user has moved on from it.
        proxy = SwipeDocumentProxy()
        controller = make(proxy)
        controller.handleDebugCommand("swipe", argument: "sara")
        try settle(controller)
        controller.handleDebugCommand("tap", argument: "space")
        controller.handleDebugCommand("swipe", argument: "diyeche")
        try settle(controller)
        XCTAssertEqual(proxy.text, "সারা দিয়েছে ")

        // Swiped, then a reading chosen from the bar and chosen back.
        proxy = SwipeDocumentProxy()
        controller = make(proxy)
        controller.handleDebugCommand("swipe", argument: "sara")
        try settle(controller)
        let bar: SuggestionBarView = try stored("suggestionBar", controller)
        let other = try XCTUnwrap(try suggestions(controller).first)
        controller.suggestionBar(bar, didSelect: KeyboardSuggestion(text: other, source: .autocorrect))
        controller.suggestionBar(bar, didSelect: KeyboardSuggestion(text: "সারা", source: .autocorrect))
        XCTAssertEqual(proxy.text, "সারা ")
        controller.handleDebugCommand("swipe", argument: "diyeche")
        try settle(controller)
        XCTAssertEqual(proxy.text, "সারা দিয়েছে ")

        // Swiped, then the document changed under the keyboard.
        proxy = SwipeDocumentProxy()
        controller = make(proxy)
        controller.handleDebugCommand("swipe", argument: "sara")
        try settle(controller)
        proxy.insertText("x ")
        controller.handleDebugCommand("swipe", argument: "diyeche")
        try settle(controller)
        XCTAssertEqual(proxy.text, "সারা x দিয়েছে ")
    }

    func testASentenceSwipedWordByWordIsWrittenAsSwiped() throws {
        // The first word, in an empty field, is read by the decoder alone;
        // the rest are read after the words before them. Clean paths of an
        // ordinary sentence come out as themselves, with nothing changed back.
        let proxy = SwipeDocumentProxy()
        let controller = make(proxy)
        controller.handleDebugCommand("swipe", argument: "ami")
        try settle(controller)
        XCTAssertEqual(proxy.text, "আমি ")
        controller.handleDebugCommand("swipe", argument: "bhat")
        controller.handleDebugCommand("swipe", argument: "khai")
        try settle(controller)
        XCTAssertEqual(proxy.text, "আমি ভাত খাই ")
    }

    func testAPathThatSpellsNothingFallsBackToTheKeyUnderTheFinger() throws {
        let proxy = SwipeDocumentProxy()
        let controller = make(proxy)
        let surface: KeyboardTouchSurfaceView = try stored("keyboardTouchSurface", controller)
        let geometry = try XCTUnwrap(SwipeKeyboardGeometry(rows: surface.keyRows))
        // q to z and back to q, three times: no word.
        var points: [SwipePoint] = []
        for lap in 0..<6 {
            let from = geometry.centers[lap % 2 == 0 ? 16 : 25], to = geometry.centers[lap % 2 == 0 ? 25 : 16]
            for step in 0..<10 {
                let position = from + (to - from) * (Float(step) / 10)
                points.append(SwipePoint(x: position.x, y: position.y, time: Float(points.count) / 60))
            }
        }
        controller.keyboardTouchSurface(surface, didBeginSwipe: [points[0]])
        controller.keyboardTouchSurface(surface, didEndSwipe: points, fallbackKey: .character("q"))
        try settle(controller)
        XCTAssertEqual(proxy.text, controllerOutput(typing: "q"))
    }

    private func controllerOutput(typing keys: String) -> String {
        let proxy = SwipeDocumentProxy()
        let controller = make(proxy, swipes: false)
        type(keys, controller)
        return proxy.text
    }

    func testPasswordsAddressesAndNamesAreNeverSwiped() throws {
        let configure: [(SwipeDocumentProxy) -> Void] = [
            { $0.isSecureTextEntry = true },
            { $0.keyboardType = .emailAddress },
            { $0.keyboardType = .URL },
            { $0.textContentType = .name },
            { $0.autocorrectionType = .no }
        ]
        for apply in configure {
            let proxy = SwipeDocumentProxy()
            apply(proxy)
            let controller = make(proxy)
            let surface: KeyboardTouchSurfaceView = try stored("keyboardTouchSurface", controller)
            XCTAssertNil(surface.swipeStartDistance, "\(proxy.keyboardType.rawValue) \(String(describing: proxy.textContentType))")
            controller.handleDebugCommand("swipe", argument: "ami")
            try settle(controller)
            XCTAssertEqual(proxy.text, "")
        }
    }

    func testTheNumberPageHasNoSwipe() throws {
        let proxy = SwipeDocumentProxy()
        let controller = make(proxy)
        let surface: KeyboardTouchSurfaceView = try stored("keyboardTouchSurface", controller)
        XCTAssertNotNil(surface.swipeStartDistance)
        // A rebuilt page takes a layout pass to give its keys frames, and the
        // pass after that to hand those frames to the touch surface.
        func relayout() {
            for _ in 0..<2 {
                controller.view.setNeedsLayout()
                controller.view.layoutIfNeeded()
            }
        }
        controller.handleDebugCommand("mode", argument: "numbers")
        relayout()
        XCTAssertFalse(surface.keyRows.isEmpty)
        XCTAssertNil(surface.swipeStartDistance)
        controller.handleDebugCommand("mode", argument: "letters")
        relayout()
        XCTAssertNotNil(surface.swipeStartDistance)
    }

    /// The same scripted touches, with swipe typing off and on, must leave the
    /// same text whenever none of them travels far enough to be a swipe.
    func testTapTypingIsIdenticalWithSwipeTypingOnAndOff() throws {
        func run(swipes: Bool) throws -> String {
            let proxy = SwipeDocumentProxy()
            let controller = make(proxy, swipes: swipes)
            let surface: KeyboardTouchSurfaceView = try stored("keyboardTouchSurface", controller)
            let geometry = try XCTUnwrap(SwipeKeyboardGeometry(rows: surface.keyRows))
            func center(_ letter: Character) -> CGPoint {
                let c = geometry.centers[Int(letter.asciiValue! - 97)]
                return CGPoint(x: CGFloat(c.x), y: CGFloat(c.y))
            }
            var time: TimeInterval = 10
            for (index, letter) in "amibhalo".enumerated() {
                let start = center(letter)
                let finger = Finger(start, time: time)
                surface.touchesBegan([finger], with: nil)
                // Every other touch rolls, and one slides onto its neighbour.
                if index % 2 == 1 { drag(finger, to: CGPoint(x: start.x + 8, y: start.y - 7), on: surface) }
                if letter == "h" { drag(finger, to: center("j"), on: surface) }
                finger.time += 0.05
                surface.touchesEnded([finger], with: nil)
                time = finger.time + 0.2
            }
            let space = try XCTUnwrap(surface.keyRows.joined().first { $0.key == .space })
            let finger = Finger(CGPoint(x: space.visualFrame.midX, y: space.visualFrame.midY), time: time)
            surface.touchesBegan([finger], with: nil)
            surface.touchesEnded([finger], with: nil)
            try settle(controller)
            return proxy.text
        }
        let off = try run(swipes: false)
        XCTAssertFalse(off.isEmpty)
        XCTAssertEqual(try run(swipes: true), off)
    }

    func testARealFingerPathThroughTheControllerDrawsATrailAndTypesTheWord() throws {
        let proxy = SwipeDocumentProxy()
        let controller = make(proxy)
        let surface: KeyboardTouchSurfaceView = try stored("keyboardTouchSurface", controller)
        let trail: SwipeTrailView = try stored("swipeTrail", controller)
        XCTAssertFalse(trail.isUserInteractionEnabled)
        XCTAssertFalse(trail.isAccessibilityElement)
        XCTAssertTrue(trail.superview === controller.view)
        let geometry = try XCTUnwrap(SwipeKeyboardGeometry(rows: surface.keyRows))
        func center(_ letter: Character) -> CGPoint {
            let c = geometry.centers[Int(letter.asciiValue! - 97)]
            return CGPoint(x: CGFloat(c.x), y: CGFloat(c.y))
        }
        func strokes() -> Int {
            (trail.layer.sublayers ?? []).compactMap { ($0 as? CAShapeLayer)?.path }.count
        }
        XCTAssertEqual(strokes(), 0)
        let finger = Finger(center("t"), time: CACurrentMediaTime())
        surface.touchesBegan([finger], with: nil)
        drag(finger, to: center("u"), on: surface)
        XCTAssertGreaterThan(strokes(), 0, "The trail is on screen while the finger moves")
        drag(finger, to: center("m"), on: surface)
        drag(finger, to: center("i"), on: surface)
        XCTAssertEqual(proxy.text, "", "Nothing is typed until the finger lifts")
        surface.touchesEnded([finger], with: nil)
        try settle(controller)
        XCTAssertEqual(proxy.text, "তুমি ")
        // The next tap lands after the swiped word, never ahead of it.
        let tap = Finger(center("k"), time: finger.time + 0.3)
        surface.touchesBegan([tap], with: nil)
        surface.touchesEnded([tap], with: nil)
        XCTAssertEqual(proxy.text, "তুমি ক")
    }

    /// A key that types at its release waits for nothing at touch-down, so
    /// the main thread is free while the decode finishes; its release brings
    /// the swiped word in first.
    func testATapLandingBeforeTheDecodeFinishesIsTypedAfterTheSwipedWord() throws {
        let proxy = SwipeDocumentProxy()
        let controller = make(proxy)
        let surface: KeyboardTouchSurfaceView = try stored("keyboardTouchSurface", controller)
        controller.handleDebugCommand("swipe", argument: "ami")
        controller.keyboardTouchSurface(surface, didBegin: .character("k"))
        XCTAssertEqual(proxy.text, "", "The touch-down did not wait for the decode")
        controller.keyboardTouchSurface(surface, didEnd: .character("k"), flickedDown: false)
        XCTAssertEqual(proxy.text, "আমি ক")

        controller.handleDebugCommand("swipe", argument: "bhalo")
        controller.keyboardTouchSurface(surface, didBegin: .space)
        XCTAssertEqual(proxy.text, "আমি ক")
        controller.keyboardTouchSurface(surface, didEnd: .space, flickedDown: false)
        XCTAssertEqual(proxy.text, "আমি ক ভালো ", "The space after the swiped word is the one already there")
    }

    /// Delete acts at touch-down, so it waits there: it takes the whole
    /// swiped word back, not the character before it.
    func testADeleteLandingBeforeTheDecodeFinishesTakesTheSwipedWordBack() throws {
        let proxy = SwipeDocumentProxy()
        let controller = make(proxy)
        let surface: KeyboardTouchSurfaceView = try stored("keyboardTouchSurface", controller)
        type("tumi", controller)
        controller.handleDebugCommand("tap", argument: "space")
        controller.handleDebugCommand("swipe", argument: "ami")
        controller.keyboardTouchSurface(surface, didBegin: .backspace)
        XCTAssertEqual(proxy.text, "তুমি ")
        controller.keyboardTouchSurfaceDidCancel(surface)
    }
}

private final class SwipeKeyboardController: KeyboardViewController {
    var proxy: SwipeDocumentProxy
    init(proxy: SwipeDocumentProxy) { self.proxy = proxy; super.init(nibName: nil, bundle: nil) }
    required init?(coder: NSCoder) { fatalError("Unused") }
    override var textDocumentProxy: any UITextDocumentProxy { proxy }
    override class func makeEngine() -> KeyboardEngine { IsolatedPersonalData.engine() }
    override class func makePersonalStore() -> PersonalStore { IsolatedPersonalData.store() }
}

@MainActor
private final class SwipeDocumentProxy: NSObject, UITextDocumentProxy {
    var text = ""
    var cursor = 0
    var documentIdentifier = UUID()
    var documentContextBeforeInput: String? { String(text.unicodeScalars.prefix(cursor)) }
    var documentContextAfterInput: String? { String(text.unicodeScalars.dropFirst(cursor)) }
    var selectedText: String? { nil }
    var documentInputMode: UITextInputMode? { nil }
    var hasText: Bool { !text.isEmpty }
    var keyboardType: UIKeyboardType = .default
    var textContentType: UITextContentType! = nil
    var autocapitalizationType: UITextAutocapitalizationType = .none
    var autocorrectionType: UITextAutocorrectionType = .default
    var spellCheckingType: UITextSpellCheckingType = .default
    var smartQuotesType: UITextSmartQuotesType = .default
    var smartDashesType: UITextSmartDashesType = .default
    var smartInsertDeleteType: UITextSmartInsertDeleteType = .default
    var returnKeyType: UIReturnKeyType = .default
    var enablesReturnKeyAutomatically = false
    var keyboardAppearance: UIKeyboardAppearance = .default
    var isSecureTextEntry = false
    func insertText(_ value: String) {
        let before = String(text.unicodeScalars.prefix(cursor))
        let after = String(text.unicodeScalars.dropFirst(cursor))
        text = before + value + after
        cursor = before.unicodeScalars.count + value.unicodeScalars.count
    }
    func deleteBackward() {
        guard cursor > 0 else { return }
        var before = String(text.unicodeScalars.prefix(cursor))
        let after = String(text.unicodeScalars.dropFirst(cursor))
        before.removeLast()
        text = before + after
        cursor = before.unicodeScalars.count
    }
    func adjustTextPosition(byCharacterOffset offset: Int) {
        let current = String(text.unicodeScalars.prefix(cursor)).utf16.count
        let destination = min(text.utf16.count, max(0, current + offset))
        var position = 0
        cursor = 0
        for scalar in text.unicodeScalars {
            let next = position + String(scalar).utf16.count
            guard next <= destination else { break }
            position = next
            cursor += 1
        }
    }
    func setMarkedText(_ markedText: String, selectedRange: NSRange) { XCTFail("Fields must remain plain text") }
    func unmarkText() { XCTFail("Fields must remain plain text") }
}
