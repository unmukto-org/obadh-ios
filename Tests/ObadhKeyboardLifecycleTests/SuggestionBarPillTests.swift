import UIKit
import XCTest

/// The pressed candidate is drawn as native's pill, with the separators beside
/// it hidden (TUIPredictionView, UIKit/TextInputUI 26.5).
@MainActor
final class SuggestionBarPillTests: XCTestCase {
    private func children<T>(_ name: String, of bar: SuggestionBarView) throws -> T {
        try XCTUnwrap(Mirror(reflecting: bar).children.first { $0.label == name }?.value as? T)
    }

    private final class Finger: UITouch {
        var point: CGPoint
        init(_ point: CGPoint) { self.point = point; super.init() }
        override func location(in view: UIView?) -> CGPoint { point }
    }

    private final class Picker: SuggestionBarViewDelegate {
        var picked: [String] = []
        func suggestionBar(_ suggestionBar: SuggestionBarView, didSelect suggestion: KeyboardSuggestion) {
            picked.append(suggestion.text)
        }
        func suggestionBar(_ suggestionBar: SuggestionBarView, didSelectEmoji emoji: String) {}
        func suggestionBar(_ suggestionBar: SuggestionBarView, didPickEmojiVariant emoji: String, base: String) {}
        func suggestionBar(_ suggestionBar: SuggestionBarView, variantOptionsFor base: String) -> [EmojiItem] { [] }
        func suggestionBarDidTapMic(_ suggestionBar: SuggestionBarView) {}
    }

    func testThePressedPillFollowsTheFingerAndLiftingPicksTheCandidateUnderIt() throws {
        let bar = SuggestionBarView()
        let picker = Picker()
        bar.delegate = picker
        bar.frame = CGRect(x: 0, y: 0, width: 402, height: 45)
        bar.update(suggestions: [
            .init(text: "আমি", source: .deterministic),
            .init(text: "আমার", source: .autocorrect),
            .init(text: "আমরা", source: .autosuggest)
        ])
        bar.layoutIfNeeded()
        let slots: [UIControl] = try children("slotControls", of: bar)
        func center(_ index: Int) -> CGPoint {
            let frame = slots[index].convert(slots[index].bounds, to: bar)
            return CGPoint(x: frame.midX, y: frame.midY)
        }
        let finger = Finger(center(0))
        bar.touchesBegan([finger], with: nil)
        XCTAssertTrue(slots[0].isHighlighted)
        finger.point = center(1)
        bar.touchesMoved([finger], with: nil)
        XCTAssertFalse(slots[0].isHighlighted)
        XCTAssertTrue(slots[1].isHighlighted)
        bar.touchesEnded([finger], with: nil)
        XCTAssertFalse(slots[1].isHighlighted)
        XCTAssertEqual(picker.picked, ["আমার"])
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
