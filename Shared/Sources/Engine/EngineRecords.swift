import Foundation

/// The answers of the engine's C ABI (version 4), decoded from its packed
/// little-endian records (docs/design/engine-1.0.md, 10.1, in obadh_engine).
/// Kept free of the C module so the decoding is unit-tested off-device.

/// One correction candidate of the generator, in its own order, with the
/// provenance the auto-insert gate reads.
struct DetailedCorrection: Equatable, Sendable {
    /// Frozen, append-only source codes from the engine. Unknown codes must be
    /// treated as not auto-replaceable. Code 11 is not assigned.
    enum Source {
        static let exact: UInt8 = 0
        static let editDistance: UInt8 = 1
        static let diacriticEdit: UInt8 = 2
        static let orthographicVowelLength: UInt8 = 3
        static let prefixCompletion: UInt8 = 4
        static let stemSuffixCompletion: UInt8 = 5
        static let skeletonVowelDrop: UInt8 = 6
        static let consonantConfusion: UInt8 = 7
        static let romanRepairExact: UInt8 = 8
        static let englishLoanwordExact: UInt8 = 9
        static let englishLoanwordFuzzy: UInt8 = 10
        /// The learned roman to Bangla channel; carries a calibrated confidence.
        static let transliteration: UInt8 = 12
    }

    let text: String
    let source: UInt8
    let editCost: UInt16
    /// nil when the engine reports no roman-side repair (wire value 0xFFFF).
    let romanRepairCost: UInt16?
    /// Lexicon frequency of the candidate word.
    let frequency: UInt64
    /// Calibrated confidence in thousandths (0...1000) from channels that report
    /// one; nil on the wire value 0xFFFF.
    var confidence: UInt16? = nil
}

/// `obadh_session_rank`: every candidate once, best first in the learned order,
/// and (when asked for) the generator's own list for the auto-insert gate.
struct RankedCandidates: Equatable, Sendable {
    struct Item: Equatable, Sendable {
        let text: String
        let isLiteral: Bool
        /// Proposed by obadh-lm rather than offered by the generator.
        let isProposed: Bool
        /// The item's index in the generator's original order; nil when the
        /// generator did not offer it.
        let generatorIndex: UInt32?
        /// The calibrated probability that this is the intended word, when the
        /// model contributed; nil otherwise.
        let probability: Float?
    }

    var items: [Item] = []
    /// The probability that none of the items is meant, when the model contributed.
    var none: Float?
    /// The ranker is bound to other files than the ones opened (generator order).
    var rankerBoundElsewhere = false
    var noRanker = false
    var noLanguageModel = false
    /// The generator's corrections in its own order (the gate section), when asked for.
    var gate: [DetailedCorrection] = []

    /// The candidates after the literal, in the order the bar shows them.
    var displayTexts: [String] {
        items.filter { !$0.isLiteral }.map(\.text)
    }
}

/// One next word of `obadh_session_suggest`, best first.
struct NextWord: Equatable, Sendable {
    let text: String
    /// Personal evidence after the context supplied part of the score.
    let personal: Bool
    /// obadh-lm's own list offered it.
    let offeredByModel: Bool
    let score: Float
}

/// `obadh_session_score`: obadh-lm's view of one word after the committed text.
struct WordScore: Equatable, Sendable {
    let logProbability: Float
    /// In the model's vocabulary; otherwise the value is the unknown-word estimate.
    let known: Bool
    /// The safety list hides this word after the context.
    let hiddenAfterContext: Bool
}

/// `obadh_model_word_emoji`: the emoji for the words that end a text.
struct WordEmojiMatch: Equatable, Sendable {
    /// How many words the matched key covers: 0 when nothing matched, 1 for the
    /// last word alone, 2 or 3 for a phrase.
    var words = 0
    var emoji: [String] = []

    static let none = WordEmojiMatch()
}

/// `obadh_smiley`: whether a whole token, as typed, is a smiley, and whether a
/// longer smiley starts with it.
struct SmileyMatch: Equatable, Sendable {
    var exact = false
    var longer = false
    var emoji: String?

    /// Some smiley starts with these keys (a smiley is a prefix of itself).
    var isPrefix: Bool { exact || longer }

    static let none = SmileyMatch()
}

