import CoreGraphics
import XCTest
@testable import ObadhKeyboardCore

final class KeyboardCursorAccelerationTests: XCTestCase {
    func testTheNativeCurveIsContinuousAndGrowsWithSpeed() {
        XCTAssertEqual(KeyboardCursorAcceleration.gain(forSpeed: 0), 0)
        XCTAssertEqual(KeyboardCursorAcceleration.gain(forSpeed: 1), 0.04, accuracy: 1e-9)
        XCTAssertEqual(KeyboardCursorAcceleration.gain(forSpeed: 2), 0.16, accuracy: 1e-9)
        XCTAssertEqual(KeyboardCursorAcceleration.gain(forSpeed: 5), 0.64, accuracy: 1e-9)
        XCTAssertEqual(KeyboardCursorAcceleration.gain(forSpeed: 5.0001), 0.64, accuracy: 1e-3)
        var previous: CGFloat = -1
        for v in stride(from: CGFloat(0), through: 40, by: 0.25) {
            let gain = KeyboardCursorAcceleration.gain(forSpeed: v)
            XCTAssertGreaterThanOrEqual(gain, previous)
            previous = gain
        }
    }

    func testDirectionIsPreserved() {
        let frame = KeyboardCursorAcceleration.frameDuration
        XCTAssertEqual(KeyboardCursorAcceleration.accelerated(-10, over: frame),
                       -KeyboardCursorAcceleration.accelerated(10, over: frame))
        XCTAssertGreaterThan(KeyboardCursorAcceleration.accelerated(10, over: frame), 10)
    }

    func testSpeedIsMeasuredPerFrameNotPerEvent() {
        // 30 pt in one frame is a sweep; 30 pt over a second is a slow drag that
        // happened to arrive as one event.
        let sweep = KeyboardCursorAcceleration.accelerated(30, over: KeyboardCursorAcceleration.frameDuration)
        let slow = KeyboardCursorAcceleration.accelerated(30, over: 1)
        XCTAssertGreaterThan(sweep, 60)
        XCTAssertEqual(slow, 30, accuracy: 0.1)
    }
}
