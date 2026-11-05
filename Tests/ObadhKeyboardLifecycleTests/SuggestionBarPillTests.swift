import UIKit
import XCTest

/// The pressed candidate is drawn as native's pill, with the separators beside
/// it hidden (TUIPredictionView, UIKit/TextInputUI 26.5).
@MainActor
final class SuggestionBarPillTests: XCTestCase {
    private func children<T>(_ name: String, of bar: SuggestionBarView) throws -> T {
        try XCTUnwrap(Mirror(reflecting: bar).children.first { $0.label == name }?.value as? T)
    }

    func testPressingACandidateHidesTheSeparatorsBesideIt() throws {
        let bar = SuggestionBarView()
        bar.frame = CGRect(x: 0, y: 0, width: 402, height: 45)
        bar.update(suggestions: [
            .init(text: "আমি", source: .deterministic),
            .init(text: "আমার", source: .autocorrect),
            .init(text: "আমরা", source: .autosuggest)
        ])
        bar.layoutIfNeeded()
        let slots: [UIControl] = try children("slotControls", of: bar)
        let separators: [UIView] = try children("separators", of: bar)
        XCTAssertEqual(separators.count, 2)
        XCTAssertTrue(separators.allSatisfy { !$0.isHidden })

        slots[1].isHighlighted = true
        XCTAssertTrue(separators.allSatisfy(\.isHidden), "Both separators touch the middle candidate")
        slots[1].isHighlighted = false
        XCTAssertTrue(separators.allSatisfy { !$0.isHidden })

        slots[0].isHighlighted = true
        XCTAssertTrue(separators[0].isHidden)
        XCTAssertFalse(separators[1].isHidden)
        slots[0].isHighlighted = false
    }
}
