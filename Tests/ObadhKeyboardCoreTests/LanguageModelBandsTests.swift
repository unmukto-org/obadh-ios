import XCTest
@testable import ObadhKeyboardCore

/// Reading obadh-lm's bands from the layout of `obadh-lm.obnlm`. The real
/// file's bands are checked against the engine in ObadhEngineTests.
final class LanguageModelBandsTests: XCTestCase {
    /// বাড়ি in NFC: ড় is ড and a nukta.
    private static let nfc = "ব\u{09BE}\u{09A1}\u{09BC}\u{09BF}"

    /// A file in the model's layout: header, an empty tensor table, the
    /// vocabulary offsets and its text.
    private func file(words: [String], edges: [Int], magic: String = "OBNEURALLM_V1", version: UInt32 = 1) -> Data {
        var data = Data()
        func u32(_ value: Int) { withUnsafeBytes(of: UInt32(value).littleEndian) { data.append(contentsOf: $0) } }
        let text = words.map { Data($0.utf8) }
        data.append(contentsOf: Array(magic.utf8) + Array(repeating: 0, count: 16 - magic.utf8.count))
        u32(Int(version))
        // vocabulary, dim, layers, heads, kv heads, ff, ctx, bands
        for value in [words.count, 8, 1, 1, 1, 8, 4, edges.count - 1] { u32(value) }
        for edge in edges { u32(edge) }
        data.append(Data(count: 88 - data.count))
        data.append(contentsOf: [0, 0, 0x80, 0x3F]) // rope base 1.0
        u32(0) // tensors
        u32(text.reduce(0) { $0 + $1.count })
        data.append(Data(count: 112 - data.count))
        var offset = 0
        u32(0)
        for word in text { offset += word.count; u32(offset) }
        text.forEach { data.append($0) }
        return data
    }

    func testEachTailBandGivesItsFirstWordInTheEnginesModelForm() throws {
        // বাড়ি twice: with ড় as one scalar (not NFC, which splits it) and split.
        let words = ["আমি", "তুমি", "x", "ব\u{09BE}\u{09DC}\u{09BF}", "কাল\u{200C}", Self.nfc, "রাত", "দিন"]
        let bands = try XCTUnwrap(LanguageModelBands(data: file(words: words, edges: [0, 2, 6, 8])))
        XCTAssertEqual(bands.edges, [0, 2, 6, 8])
        // Band 1 starts with Latin, a word not in NFC and one with a joiner:
        // none is a word the engine reads as itself.
        XCTAssertEqual(bands.representatives.map { Array($0.unicodeScalars) },
                       [Array(Self.nfc.unicodeScalars), Array("রাত".unicodeScalars)])
    }

    func testAWordNotInNFCIsNotTheEnginesForm() {
        XCTAssertTrue(LanguageModelBands.isModelForm(Self.nfc))
        XCTAssertFalse(LanguageModelBands.isModelForm("ব\u{09BE}\u{09DC}\u{09BF}"))
        XCTAssertFalse(LanguageModelBands.isModelForm(""))
        XCTAssertFalse(LanguageModelBands.isModelForm("আমি তুমি"))
    }

    func testAFileOfAnotherShapeGivesNoBands() {
        let words = ["আমি", "তুমি", "রাত"]
        XCTAssertNotNil(LanguageModelBands(data: file(words: words, edges: [0, 1, 3])))
        XCTAssertNil(LanguageModelBands(data: file(words: words, edges: [0, 1, 3], magic: "OBNEURALLM_V2")))
        XCTAssertNil(LanguageModelBands(data: file(words: words, edges: [0, 1, 3], version: 2)))
        XCTAssertNil(LanguageModelBands(data: file(words: words, edges: [0, 2, 2])))
        XCTAssertNil(LanguageModelBands(data: file(words: words, edges: [0, 1, 4])))
        XCTAssertNil(LanguageModelBands(data: file(words: words, edges: [0, 1, 3]).prefix(120)))
        XCTAssertNil(LanguageModelBands(data: Data()))
    }
}
