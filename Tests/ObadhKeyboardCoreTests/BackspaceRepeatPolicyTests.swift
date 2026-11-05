import XCTest
@testable import ObadhKeyboardCore

final class BackspaceRepeatPolicyTests: XCTestCase {
    private let policy = BackspaceRepeatPolicy.nativeLike

    /// Native iOS 26.5 values (UIKitCore `_UIKeyboardStateManager`).
    func testMatchesNativeTiming() {
        XCTAssertEqual(policy.initialDelay, 0.5)
        XCTAssertEqual(policy.stage(completedRepeats: 0), BackspaceRepeatStage(unit: .character, interval: 0.1))
    }

    /// The first twenty repeats delete characters at an even pace, so short
    /// corrections stay controllable.
    func testShortHoldDeletesCharactersEvenly() {
        for repeats in 0..<20 {
            XCTAssertEqual(policy.stage(completedRepeats: repeats), BackspaceRepeatStage(unit: .character, interval: 0.1))
        }
    }

    /// After twenty repeats (about 2.5 s) it deletes two whole words per repeat.
    func testSustainedHoldDeletesWords() {
        XCTAssertEqual(policy.stage(completedRepeats: 20), BackspaceRepeatStage(unit: .word, interval: 0.35, count: 2))
        XCTAssertEqual(policy.stage(completedRepeats: 60).unit, .word)
    }
}
