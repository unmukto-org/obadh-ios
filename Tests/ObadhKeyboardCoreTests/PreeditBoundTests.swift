import XCTest
@testable import ObadhKeyboardCore

final class PreeditBoundTests: XCTestCase {
    func testTheBoundIsSixtyFourScalarsAndTwoHundredFiftySixBytes() {
        XCTAssertTrue(PreeditBound.contains(String(repeating: "a", count: 64)))
        XCTAssertFalse(PreeditBound.contains(String(repeating: "a", count: 65)))
        XCTAssertTrue(PreeditBound.contains(String(repeating: "অ", count: 64)), "192 bytes")
        XCTAssertFalse(PreeditBound.contains(String(repeating: "😀", count: 65)), "Over both bounds")
        XCTAssertTrue(PreeditBound.contains(String(repeating: "😀", count: 64)), "256 bytes exactly")
        XCTAssertFalse(PreeditBound.contains(String(repeating: "😀", count: 64) + "a"))
    }

    /// The engine's own table for `engine_keys` (generator.rs).
    func testTheEscapeMatchesTheEnginesKhandaTaRule() {
        for (raw, keys) in [
            ("", ""),
            ("utqpol", "ut``pol"),
            ("Tq", "T``"),
            ("tq", "t``"),
            ("tqq", "tqq"),
            ("tQ", "tQ"),
            ("qt", "qt"),
            ("tqtq", "t``t``"),
            ("tqqtq", "tqqt``"),
            ("আtqবা", "আt``বা"),
            ("kotha", "kotha"),
        ] {
            XCTAssertEqual(PreeditBound.escaped(raw), keys, raw)
        }
    }
}
