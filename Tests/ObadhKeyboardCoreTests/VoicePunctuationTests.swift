import Foundation
import XCTest
@testable import ObadhKeyboardCore

final class VoicePunctuationTests: XCTestCase {
    private typealias Placed = VoicePunctuation.Placed

    private func final(_ text: String) -> VoiceTranscript {
        VoiceTranscript(text: text, stableLength: text.count, isFinal: true)
    }

    func testClosingMarksAttachToTheWordBefore() {
        let merged = VoicePunctuation.merge(final("আমি ভাত খাই তুমি কি খাবে"), marks: [
            Placed(id: 1, mark: "।", afterWord: 3),
            Placed(id: 2, mark: "?", afterWord: 6),
        ])
        XCTAssertEqual(merged.text, "আমি ভাত খাই। তুমি কি খাবে?")
        XCTAssertEqual(merged.stableLength, merged.text.count)
    }

    func testOpeningJoiningAndAdjacentMarks() {
        let merged = VoicePunctuation.merge(final("সে বলল চলো ঘর বাড়ি"), marks: [
            Placed(id: 1, mark: ":", afterWord: 2),
            Placed(id: 2, mark: "“", afterWord: 2),
            Placed(id: 3, mark: "”", afterWord: 3),
            Placed(id: 4, mark: "-", afterWord: 4),
            Placed(id: 5, mark: "?", afterWord: 5),
            Placed(id: 6, mark: "!", afterWord: 5),
        ])
        XCTAssertEqual(merged.text, "সে বলল: “চলো” ঘর-বাড়ি?!")
    }

    func testPendingMarksFollowEverythingAndAreNotStable() {
        let live = VoiceTranscript(text: "আমি ভাত খাই", stableLength: "আমি ভাত".count, isFinal: false)
        let merged = VoicePunctuation.merge(live, marks: [
            Placed(id: 1, mark: ",", afterWord: 1),
            Placed(id: 2, mark: "।", afterWord: nil),
        ])
        XCTAssertEqual(merged.text, "আমি, ভাত খাই।")
        XCTAssertEqual(String(merged.stableText), "আমি, ভাত")
    }

    func testMarkPinnedPastTheWordsStaysAtTheEnd() {
        let merged = VoicePunctuation.merge(final("আমি ভাত"), marks: [Placed(id: 1, mark: "।", afterWord: 5)])
        XCTAssertEqual(merged.text, "আমি ভাত।")
    }

    func testMarkBeforeAnyWordLeadsTheText() {
        let merged = VoicePunctuation.merge(final("তুমি"), marks: [Placed(id: 1, mark: "।", afterWord: 0)])
        XCTAssertEqual(merged.text, "। তুমি")
        XCTAssertTrue(VoicePunctuation.startsAttachedLeft(merged.text))
        XCTAssertFalse(VoicePunctuation.startsAttachedLeft("“তুমি"))
        XCTAssertFalse(VoicePunctuation.startsAttachedLeft("তুমি"))
    }

    func testPairedKeysOpenThenClose() {
        XCTAssertEqual(VoicePunctuation.Key.quote.mark(after: []), "“")
        XCTAssertEqual(VoicePunctuation.Key.quote.mark(after: ["“"]), "”")
        XCTAssertEqual(VoicePunctuation.Key.quote.mark(after: ["“", "”"]), "“")
        XCTAssertEqual(VoicePunctuation.Key.parenthesis.mark(after: ["(", "“"]), ")")
        XCTAssertEqual(VoicePunctuation.Key.daari.mark(after: ["“"]), "।")
    }

    func testRestoredTextWithMarksRoundTrips() {
        let text = "সে বলল: “চলো” ঘর-বাড়ি।"
        let merged = VoicePunctuation.merge(final(text), marks: [
            Placed(id: 1, mark: "!", afterWord: VoiceTranscriptBuilder.words(text).count),
        ])
        XCTAssertEqual(merged.text, text + "!")
    }
}