/// The learning events of `obadh_personal_learn` (engine design 5.1).
enum LearnEvent: UInt32, Sendable {
    /// The literal committed as typed.
    case typed = 0
    /// An automatic substitution (a gate correction, an exact loanword, a swiped word) kept.
    case automaticKept = 1
    /// A suggestion tapped: a correction, a next word, a committed word's alternative.
    case tapped = 2
    /// The literal tapped over an offered correction.
    case explicitKeep = 3
    /// Backspace undid an automatic substitution and restored the literal.
    case undo = 4
}

/// Little-endian decoding of the engine's packed records. Every read is
/// bounds-checked; a short or malformed record decodes as far as it is whole.
struct EngineRecordReader {
    private let bytes: [UInt8]
    private(set) var offset = 0

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
    }

    var remaining: Int { bytes.count - offset }

    mutating func u8() -> UInt8? {
        guard remaining >= 1 else { return nil }
        defer { offset += 1 }
        return bytes[offset]
    }

    mutating func u16() -> UInt16? {
        guard remaining >= 2 else { return nil }
        defer { offset += 2 }
        return UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
    }

    mutating func u32() -> UInt32? {
        guard remaining >= 4 else { return nil }
        defer { offset += 4 }
        var value: UInt32 = 0
        for index in 0..<4 { value |= UInt32(bytes[offset + index]) << (8 * index) }
        return value
    }

    mutating func u64() -> UInt64? {
        guard remaining >= 8 else { return nil }
        defer { offset += 8 }
        var value: UInt64 = 0
        for index in 0..<8 { value |= UInt64(bytes[offset + index]) << (8 * index) }
        return value
    }

    mutating func f32() -> Float? {
        u32().map(Float.init(bitPattern:))
    }

    mutating func utf8(count: Int) -> String? {
        guard count >= 0, remaining >= count else { return nil }
        defer { offset += count }
        return String(decoding: bytes[offset..<offset + count], as: UTF8.self)
    }

    /// `[u32 byte_len][utf8]`
    mutating func string() -> String? {
        guard let length = u32() else { return nil }
        return utf8(count: Int(length))
    }

    /// `[u8 byte_len][utf8]`
    mutating func shortString() -> String? {
        guard let length = u8() else { return nil }
        return utf8(count: Int(length))
    }
}

enum EngineRecords {
    /// `[u32 count]` then `[u32 len][utf8]` per entry.
    static func stringList(_ bytes: [UInt8]) -> [String] {
        var reader = EngineRecordReader(bytes)
        guard let count = reader.u32() else { return [] }
        var items: [String] = []
        for _ in 0..<count {
            guard let text = reader.string() else { break }
            items.append(text)
        }
        return items
    }

    /// The same list, packed for the engine (`obadh_session_score`).
    static func packStringList(_ items: [String]) -> [UInt8] {
        var bytes: [UInt8] = []
        func append(_ value: UInt32) {
            for index in 0..<4 { bytes.append(UInt8(truncatingIfNeeded: value >> (8 * index))) }
        }
        append(UInt32(items.count))
        for item in items {
            let utf8 = Array(item.utf8)
            append(UInt32(utf8.count))
            bytes.append(contentsOf: utf8)
        }
        return bytes
    }

    /// One `obadh_model_detailed` record: `[str text][u8 source][u16 edit_cost]
    /// [u16 roman_repair_cost][u64 frequency][u16 confidence]`.
    private static func correction(_ reader: inout EngineRecordReader) -> DetailedCorrection? {
        guard let text = reader.string(), let source = reader.u8(), let edit = reader.u16(),
              let repair = reader.u16(), let frequency = reader.u64(), let confidence = reader.u16()
        else { return nil }
        return DetailedCorrection(
            text: text, source: source, editCost: edit,
            romanRepairCost: repair == 0xFFFF ? nil : repair,
            frequency: frequency,
            confidence: confidence == 0xFFFF ? nil : confidence)
    }

    private static func corrections(_ reader: inout EngineRecordReader) -> [DetailedCorrection] {
        guard let count = reader.u32() else { return [] }
        var items: [DetailedCorrection] = []
        for _ in 0..<count {
            guard let item = correction(&reader) else { break }
            items.append(item)
        }
        return items
    }

