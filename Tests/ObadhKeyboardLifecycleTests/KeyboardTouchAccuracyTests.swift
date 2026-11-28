import UIKit
import XCTest

/// Controlled traces through the production UIView. These are routing regression
/// tests, not measurements of human typing accuracy or UIKit's event delivery.
@MainActor
final class KeyboardTouchAccuracyTests: XCTestCase {
    private final class Finger: UITouch {
        var point: CGPoint
        /// The event time; advance it to model how fast a finger moves.
        var time: TimeInterval
        init(x: CGFloat, y: CGFloat = 25, time: TimeInterval) {
            point = CGPoint(x: x, y: y)
            self.time = time
            super.init()
        }
        override func location(in view: UIView?) -> CGPoint { point }
        override var timestamp: TimeInterval { time }
    }

    private final class Recorder: KeyboardTouchSurfaceViewDelegate {
        var keys: [KeyboardKey] = []
        var beginnings: [KeyboardKey] = []
        var flicks: [Bool] = []
        var cursorDragBeginnings = 0
        var cursorDragEndings = 0
        var cursorDragCancellations = 0
        var cursorTranslations: [CGPoint] = []
        var allowsCursorDrag = true
        var onCommit: (() -> Void)?
        func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didBegin key: KeyboardKey) {
            beginnings.append(key)
        }
        func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didMoveTo key: KeyboardKey) {}
        func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didUpdateFlickProgress progress: CGFloat, on key: KeyboardKey) {}
        func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didEnd key: KeyboardKey?, flickedDown: Bool) {
            if let key { keys.append(key) }
            flicks.append(flickedDown)
            onCommit?()
        }
        func keyboardTouchSurfaceDidCancel(_ view: KeyboardTouchSurfaceView) {}
        func keyboardTouchSurfaceDidBeginCursorDrag(_ view: KeyboardTouchSurfaceView) {
            cursorDragBeginnings += 1
        }
        func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didDragCursorBy translation: CGPoint) {
            cursorTranslations.append(translation)
        }
        func keyboardTouchSurfaceDidEndCursorDrag(_ view: KeyboardTouchSurfaceView) {
            cursorDragEndings += 1
        }
        func keyboardTouchSurfaceDidCancelCursorDrag(_ view: KeyboardTouchSurfaceView) {
            cursorDragCancellations += 1
        }
        func keyboardTouchSurfaceShouldBeginCursorDrag(_ view: KeyboardTouchSurfaceView) -> Bool {
            allowsCursorDrag
        }
        var allowsLongPress = false
        var longPressKeys: [KeyboardKey] = []
        var longPressMoves: [CGPoint] = []
        var longPressEnds: [CGPoint] = []
        var longPressCancellations = 0
        func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, shouldBeginLongPressOn key: KeyboardKey) -> Bool {
            longPressKeys.append(key)
            return allowsLongPress
        }
        func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didMoveLongPressTo point: CGPoint) {
            longPressMoves.append(point)
        }
        func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didEndLongPressAt point: CGPoint) {
            longPressEnds.append(point)
        }
        func keyboardTouchSurfaceDidCancelLongPress(_ view: KeyboardTouchSurfaceView) {
            longPressCancellations += 1
        }
        var holds: [String] = []
        func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didBeginHolding modifier: KeyboardKey) {
            holds.append(modifier == .shift ? "begin shift" : "begin other")
        }
        func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didEndHolding modifier: KeyboardKey, typedWhileHeld: Bool, cancelled: Bool) {
            holds.append("end shift" + (typedWhileHeld ? " typed" : "") + (cancelled ? " cancelled" : ""))
        }
    }

    private func surface(_ recorder: Recorder) -> KeyboardTouchSurfaceView {
        let view = KeyboardTouchSurfaceView(frame: CGRect(x: 0, y: 0, width: 150, height: 100))
        view.delegate = recorder
        view.keyRows = [[
            .init(key: .character("a"), visualFrame: CGRect(x: 0, y: 0, width: 50, height: 50)),
            .init(key: .character("b"), visualFrame: CGRect(x: 50, y: 0, width: 50, height: 50)),
            .init(key: .backspace, visualFrame: CGRect(x: 100, y: 0, width: 50, height: 50))
        ]]
        return view
    }

    func testAcceptsMultipleFingers() {
        XCTAssertTrue(surface(Recorder()).isMultipleTouchEnabled)
    }

    func testSpaceTapStillCommitsButHeldDragDoesNotInsertSpace() async throws {
        let recorder = Recorder()
        let view = surface(recorder)
        view.keyRows = [[.init(key: .space, visualFrame: CGRect(x: 0, y: 0, width: 150, height: 50))]]
        view.cursorDragHoldDuration = 0.02

        let tap = Finger(x: 50, time: 1)
        view.touchesBegan([tap], with: nil)
        view.touchesEnded([tap], with: nil)
        XCTAssertEqual(recorder.keys, [.space])

        let drag = Finger(x: 50, time: 2)
        view.touchesBegan([drag], with: nil)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(recorder.cursorDragBeginnings, 1)
        // Slow movement (seconds apart), so acceleration stays negligible.
        drag.point.x = 100
        drag.time += 1
        view.touchesMoved([drag], with: nil)
        drag.point.x = 175 // Continue tracking beyond the key and surface.
        drag.time += 1
        view.touchesMoved([drag], with: nil)
        view.touchesEnded([drag], with: nil)
        XCTAssertEqual(recorder.keys, [.space])
        let moves = recorder.cursorTranslations.map(\.x)
        XCTAssertEqual(moves.count, 2)
        XCTAssertEqual(moves.first ?? 0, 50, accuracy: 1)
        XCTAssertEqual(moves.last ?? 0, 75, accuracy: 1.5)
        XCTAssertEqual(recorder.cursorDragEndings, 1)
    }

    func testAQuickSweepAcceleratesTheCursorButASlowDragDoesNot() async throws {
        let recorder = Recorder()
        let view = surface(recorder)
        view.keyRows = [[.init(key: .space, visualFrame: CGRect(x: 0, y: 0, width: 150, height: 50))]]
        view.cursorDragHoldDuration = 0.02
        let finger = Finger(x: 100, time: 5)
        view.touchesBegan([finger], with: nil)
        try await Task.sleep(for: .milliseconds(60))
        finger.point.x = 90
        finger.time += 1.0 / 120 // 10 pt in one frame: a sweep.
        view.touchesMoved([finger], with: nil)
        finger.point.x = 80
        finger.time += 1 // 10 pt over a second: a slow drag.
        view.touchesMoved([finger], with: nil)
        view.touchesEnded([finger], with: nil)
        let moves = recorder.cursorTranslations.map(\.x)
        XCTAssertEqual(moves.count, 2)
        XCTAssertLessThan(moves[0], -20, "Native g(10) is about 1.2, so a 10 pt sweep moves over twice as far")
        XCTAssertEqual(moves[1], -10, accuracy: 0.1)
    }

    func testMovingBeforeTheHoldEndsKeepsItATapNotACursorDrag() async throws {
        let recorder = Recorder()
        let view = surface(recorder)
        view.keyRows = [[.init(key: .space, visualFrame: CGRect(x: 0, y: 0, width: 150, height: 50))]]
        view.cursorDragHoldDuration = 0.03
        let finger = Finger(x: 50, time: 1)
        view.touchesBegan([finger], with: nil)
        finger.point.x = 70 // 20 pt: past native's 16 pt tolerance.
        view.touchesMoved([finger], with: nil)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(recorder.cursorDragBeginnings, 0)
        view.touchesEnded([finger], with: nil)
        XCTAssertEqual(recorder.keys, [.space])
    }

    func testAHoldRightAfterTypingWaitsLongerForCursorMode() async throws {
        let recorder = Recorder()
        let view = surface(recorder)
        view.keyRows = [[.init(key: .space, visualFrame: CGRect(x: 0, y: 0, width: 150, height: 50))]]
        view.cursorDragHoldDuration = 0.05
        view.cursorDragRecentTypingExtension = 0.2
        let tap = Finger(x: 50, time: 10)
        view.touchesBegan([tap], with: nil)
        view.touchesEnded([tap], with: nil)
        let hold = Finger(x: 50, time: 10.02) // Within 0.05 s of the last lift.
        view.touchesBegan([hold], with: nil)
        try await Task.sleep(for: .milliseconds(120))
        XCTAssertEqual(recorder.cursorDragBeginnings, 0, "Still inside the extension")
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(recorder.cursorDragBeginnings, 1)
        view.cancelTracking()
    }

    func testCancelledSpaceHoldCannotStartCursorDrag() async throws {
        let recorder = Recorder()
        let view = surface(recorder)
        view.keyRows = [[.init(key: .space, visualFrame: CGRect(x: 0, y: 0, width: 150, height: 50))]]
        view.cursorDragHoldDuration = 0.02
        let finger = Finger(x: 50, time: 1)
        view.touchesBegan([finger], with: nil)
        view.cancelTracking()
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(recorder.cursorDragBeginnings, 0)
        XCTAssertTrue(recorder.keys.isEmpty)
    }

    func testCursorDragIgnoresSecondFingerAndIncludesMovementAtLift() async throws {
        let recorder = Recorder()
        let view = surface(recorder)
        view.keyRows = [[
            .init(key: .space, visualFrame: CGRect(x: 0, y: 0, width: 75, height: 50)),
            .init(key: .character("a"), visualFrame: CGRect(x: 75, y: 0, width: 75, height: 50))
        ]]
        view.cursorDragHoldDuration = 0.02
        let space = Finger(x: 40, time: 1)
        view.touchesBegan([space], with: nil)
        try await Task.sleep(for: .milliseconds(60))
        let later = Finger(x: 110, time: 2)
        view.touchesBegan([later], with: nil)
        view.touchesEnded([later], with: nil)
        space.point.x = 60
        space.time += 1
        view.touchesEnded([space], with: nil)

        XCTAssertEqual(recorder.cursorTranslations.count, 1)
        XCTAssertEqual(recorder.cursorTranslations.first?.x ?? 0, 20, accuracy: 0.1)
        XCTAssertEqual(recorder.cursorDragEndings, 1)
        XCTAssertTrue(recorder.keys.isEmpty)
    }

    func testSecondFingerCancelsPendingSpaceHoldWithoutLosingEitherKey() async throws {
        let recorder = Recorder()
        let view = surface(recorder)
        view.keyRows = [[
            .init(key: .space, visualFrame: CGRect(x: 0, y: 0, width: 75, height: 50)),
            .init(key: .character("a"), visualFrame: CGRect(x: 75, y: 0, width: 75, height: 50))
        ]]
        view.cursorDragHoldDuration = 0.02
        let space = Finger(x: 40, time: 1)
        let letter = Finger(x: 110, time: 2)
        view.touchesBegan([space], with: nil)
        view.touchesBegan([letter], with: nil)
        view.touchesEnded([letter], with: nil)
        try await Task.sleep(for: .milliseconds(60))
        view.touchesEnded([space], with: nil)
        XCTAssertEqual(recorder.cursorDragBeginnings, 0)
        XCTAssertEqual(recorder.keys, [.space, .character("a")])
    }

    func testDelegateCanKeepHeldSpaceAsOrdinaryTap() async throws {
        let recorder = Recorder()
        recorder.allowsCursorDrag = false
        let view = surface(recorder)
        view.keyRows = [[.init(key: .space, visualFrame: CGRect(x: 0, y: 0, width: 150, height: 50))]]
        view.cursorDragHoldDuration = 0.02
        let space = Finger(x: 50, time: 1)
        view.touchesBegan([space], with: nil)
        try await Task.sleep(for: .milliseconds(60))
        view.touchesEnded([space], with: nil)
        XCTAssertEqual(recorder.cursorDragBeginnings, 0)
        XCTAssertEqual(recorder.keys, [.space])
    }

    func testActiveCursorDragCancellationEndsExactlyOnceWithoutTyping() async throws {
        for cancelFromSystem in [false, true] {
            let recorder = Recorder()
            let view = surface(recorder)
            view.keyRows = [[.init(key: .space, visualFrame: CGRect(x: 0, y: 0, width: 150, height: 50))]]
            view.cursorDragHoldDuration = 0.02
            let space = Finger(x: 50, time: 1)
            view.touchesBegan([space], with: nil)
            try await Task.sleep(for: .milliseconds(60))
            XCTAssertEqual(recorder.cursorDragBeginnings, 1)
            if cancelFromSystem {
                view.touchesCancelled([space], with: nil)
            } else {
                view.cancelTracking()
            }
            view.touchesEnded([space], with: nil)
            XCTAssertEqual(recorder.cursorDragEndings, cancelFromSystem ? 1 : 0)
            XCTAssertEqual(recorder.cursorDragCancellations, cancelFromSystem ? 0 : 1)
            XCTAssertTrue(recorder.keys.isEmpty)
        }
    }

    func testOverlappingThumbsDoNotDropSecondLetter() {
        let recorder = Recorder(), view = surface(recorder)
        let a = Finger(x: 25, time: 1), b = Finger(x: 75, time: 1.03)
        view.touchesBegan([a], with: nil)
        view.touchesBegan([b], with: nil)
        view.touchesEnded([a], with: nil)
        view.touchesEnded([b], with: nil)
        XCTAssertEqual(recorder.keys, [.character("a"), .character("b")])
    }

    func testReverseReleaseOrderPreservesTouchDownOrder() {
        let recorder = Recorder(), view = surface(recorder)
        let a = Finger(x: 25, time: 1), b = Finger(x: 75, time: 1.03)
        view.touchesBegan([a], with: nil)
        view.touchesBegan([b], with: nil)
        view.touchesEnded([b], with: nil)
        XCTAssertTrue(recorder.keys.isEmpty, "Do not guess or commit an unfinished gesture")
        view.touchesEnded([a], with: nil)
        XCTAssertEqual(recorder.keys, [.character("a"), .character("b")])
    }

    func testSequentialTypingAndLiftOffRetargetingRemainAvailable() {
        let recorder = Recorder(), view = surface(recorder)
        let a = Finger(x: 25, time: 1)
        view.touchesBegan([a], with: nil)
        a.point.x = 75
        view.touchesMoved([a], with: nil)
        view.touchesEnded([a], with: nil)
        let b = Finger(x: 25, time: 2)
        view.touchesBegan([b], with: nil)
        view.touchesEnded([b], with: nil)
        view.touchesEnded([b], with: nil)
        XCTAssertEqual(recorder.keys, [.character("b"), .character("a")])
    }

    func testBatchBeginsAndEndsUseTimestampsNotSetIterationOrder() {
        let recorder = Recorder(), view = surface(recorder)
        let a = Finger(x: 25, time: 2), b = Finger(x: 75, time: 1)
        view.touchesBegan([a, b], with: nil)
        view.touchesEnded([a, b], with: nil)
        XCTAssertEqual(recorder.keys, [.character("b"), .character("a")])
    }

    func testCancellingFirstFingerStillAllowsSecondFinger() {
        let recorder = Recorder(), view = surface(recorder)
        let a = Finger(x: 25, time: 1), b = Finger(x: 75, time: 2)
        view.touchesBegan([a], with: nil)
        view.touchesBegan([b], with: nil)
        view.touchesEnded([b], with: nil)
        view.touchesCancelled([a], with: nil)
        view.touchesEnded([a], with: nil)
        XCTAssertEqual(recorder.keys, [.character("b")])
    }

    func testCancellingSecondFingerDoesNotCancelFirst() {
        let recorder = Recorder(), view = surface(recorder)
        let a = Finger(x: 25, time: 1), b = Finger(x: 75, time: 2)
        view.touchesBegan([a], with: nil)
        view.touchesBegan([b], with: nil)
        view.touchesCancelled([b], with: nil)
        view.touchesEnded([a, b], with: nil)
        XCTAssertEqual(recorder.keys, [.character("a")])
    }

    func testLayoutReplacementInvalidatesQueuedFingersEvenInsideCommitCallback() {
        let recorder = Recorder(), view = surface(recorder)
        let a = Finger(x: 25, time: 1), b = Finger(x: 75, time: 2)
        recorder.onCommit = { view.cancelTracking() }
        view.touchesBegan([a], with: nil)
        view.touchesBegan([b], with: nil)
        view.touchesEnded([b], with: nil)
        view.touchesEnded([a], with: nil)
        view.touchesEnded([b], with: nil)
        XCTAssertEqual(recorder.keys, [.character("a")])
    }

    func testQueuedBackspaceDoesNotStartDeletingBeforeEarlierLetterCommits() {
        let recorder = Recorder(), view = surface(recorder)
        let a = Finger(x: 25, time: 1), delete = Finger(x: 125, time: 2)
        view.touchesBegan([a], with: nil)
        view.touchesBegan([delete], with: nil)
        XCTAssertEqual(recorder.beginnings, [.character("a")])
        view.touchesEnded([delete], with: nil)
        view.touchesEnded([a], with: nil)
        XCTAssertEqual(recorder.keys, [.character("a"), .backspace])
        XCTAssertEqual(recorder.beginnings, [.character("a"), .backspace])
    }

    func testQueuedIPadFlickKeepsItsOwnStartKeyAndDisplacement() {
        let recorder = Recorder(), view = surface(recorder)
        view.hasFlickSecondary = { _ in true }
        let a = Finger(x: 25, time: 1), b = Finger(x: 75, time: 2)
        view.touchesBegan([a], with: nil)
        view.touchesBegan([b], with: nil)
        b.point = CGPoint(x: 25, y: 75)
        view.touchesMoved([b], with: nil)
        view.touchesEnded([b], with: nil)
        view.touchesEnded([a], with: nil)
        XCTAssertEqual(recorder.keys, [.character("a"), .character("b")])
        XCTAssertEqual(recorder.flicks, [false, true])
    }

    // MARK: - iPad flick-down (native iPadOS 26.5 measurements)

    /// Two rows of iPad-sized keys: letters over letters, with a punctuation
    /// key and a space bar that has no secondary.
    private func padSurface(_ recorder: Recorder, keyHeight: CGFloat) -> KeyboardTouchSurfaceView {
        let view = KeyboardTouchSurfaceView(frame: CGRect(x: 0, y: 0, width: 300, height: 2 * keyHeight))
        view.delegate = recorder
        view.dragThreshold = 42
        view.subsequentDragThreshold = 34
        view.keyRows = [
            [
                .init(key: .character("q"), visualFrame: CGRect(x: 0, y: 0, width: 100, height: keyHeight)),
                .init(key: .character("w"), visualFrame: CGRect(x: 100, y: 0, width: 100, height: keyHeight)),
                .init(key: .symbol(.literal(",")), visualFrame: CGRect(x: 200, y: 0, width: 100, height: keyHeight))
            ],
            [
                .init(key: .character("a"), visualFrame: CGRect(x: 0, y: keyHeight, width: 100, height: keyHeight)),
                .init(key: .space, visualFrame: CGRect(x: 100, y: keyHeight, width: 200, height: keyHeight))
            ]
        ]
        view.hasFlickSecondary = { $0 != .space }
        return view
    }

    /// Lands at (x, y), travels by (dx, dy), lifts.
    private func drag(_ view: KeyboardTouchSurfaceView, x: CGFloat, y: CGFloat, dx: CGFloat = 0, dy: CGFloat, time: TimeInterval) {
        let finger = Finger(x: x, y: y, time: time)
        view.touchesBegan([finger], with: nil)
        finger.point = CGPoint(x: x + dx, y: y + dy)
        view.touchesMoved([finger], with: nil)
        view.touchesEnded([finger], with: nil)
    }

    func testALetterFlicksOnlyPastFortyFivePointsWhateverItsHeight() {
        // Native: 45 pt types q and 46 pt types 1, at 64.5 pt keys and at 86 pt.
        for keyHeight in [55.3, 74] as [CGFloat] {
            let recorder = Recorder(), view = padSurface(recorder, keyHeight: keyHeight)
            for (index, travel) in ([11, 36, 45, 46, 60] as [CGFloat]).enumerated() {
                drag(view, x: 50, y: 5, dy: travel, time: Double(index))
            }
            XCTAssertEqual(recorder.flicks, [false, false, false, true, true], "key height \(keyHeight)")
            XCTAssertEqual(recorder.keys, Array(repeating: .character("q"), count: 5))
        }
    }

    func testATwoGlyphKeyFlicksPastSixTenthsOfItsPaddedHeight() {
        // Cap height, the longest drag that still typed the primary on native,
        // and the shortest that typed the secondary. 11-inch "," in portrait and
        // landscape, then 13-inch "," and its shorter number row in each.
        let measured: [(CGFloat, CGFloat, CGFloat)] = [
            (55.3, 36, 38), (74, 47, 48),
            (61, 38, 40), (45.5, 30, 34), (79, 50, 52), (59, 38, 40)
        ]
        for (keyHeight, below, above) in measured {
            let recorder = Recorder(), view = padSurface(recorder, keyHeight: keyHeight)
            drag(view, x: 250, y: 5, dy: below, time: 1)
            drag(view, x: 250, y: 5, dy: above, time: 2)
            XCTAssertEqual(recorder.flicks, [false, true], "key height \(keyHeight)")
        }
    }

    func testAFlickKeyNeverSlidesToANeighbour() {
        // Native types q for each of these; a re-pick would type w or a.
        let recorder = Recorder(), view = padSurface(recorder, keyHeight: 55.3)
        drag(view, x: 50, y: 28, dx: 100, dy: 0, time: 1) // Far onto w.
        drag(view, x: 50, y: 50, dy: 44, time: 2) // Into the row below, short of a flick.
        drag(view, x: 50, y: 28, dx: 80, dy: 46, time: 3) // A flick that drifts sideways.
        XCTAssertEqual(recorder.keys, Array(repeating: .character("q"), count: 3))
        XCTAssertEqual(recorder.flicks, [false, false, true])
    }

    func testAKeyWithoutASecondaryStillSlidesOnAFlickKeyboard() {
        let recorder = Recorder(), view = padSurface(recorder, keyHeight: 55.3)
        drag(view, x: 150, y: 80, dx: -100, dy: 0, time: 1) // Space to a.
        XCTAssertEqual(recorder.keys, [.character("a")])
        XCTAssertEqual(recorder.flicks, [false])
    }

    func testPullingAFlickKeyDownAQuarterOfItsHeightCancelsTheLongPress() async throws {
        let recorder = Recorder(), view = padSurface(recorder, keyHeight: 55.3)
        view.longPressDuration = 0.02
        recorder.allowsLongPress = true
        // 0.25 x (55.3 + 5) is 15 pt. A smaller wobble still long-presses.
        let wobble = Finger(x: 50, y: 5, time: 1)
        view.touchesBegan([wobble], with: nil)
        wobble.point.y += 12
        view.touchesMoved([wobble], with: nil)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(recorder.longPressKeys, [.character("q")])
        view.touchesEnded([wobble], with: nil)

        let pull = Finger(x: 50, y: 5, time: 2)
        view.touchesBegan([pull], with: nil)
        pull.point.y += 16
        view.touchesMoved([pull], with: nil)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(recorder.longPressKeys, [.character("q")], "No second long press")
        view.touchesEnded([pull], with: nil)
        XCTAssertEqual(recorder.keys, [.character("q")])
    }

    func testDismissalDropsAllContactsAndAllowsFreshTyping() {
        let recorder = Recorder(), view = surface(recorder)
        let a = Finger(x: 25, time: 1), b = Finger(x: 75, time: 2)
        view.touchesBegan([a], with: nil)
        view.touchesBegan([b], with: nil)
        view.cancelTracking()
        view.touchesEnded([a, b], with: nil)
        XCTAssertTrue(recorder.keys.isEmpty)
        let fresh = Finger(x: 75, time: 3)
        view.touchesBegan([fresh], with: nil)
        view.touchesEnded([fresh], with: nil)
        XCTAssertEqual(recorder.keys, [.character("b")])
    }

    // MARK: - Native iPhone rollover (forceCommitsOnNewContact)

    private func rolloverSurface(_ recorder: Recorder) -> KeyboardTouchSurfaceView {
        let view = surface(recorder)
        view.forceCommitsOnNewContact = true
        return view
    }

    func testRolloverCommitsTheHeldLetterTheMomentTheNextFingerLands() {
        let recorder = Recorder(), view = rolloverSurface(recorder)
        let a = Finger(x: 25, time: 1), b = Finger(x: 75, time: 1.03)
        view.touchesBegan([a], with: nil)
        view.touchesBegan([b], with: nil)
        XCTAssertEqual(recorder.keys, [.character("a")])
        XCTAssertEqual(recorder.beginnings, [.character("a"), .character("b")], "b gets its feedback at touch-down")
        view.touchesEnded([b], with: nil)
        view.touchesEnded([a], with: nil) // The late lift of a committed finger types nothing.
        XCTAssertEqual(recorder.keys, [.character("a"), .character("b")])
    }

    func testRolloverKeepsTouchDownOrderWhenTheSecondFingerLiftsFirst() {
        let recorder = Recorder(), view = rolloverSurface(recorder)
        let a = Finger(x: 25, time: 1), b = Finger(x: 75, time: 1.03)
        view.touchesBegan([a], with: nil)
        view.touchesBegan([b], with: nil)
        view.touchesEnded([b], with: nil)
        view.touchesEnded([a], with: nil)
        XCTAssertEqual(recorder.keys, [.character("a"), .character("b")])
    }

    func testRolloverCommitsWhereTheFirstFingerIsNowNotWhereItLanded() {
        let recorder = Recorder(), view = rolloverSurface(recorder)
        let a = Finger(x: 25, time: 1), c = Finger(x: 125, time: 1.1)
        view.touchesBegan([a], with: nil)
        a.point.x = 75
        view.touchesBegan([c], with: nil)
        XCTAssertEqual(recorder.keys, [.character("b")])
    }

    func testRolloverAlsoAppliesWithinOneBatchOfLandingFingers() {
        let recorder = Recorder(), view = rolloverSurface(recorder)
        let a = Finger(x: 25, time: 1), b = Finger(x: 75, time: 1.01)
        view.touchesBegan([b, a], with: nil)
        XCTAssertEqual(recorder.keys, [.character("a")])
        XCTAssertEqual(recorder.beginnings, [.character("a"), .character("b")])
        view.touchesEnded([a, b], with: nil)
        XCTAssertEqual(recorder.keys, [.character("a"), .character("b")])
    }

    func testRolloverEndsAHeldDeleteWhenALetterLands() {
        let recorder = Recorder(), view = rolloverSurface(recorder)
        let delete = Finger(x: 125, time: 1), a = Finger(x: 25, time: 1.2)
        view.touchesBegan([delete], with: nil)
        view.touchesBegan([a], with: nil)
        XCTAssertEqual(recorder.keys, [.backspace])
        XCTAssertEqual(recorder.beginnings, [.backspace, .character("a")])
    }

    func testRolloverLeavesAHeldShiftHeldSoShiftedTypingStillWorks() {
        let recorder = Recorder()
        let view = rolloverSurface(recorder)
        view.keyRows = [[
            .init(key: .shift, visualFrame: CGRect(x: 0, y: 0, width: 50, height: 50)),
            .init(key: .character("a"), visualFrame: CGRect(x: 50, y: 0, width: 50, height: 50)),
            .init(key: .character("b"), visualFrame: CGRect(x: 100, y: 0, width: 50, height: 50))
        ]]
        let shift = Finger(x: 25, time: 1), a = Finger(x: 75, time: 1.1), b = Finger(x: 125, time: 1.3)
        view.touchesBegan([shift], with: nil)
        view.touchesBegan([a], with: nil)
        XCTAssertEqual(recorder.holds, ["begin shift"])
        XCTAssertEqual(recorder.beginnings, [.shift, .character("a")], "a highlights and clicks at once")
        view.touchesEnded([a], with: nil)
        XCTAssertEqual(recorder.keys, [.character("a")], "Typed under the held Shift, not after it lifts")
        view.touchesBegan([b], with: nil)
        view.touchesEnded([b], with: nil)
        XCTAssertEqual(recorder.keys, [.character("a"), .character("b")])
        view.touchesEnded([shift], with: nil)
        XCTAssertEqual(recorder.keys, [.character("a"), .character("b")], "The held Shift's lift is not a Shift tap")
        XCTAssertEqual(recorder.holds, ["begin shift", "end shift typed"])
    }

    private func shiftSurface(_ recorder: Recorder, rollover: Bool) -> KeyboardTouchSurfaceView {
        let view = surface(recorder)
        view.forceCommitsOnNewContact = rollover
        view.keyRows = [[
            .init(key: .shift, visualFrame: CGRect(x: 0, y: 0, width: 50, height: 50)),
            .init(key: .character("a"), visualFrame: CGRect(x: 50, y: 0, width: 50, height: 50)),
            .init(key: .character("b"), visualFrame: CGRect(x: 100, y: 0, width: 50, height: 50))
        ]]
        return view
    }

    func testAShiftTapThatTheNextKeyOverlapsIsStillATap() {
        // Shift down, a down, Shift up, a up: the commonest fast capital.
        for rollover in [true, false] {
            let recorder = Recorder(), view = shiftSurface(recorder, rollover: rollover)
            let shift = Finger(x: 25, time: 1), a = Finger(x: 75, time: 1.05)
            view.touchesBegan([shift], with: nil)
            view.touchesBegan([a], with: nil)
            view.touchesEnded([shift], with: nil)
            XCTAssertEqual(recorder.holds, ["begin shift", "end shift"])
            XCTAssertTrue(recorder.keys.isEmpty)
            view.touchesEnded([a], with: nil)
            XCTAssertEqual(recorder.keys, [.character("a")])
        }
    }

    func testAKeyLiftingTogetherWithTheHeldShiftWasTypedUnderIt() {
        let recorder = Recorder(), view = shiftSurface(recorder, rollover: true)
        let shift = Finger(x: 25, time: 1), a = Finger(x: 75, time: 1.05)
        view.touchesBegan([shift, a], with: nil)
        XCTAssertEqual(recorder.beginnings, [.shift, .character("a")])
        view.touchesEnded([a, shift], with: nil)
        XCTAssertEqual(recorder.keys, [.character("a")])
        XCTAssertEqual(recorder.holds, ["begin shift", "end shift typed"])
    }

    func testCancellingTheHeldShiftOrTrackingEndsTheHoldOnce() {
        let recorder = Recorder(), view = shiftSurface(recorder, rollover: true)
        let shift = Finger(x: 25, time: 1), a = Finger(x: 75, time: 1.05)
        view.touchesBegan([shift], with: nil)
        view.touchesBegan([a], with: nil)
        view.touchesCancelled([shift], with: nil)
        XCTAssertEqual(recorder.holds, ["begin shift", "end shift cancelled"])
        view.touchesEnded([a], with: nil)
        XCTAssertEqual(recorder.keys, [.character("a")])

        let second = Finger(x: 25, time: 2), b = Finger(x: 125, time: 2.05)
        view.touchesBegan([second], with: nil)
        view.touchesBegan([b], with: nil)
        view.cancelTracking()
        view.touchesEnded([second, b], with: nil)
        XCTAssertEqual(recorder.holds.suffix(2), ["begin shift", "end shift cancelled"])
        XCTAssertEqual(recorder.keys, [.character("a")])
    }

    func testAShiftAloneIsNeverHeldAsAModifier() {
        let recorder = Recorder(), view = shiftSurface(recorder, rollover: true)
        let shift = Finger(x: 25, time: 1)
        view.touchesBegan([shift], with: nil)
        view.touchesEnded([shift], with: nil)
        XCTAssertEqual(recorder.keys, [.shift])
        XCTAssertTrue(recorder.holds.isEmpty)
    }

    func testHoldingShiftTypesEveryLetterShiftedThenReleasesShift() throws {
        let typed = try typeOnController { view, frame in
            let shift = Finger(x: frame(.shift).midX, y: frame(.shift).midY, time: 1)
            view.touchesBegan([shift], with: nil)
            for (index, letter) in ["t", "a"].enumerated() {
                let key = frame(.character(letter))
                let finger = Finger(x: key.midX, y: key.midY, time: 1.2 + Double(index) * 0.2)
                view.touchesBegan([finger], with: nil)
                view.touchesEnded([finger], with: nil)
            }
            view.touchesEnded([shift], with: nil)
            let key = frame(.character("k"))
            let after = Finger(x: key.midX, y: key.midY, time: 2)
            view.touchesBegan([after], with: nil)
            view.touchesEnded([after], with: nil)
        }
        XCTAssertEqual(typed, "TAk")
    }

    func testAnOverlappedShiftTapCapitalisesOnlyTheNextLetter() throws {
        let typed = try typeOnController { view, frame in
            let shift = Finger(x: frame(.shift).midX, y: frame(.shift).midY, time: 1)
            let t = Finger(x: frame(.character("t")).midX, y: frame(.character("t")).midY, time: 1.05)
            view.touchesBegan([shift], with: nil)
            view.touchesBegan([t], with: nil)
            view.touchesEnded([shift], with: nil)
            view.touchesEnded([t], with: nil)
            let a = Finger(x: frame(.character("a")).midX, y: frame(.character("a")).midY, time: 1.5)
            view.touchesBegan([a], with: nil)
            view.touchesEnded([a], with: nil)
        }
        XCTAssertEqual(typed, "Ta")
    }

    /// Drives the real controller's touch surface and returns the Roman buffer.
    private func typeOnController(
        _ body: (KeyboardTouchSurfaceView, (KeyboardKey) -> CGRect) -> Void
    ) throws -> String {
        let controller = KeyboardViewController()
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 440, height: 253)
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        controller.view.layoutIfNeeded()
        defer {
            controller.beginAppearanceTransition(false, animated: false)
            controller.endAppearanceTransition()
        }
        let children = Mirror(reflecting: controller).children
        let view = try XCTUnwrap(children.first { $0.label == "keyboardTouchSurface" }?.value as? KeyboardTouchSurfaceView)
        let composer = try XCTUnwrap(children.first { $0.label == "composer" || $0.label == "$__lazy_storage_$_composer" }?.value as? KeyboardComposer)
        let regions = view.keyRows.flatMap { $0 }
        body(view) { key in regions.first { $0.key == key }?.visualFrame ?? .zero }
        return composer.romanBuffer
    }

    func testRolloverCommitsAPendingSpaceHoldAsASpace() async throws {
        let recorder = Recorder()
        let view = rolloverSurface(recorder)
        view.keyRows = [[
            .init(key: .space, visualFrame: CGRect(x: 0, y: 0, width: 75, height: 50)),
            .init(key: .character("a"), visualFrame: CGRect(x: 75, y: 0, width: 75, height: 50))
        ]]
        view.cursorDragHoldDuration = 0.02
        let space = Finger(x: 40, time: 1), letter = Finger(x: 110, time: 1.1)
        view.touchesBegan([space], with: nil)
        view.touchesBegan([letter], with: nil)
        XCTAssertEqual(recorder.keys, [.space])
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(recorder.cursorDragBeginnings, 0)
        view.touchesEnded([letter, space], with: nil)
        XCTAssertEqual(recorder.keys, [.space, .character("a")])
    }

    // MARK: - Long press

    func testAHeldLetterHandsItsMovesAndLiftToTheLongPressInsteadOfTyping() async throws {
        let recorder = Recorder()
        recorder.allowsLongPress = true
        let view = surface(recorder)
        view.longPressDuration = 0.02
        let finger = Finger(x: 25, time: 1)
        view.touchesBegan([finger], with: nil)
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(recorder.longPressKeys, [.character("a")])
        finger.point.x = 75
        view.touchesMoved([finger], with: nil)
        view.touchesEnded([finger], with: nil)
        XCTAssertTrue(recorder.keys.isEmpty, "A long press does not also type the key")
        XCTAssertEqual(recorder.longPressMoves.map(\.x), [75])
        XCTAssertEqual(recorder.longPressEnds.map(\.x), [75])
    }

    func testADeclinedLongPressStillTypesTheKey() async throws {
        let recorder = Recorder()
        let view = surface(recorder)
        view.longPressDuration = 0.02
        let finger = Finger(x: 25, time: 1)
        view.touchesBegan([finger], with: nil)
        try await Task.sleep(for: .milliseconds(60))
        view.touchesEnded([finger], with: nil)
        XCTAssertEqual(recorder.longPressKeys, [.character("a")])
        XCTAssertEqual(recorder.keys, [.character("a")])
    }

    func testAQuickTapNeverAsksForALongPress() async throws {
        let recorder = Recorder()
        recorder.allowsLongPress = true
        let view = surface(recorder)
        view.longPressDuration = 0.05
        let finger = Finger(x: 25, time: 1)
        view.touchesBegan([finger], with: nil)
        view.touchesEnded([finger], with: nil)
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertTrue(recorder.longPressKeys.isEmpty)
        XCTAssertEqual(recorder.keys, [.character("a")])
    }

    func testCancellingTrackingClosesAnOpenLongPress() async throws {
        let recorder = Recorder()
        recorder.allowsLongPress = true
        let view = surface(recorder)
        view.longPressDuration = 0.02
        view.touchesBegan([Finger(x: 25, time: 1)], with: nil)
        try await Task.sleep(for: .milliseconds(60))
        view.cancelTracking()
        XCTAssertEqual(recorder.longPressCancellations, 1)
        XCTAssertTrue(recorder.longPressEnds.isEmpty)
    }

    // MARK: - Native fast-typing buffer

    func testAHurriedTapJustAboveTheKeysCountsAsAKeyOnlyRightAfterTyping() {
        let view = surface(Recorder())
        view.keyAreaTop = 40
        view.fastTypingBuffer = 24
        // Before any typing, the area above the keys belongs to the bar.
        XCTAssertEqual(view.effectiveKeyAreaTop(at: 10), 40)
        let a = Finger(x: 25, time: 10)
        view.touchesBegan([a], with: nil)
        view.touchesEnded([a], with: nil)
        XCTAssertEqual(view.effectiveKeyAreaTop(at: 10.1), 16, "Full buffer within 0.2 s")
        XCTAssertEqual(view.effectiveKeyAreaTop(at: 10.275), 28, accuracy: 0.001, "Fading between 0.2 and 0.35 s")
        XCTAssertEqual(view.effectiveKeyAreaTop(at: 10.4), 40, "Gone after 0.35 s")
    }

    // MARK: - Native drag thresholds

    func testAFingertipRollAcrossABoundaryKeepsTheKeyItLandedOn() {
        let recorder = Recorder(), view = surface(recorder)
        let a = Finger(x: 42, time: 1) // Near a's right edge.
        view.touchesBegan([a], with: nil)
        a.point.x = 55 // 13 pt: over the boundary, under the 18 pt threshold.
        view.touchesMoved([a], with: nil)
        view.touchesEnded([a], with: nil)
        XCTAssertEqual(recorder.keys, [.character("a")])
    }

    func testALayoutPassUnderARolledFingerKeepsTheKeyItLandedOn() {
        let recorder = Recorder(), view = surface(recorder)
        let a = Finger(x: 42, time: 1)
        view.touchesBegan([a], with: nil)
        a.point.x = 55 // Over the boundary, under the drag threshold.
        view.touchesMoved([a], with: nil)
        // Every layout pass hands the surface the same rows again.
        let rows = view.keyRows
        view.keyRows = rows
        view.touchesEnded([a], with: nil)
        XCTAssertEqual(recorder.keys, [.character("a")])
    }

    func testRowsThatReallyChangeRepickFromWhereTheKeyWasLastChosen() {
        let recorder = Recorder(), view = surface(recorder)
        let finger = Finger(x: 42, time: 1)
        view.touchesBegan([finger], with: nil)
        finger.point.x = 55
        view.touchesMoved([finger], with: nil)
        view.keyRows = [[
            .init(key: .character("x"), visualFrame: CGRect(x: 0, y: 0, width: 50, height: 50)),
            .init(key: .character("y"), visualFrame: CGRect(x: 50, y: 0, width: 100, height: 50))
        ]]
        view.touchesEnded([finger], with: nil)
        XCTAssertEqual(recorder.keys, [.character("x")], "The finger chose its key at 42, not at 55")
    }

    func testARealLayoutPassDoesNotRetargetARolledFinger() throws {
        let controller = KeyboardViewController()
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 440, height: 253)
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        controller.view.layoutIfNeeded()
        defer {
            controller.beginAppearanceTransition(false, animated: false)
            controller.endAppearanceTransition()
        }
        let children = Mirror(reflecting: controller).children
        let view = try XCTUnwrap(children.first { $0.label == "keyboardTouchSurface" }?.value as? KeyboardTouchSurfaceView)
        let composer = try XCTUnwrap(children.first { $0.label == "composer" || $0.label == "$__lazy_storage_$_composer" }?.value as? KeyboardComposer)
        let regions = view.keyRows.flatMap { $0 }
        let a = try XCTUnwrap(regions.first { $0.key == .character("a") }).visualFrame
        let s = try XCTUnwrap(regions.first { $0.key == .character("s") }).visualFrame
        // Land on a's right edge and roll a few points into s, well under the
        // 18 pt a slide needs. Native keeps a.
        let finger = Finger(x: a.maxX - 2, y: a.midY, time: 1)
        view.touchesBegan([finger], with: nil)
        finger.point.x = s.minX + 2
        XCTAssertLessThan(finger.point.x - (a.maxX - 2), 18)
        view.touchesMoved([finger], with: nil)
        controller.view.setNeedsLayout()
        controller.view.layoutIfNeeded()
        view.touchesEnded([finger], with: nil)
        XCTAssertEqual(composer.romanBuffer, "a")
    }

    func testASlidePastTheThresholdRetargetsThenRepicksEveryTwelvePoints() {
        let recorder = Recorder(), view = surface(recorder)
        view.keyRows = [[
            .init(key: .character("a"), visualFrame: CGRect(x: 0, y: 0, width: 20, height: 50)),
            .init(key: .character("b"), visualFrame: CGRect(x: 20, y: 0, width: 20, height: 50)),
            .init(key: .character("c"), visualFrame: CGRect(x: 40, y: 0, width: 110, height: 50))
        ]]
        let finger = Finger(x: 10, time: 1)
        view.touchesBegan([finger], with: nil)
        finger.point.x = 28 // 18 pt: first re-pick, now on b.
        view.touchesMoved([finger], with: nil)
        finger.point.x = 39 // 11 pt more: below the subsequent 12 pt threshold.
        view.touchesMoved([finger], with: nil)
        view.touchesEnded([finger], with: nil)
        XCTAssertEqual(recorder.keys, [.character("b")])

        let second = Finger(x: 10, time: 2)
        view.touchesBegan([second], with: nil)
        second.point.x = 28
        view.touchesMoved([second], with: nil)
        second.point.x = 40 // 12 pt more: re-picks again, now on c.
        view.touchesMoved([second], with: nil)
        view.touchesEnded([second], with: nil)
        XCTAssertEqual(recorder.keys, [.character("b"), .character("c")])
    }

    func testAHeldDeleteKeepsDeletingWhenTheFingerSlidesOff() {
        let recorder = Recorder(), view = surface(recorder)
        let delete = Finger(x: 125, time: 1)
        view.touchesBegan([delete], with: nil)
        delete.point.x = 25 // Far onto "a".
        view.touchesMoved([delete], with: nil)
        view.touchesEnded([delete], with: nil)
        XCTAssertEqual(recorder.keys, [.backspace])
    }

    func testSlidingOntoDeleteNeverDeletes() {
        let recorder = Recorder(), view = surface(recorder)
        let b = Finger(x: 75, time: 1)
        view.touchesBegan([b], with: nil)
        b.point.x = 125
        view.touchesMoved([b], with: nil)
        view.touchesEnded([b], with: nil)
        XCTAssertEqual(recorder.keys, [.character("b")])
    }

    func testOverlappingLettersReachRealComposerInOrder() throws {
        try checkControllerOverlap(first: .character("a"), expected: "ab")
    }

    func testOpeningEmojiPanelDoesNotCommitQueuedLetterIntoHiddenKeyboard() throws {
        try checkControllerOverlap(first: .emoji, expected: "")
    }

    private func checkControllerOverlap(first: KeyboardKey, expected: String) throws {
        let controller = KeyboardViewController()
        controller.loadViewIfNeeded()
        controller.view.frame = CGRect(x: 0, y: 0, width: 440, height: 253)
        controller.beginAppearanceTransition(true, animated: false)
        controller.endAppearanceTransition()
        controller.view.layoutIfNeeded()
        defer {
            controller.beginAppearanceTransition(false, animated: false)
            controller.endAppearanceTransition()
        }
        let children = Mirror(reflecting: controller).children
        let view = try XCTUnwrap(children.first { $0.label == "keyboardTouchSurface" }?.value as? KeyboardTouchSurfaceView)
        let composer = try XCTUnwrap(children.first { $0.label == "composer" || $0.label == "$__lazy_storage_$_composer" }?.value as? KeyboardComposer)
        view.frame = CGRect(x: 0, y: 0, width: 100, height: 50)
        view.keyRows = [[
            .init(key: first, visualFrame: CGRect(x: 0, y: 0, width: 50, height: 50)),
            .init(key: .character("b"), visualFrame: CGRect(x: 50, y: 0, width: 50, height: 50))
        ]]
        let a = Finger(x: 25, time: 1), b = Finger(x: 75, time: 2)
        view.touchesBegan([a], with: nil)
        view.touchesBegan([b], with: nil)
        view.touchesEnded([b], with: nil)
        view.touchesEnded([a], with: nil)
        XCTAssertEqual(composer.romanBuffer, expected)
    }
}
