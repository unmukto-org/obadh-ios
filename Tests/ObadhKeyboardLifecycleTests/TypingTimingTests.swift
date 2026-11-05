#if DEBUG
import XCTest
import QuartzCore
import UIKit

@MainActor
final class TypingTimingTests: XCTestCase {
    func testOffDoesNotRecordOrAllocateRing() {
        let logger = TypingTiming(capacity: 3)
        logger.receiveDown(ObjectIdentifier(NSObject()), hardwareTime: 1)
        logger.record("ignored")
        XCTAssertEqual(logger.snapshot().events.count, 0)
        XCTAssertEqual(logger.snapshot().recorderCalls, 0)
    }

    func testRingWrapKeepsChronologicalTailAndReportsLoss() {
        let logger = TypingTiming(capacity: 3)
        logger.start()
        for i in 0..<5 { logger.record("test-\(i)") }
        let snapshot = logger.snapshot()
        XCTAssertEqual(snapshot.events.map(\.stage), ["test-2", "test-3", "test-4"])
        XCTAssertEqual(snapshot.droppedEvents, 3)
        XCTAssertEqual(snapshot.events.map(\.sequence), [4,5,6])
    }

    func testContactScopeAndOldSessionAsyncResultsCannotLeak() {
        let logger = TypingTiming(capacity: 30), touch = NSObject()
        logger.start()
        let receipt = CACurrentMediaTime()
        logger.receiveDown(ObjectIdentifier(touch), hardwareTime: 1, receiptTime: receipt)
        XCTAssertEqual(logger.snapshot().events.last?.time, receipt)
        let origin = logger.origin(for: ObjectIdentifier(touch))
        logger.withOrigin(origin) { logger.record("highlight_model") }
        XCTAssertNil(logger.currentOrigin)
        logger.receiveEnd(ObjectIdentifier(touch), hardwareTime: 2, cancelled: false)
        XCTAssertEqual(logger.snapshot().events.filter { $0.contact == origin?.contact }.count, 3)
        logger.start()
        logger.finishSuggestion(origin: origin, generation: 1, applied: true)
        XCTAssertFalse(logger.snapshot().events.contains { $0.stage == "suggestion_generation_end" })
    }

    func testProgrammaticCancelReleasesIdentityForAReusedTouchObject() throws {
        let logger = TypingTiming(capacity: 20), touch = NSObject()
        logger.start()
        logger.receiveDown(ObjectIdentifier(touch), hardwareTime: 1)
        let first = try XCTUnwrap(logger.origin(for: ObjectIdentifier(touch)))
        logger.cancelTracked(ObjectIdentifier(touch), origin: first)
        logger.receiveDown(ObjectIdentifier(touch), hardwareTime: 2)
        let second = try XCTUnwrap(logger.origin(for: ObjectIdentifier(touch)))
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(logger.snapshot().events.filter { $0.stage == "touch_down" }.count, 2)
    }

    func testMicrobenchmarkPreservesRealTrace() {
        let logger = TypingTiming(capacity: 10)
        logger.start(); logger.record("sentinel")
        let before = logger.snapshot().events.map(\.sequence)
        let result = logger.benchmark(iterations: 100)
        XCTAssertEqual(logger.snapshot().events.map(\.sequence), before)
        XCTAssertEqual(result.iterations, 100)
        XCTAssertGreaterThanOrEqual(result.enabledNanosecondsPerCall, 0)
        logger.start()
        XCTAssertNil(logger.snapshot().benchmark)
    }

    private final class Finger: UITouch {
        let point: CGPoint
        let time: Double
        init(x: CGFloat, time: Double) { point = CGPoint(x: x, y: 25); self.time = time; super.init() }
        override func location(in view: UIView?) -> CGPoint { point }
        override var timestamp: TimeInterval { time }
    }
    private final class Receiver: KeyboardTouchSurfaceViewDelegate {
        func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didBegin key: KeyboardKey) { TypingTiming.shared.record("test_delegate_begin") }
        func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didMoveTo key: KeyboardKey) {}
        func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didUpdateFlickProgress progress: CGFloat, on key: KeyboardKey) {}
        func keyboardTouchSurface(_ view: KeyboardTouchSurfaceView, didEnd key: KeyboardKey?, flickedDown: Bool) { TypingTiming.shared.record("test_delegate_end") }
        func keyboardTouchSurfaceDidCancel(_ view: KeyboardTouchSurfaceView) {}
    }
    func testQueuedReleaseKeepsItsOriginalContactThroughDelegateDrain() throws {
        let logger = TypingTiming.shared
        logger.start(); defer { logger.stop() }
        let receiver = Receiver(), surface = KeyboardTouchSurfaceView(frame: CGRect(x: 0, y: 0, width: 100, height: 50))
        surface.delegate = receiver
        surface.keyRows = [[KeyboardTouchKeyRegion(key: .character("a"), visualFrame: CGRect(x: 0, y: 0, width: 50, height: 50)),
                            KeyboardTouchKeyRegion(key: .character("b"), visualFrame: CGRect(x: 50, y: 0, width: 50, height: 50))]]
        let a = Finger(x: 25, time: 1), b = Finger(x: 75, time: 1.02)
        surface.touchesBegan([a], with: nil); surface.touchesBegan([b], with: nil)
        surface.touchesEnded([b], with: nil); surface.touchesEnded([a], with: nil)
        let events = logger.snapshot().events
        let down = events.filter { $0.stage == "touch_down" }
        let end = events.filter { $0.stage == "test_delegate_end" }
        XCTAssertEqual(end.map(\.contact), down.map(\.contact))
        let lastUp = try XCTUnwrap(events.last { $0.stage == "touch_up" })
        let secondBegin = try XCTUnwrap(events.first { $0.stage == "announce" && $0.contact == down[1].contact })
        XCTAssertGreaterThan(secondBegin.sequence, lastUp.sequence)
        XCTAssertNil(logger.currentOrigin)
    }

    func testExplicitDumpEncodesOffMainAndKeepsRing() async throws {
        let logger = TypingTiming(capacity: 10)
        logger.start(); logger.record("sentinel"); logger.stop()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = try XCTUnwrap(logger.dump(to: directory))
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: url.path) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let snapshot = try JSONDecoder().decode(TypingTiming.Snapshot.self, from: Data(contentsOf: url))
        XCTAssertFalse(snapshot.enabled)
        XCTAssertTrue(snapshot.events.contains { $0.stage == "sentinel" })
        XCTAssertEqual(logger.snapshot().events.count, snapshot.events.count)
    }
}
#endif