    /// `obadh_model_detailed`: `[u32 count]` then the records above.
    static func detailedCorrections(_ bytes: [UInt8]) -> [DetailedCorrection] {
        var reader = EngineRecordReader(bytes)
        return corrections(&reader)
    }

    /// `obadh_session_rank`: `[u32 count][u32 flags][f32 none]`, then per item
    /// `[str text][u8 item_flags][u32 generator_index][u8 source][u16 edit_cost]
    /// [u16 roman_repair_cost][u64 frequency][u16 confidence][f32 probability]`,
    /// then with the gate mode the generator's list in the detailed layout.
    static func rank(_ bytes: [UInt8], gate: Bool) -> RankedCandidates {
        var reader = EngineRecordReader(bytes)
        var result = RankedCandidates()
        guard let count = reader.u32(), let flags = reader.u32(), let none = reader.f32() else { return result }
        let probabilities = flags & 1 != 0
        result.rankerBoundElsewhere = flags & 2 != 0
        result.noRanker = flags & 4 != 0
        result.noLanguageModel = flags & 8 != 0
        result.none = probabilities ? none : nil
        for _ in 0..<count {
            guard let text = reader.string(), let itemFlags = reader.u8(), let index = reader.u32(),
                  reader.u8() != nil, reader.u16() != nil, reader.u16() != nil, reader.u64() != nil,
                  reader.u16() != nil, let probability = reader.f32()
            else { return result }
            result.items.append(.init(
                text: text,
                isLiteral: itemFlags & 1 != 0,
                isProposed: itemFlags & 2 != 0,
                generatorIndex: index == 0xFFFF_FFFF ? nil : index,
                probability: probabilities ? probability : nil))
        }
        if gate { result.gate = corrections(&reader) }
        return result
    }

    /// `obadh_session_suggest`: `[u32 count]` then `[str text][u8 flags][f32 score]`.
    static func nextWords(_ bytes: [UInt8]) -> [NextWord] {
        var reader = EngineRecordReader(bytes)
        guard let count = reader.u32() else { return [] }
        var items: [NextWord] = []
        for _ in 0..<count {
            guard let text = reader.string(), let flags = reader.u8(), let score = reader.f32() else { break }
            items.append(NextWord(text: text, personal: flags & 1 != 0, offeredByModel: flags & 2 != 0, score: score))
        }
        return items
    }

    /// `obadh_session_score`: `[u32 count]` then `[f32 log_probability][u8 flags]`.
    static func scores(_ bytes: [UInt8]) -> [WordScore] {
        var reader = EngineRecordReader(bytes)
        guard let count = reader.u32() else { return [] }
        var items: [WordScore] = []
        for _ in 0..<count {
            guard let value = reader.f32(), let flags = reader.u8() else { break }
            items.append(WordScore(logProbability: value, known: flags & 1 != 0, hiddenAfterContext: flags & 2 != 0))
        }
        return items
    }

    /// `obadh_model_word_emoji`: `[u8 words][u8 count]` then `[u8 len][utf8]` per emoji.
    static func wordEmoji(_ bytes: [UInt8]) -> WordEmojiMatch {
        var reader = EngineRecordReader(bytes)
        guard let words = reader.u8(), let count = reader.u8() else { return .none }
        var emoji: [String] = []
        for _ in 0..<count {
            guard let item = reader.shortString() else { break }
            if !item.isEmpty { emoji.append(item) }
        }
        return emoji.isEmpty ? .none : WordEmojiMatch(words: Int(words), emoji: emoji)
    }

    /// `obadh_smiley`: `[u8 flags][u8 len]` then the emoji when exact.
    static func smiley(_ bytes: [UInt8]) -> SmileyMatch {
        var reader = EngineRecordReader(bytes)
        guard let flags = reader.u8() else { return .none }
        let exact = flags & 1 != 0
        let emoji = reader.shortString()
        return SmileyMatch(exact: exact, longer: flags & 2 != 0,
                           emoji: exact ? emoji.flatMap { $0.isEmpty ? nil : $0 } : nil)
    }
}

/// A learn receipt that arrives on the engine queue after the main thread has
/// moved on. Written and read only on that queue; equal only to itself.
final class LearnReceipt: Equatable, @unchecked Sendable {
    var value: UInt64 = 0

    static func == (lhs: LearnReceipt, rhs: LearnReceipt) -> Bool { lhs === rhs }
}
