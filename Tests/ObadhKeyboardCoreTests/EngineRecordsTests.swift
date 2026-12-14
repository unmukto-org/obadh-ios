import Foundation
import XCTest
@testable import ObadhKeyboardCore

/// The C ABI 4 record layouts, decoded from bytes built here field by field,
/// including the truncated and malformed answers a decoder must survive.
final class EngineRecordsTests: XCTestCase {
    private struct Writer {
        var bytes: [UInt8] = []
        mutating func u8(_ value: UInt8) { bytes.append(value) }
        mutating func u16(_ value: UInt16) { for i in 0..<2 { bytes.append(UInt8(truncatingIfNeeded: value >> (8 * i))) } }
        mutating func u32(_ value: UInt32) { for i in 0..<4 { bytes.append(UInt8(truncatingIfNeeded: value >> (8 * i))) } }
        mutating func u64(_ value: UInt64) { for i in 0..<8 { bytes.append(UInt8(truncatingIfNeeded: value >> (8 * i))) } }
        mutating func f32(_ value: Float) { u32(value.bitPattern) }
        mutating func str(_ text: String) { u32(UInt32(text.utf8.count)); bytes.append(contentsOf: text.utf8) }
        mutating func shortStr(_ text: String) { u8(UInt8(text.utf8.count)); bytes.append(contentsOf: text.utf8) }
        mutating func correction(_ text: String, source: UInt8, edit: UInt16, repair: UInt16, frequency: UInt64, confidence: UInt16) {
            str(text); u8(source); u16(edit); u16(repair); u64(frequency); u16(confidence)
        }
    }

    func testDetailedCorrectionsMapTheNoValueSentinels() {
        var w = Writer()
        w.u32(2)
        w.correction("বাংলা", source: 12, edit: 0, repair: 0xFFFF, frequency: 137_381, confidence: 991)
        w.correction("বনিহালা", source: 1, edit: 2, repair: 3, frequency: 12, confidence: 0xFFFF)
        let items = EngineRecords.detailedCorrections(w.bytes)
        XCTAssertEqual(items, [
            DetailedCorrection(text: "বাংলা", source: 12, editCost: 0, romanRepairCost: nil, frequency: 137_381, confidence: 991),
            DetailedCorrection(text: "বনিহালা", source: 1, editCost: 2, romanRepairCost: 3, frequency: 12, confidence: nil),
        ])
        // A record cut short decodes as far as it is whole.
        XCTAssertEqual(EngineRecords.detailedCorrections(Array(w.bytes.dropLast(3))).count, 1)
        XCTAssertEqual(EngineRecords.detailedCorrections([]), [])
    }

    private func rankBytes(flags: UInt32, gate: Bool) -> [UInt8] {
        var w = Writer()
        w.u32(3); w.u32(flags); w.f32(0.125)
        func item(_ text: String, flags: UInt8, index: UInt32, probability: Float) {
            w.str(text); w.u8(flags); w.u32(index); w.u8(0); w.u16(0); w.u16(0xFFFF); w.u64(9); w.u16(0xFFFF); w.f32(probability)
        }
        item("বাংলা", flags: 0, index: 1, probability: 0.75)
        item("বানহ্লা", flags: 1, index: 0, probability: 0.0625)
        item("বাংলাদেশ", flags: 2, index: 0xFFFF_FFFF, probability: 0.03125)
        if gate {
            w.u32(1)
            w.correction("বাংলা", source: 12, edit: 0, repair: 0xFFFF, frequency: 137_381, confidence: 991)
        }
        return w.bytes
    }

    func testRankDecodesItemsFlagsAndTheGateSection() {
        let ranked = EngineRecords.rank(rankBytes(flags: 1, gate: true), gate: true)
        XCTAssertEqual(ranked.items.map(\.text), ["বাংলা", "বানহ্লা", "বাংলাদেশ"])
        XCTAssertEqual(ranked.items.map(\.isLiteral), [false, true, false])
        XCTAssertEqual(ranked.items.map(\.isProposed), [false, false, true])
        XCTAssertEqual(ranked.items.map(\.generatorIndex), [1, 0, nil])
        XCTAssertEqual(ranked.items.map(\.probability), [0.75, 0.0625, 0.03125])
        XCTAssertEqual(ranked.none, 0.125)
        XCTAssertEqual(ranked.displayTexts, ["বাংলা", "বাংলাদেশ"], "The bar's candidates leave the literal out")
        XCTAssertEqual(ranked.gate.map(\.text), ["বাংলা"])
        XCTAssertFalse(ranked.noRanker || ranked.noLanguageModel || ranked.rankerBoundElsewhere)
    }

    func testRankWithoutProbabilitiesReportsWhyAndHasNoNoneScore() {
        let ranked = EngineRecords.rank(rankBytes(flags: 2 | 4 | 8, gate: false), gate: false)
        XCTAssertTrue(ranked.rankerBoundElsewhere && ranked.noRanker && ranked.noLanguageModel)
        XCTAssertNil(ranked.none)
        XCTAssertEqual(ranked.items.map(\.probability), [nil, nil, nil])
        XCTAssertTrue(ranked.gate.isEmpty)
        XCTAssertEqual(EngineRecords.rank([1, 0, 0], gate: true), RankedCandidates())
    }

    func testNextWordsScoresAndStringLists() {
        var w = Writer()
        w.u32(2); w.str("ভাত"); w.u8(2); w.f32(-1.5); w.str("খাই"); w.u8(3); w.f32(-2)
        XCTAssertEqual(EngineRecords.nextWords(w.bytes), [
            NextWord(text: "ভাত", personal: false, offeredByModel: true, score: -1.5),
            NextWord(text: "খাই", personal: true, offeredByModel: true, score: -2),
        ])
        var s = Writer()
        s.u32(2); s.f32(-3.25); s.u8(1); s.f32(-20); s.u8(2)
        XCTAssertEqual(EngineRecords.scores(s.bytes), [
            WordScore(logProbability: -3.25, known: true, hiddenAfterContext: false),
            WordScore(logProbability: -20, known: false, hiddenAfterContext: true),
        ])
        let packed = EngineRecords.packStringList(["আমি", "তুমি"])
        XCTAssertEqual(EngineRecords.stringList(packed), ["আমি", "তুমি"])
        XCTAssertEqual(EngineRecords.stringList(EngineRecords.packStringList([])), [])
    }

    func testWordEmojiAndSmileys() {
        var w = Writer()
        w.u8(2); w.u8(2); w.shortStr("🎂"); w.shortStr("🎉")
        XCTAssertEqual(EngineRecords.wordEmoji(w.bytes), WordEmojiMatch(words: 2, emoji: ["🎂", "🎉"]))
        XCTAssertEqual(EngineRecords.wordEmoji([0, 0]), .none)
        XCTAssertEqual(EngineRecords.wordEmoji([]), .none)

        var exact = Writer()
        exact.u8(1); exact.shortStr("❤️")
        XCTAssertEqual(EngineRecords.smiley(exact.bytes), SmileyMatch(exact: true, longer: false, emoji: "❤️"))
        XCTAssertEqual(EngineRecords.smiley([2, 0]), SmileyMatch(exact: false, longer: true, emoji: nil))
        XCTAssertTrue(EngineRecords.smiley([2, 0]).isPrefix)
        XCTAssertEqual(EngineRecords.smiley([0, 0]), .none)
        XCTAssertEqual(EngineRecords.smiley([]), .none)
    }
}
