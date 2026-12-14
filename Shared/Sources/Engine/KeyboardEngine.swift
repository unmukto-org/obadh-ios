import Foundation

/// What the composer asks of the engine for the word being typed. Every call
/// is cheap enough for the keystroke path and safe from any thread, so the
/// composer stays synchronous and testable with a fake.
protocol CompositionEngine: AnyObject, Sendable {
    /// The literal for the keys as typed (`obadh_transliterate_keys`): the
    /// same text `rank` returns as its literal. Needs no model. Any length:
    /// past `PreeditBound` the same text comes from `obadh_transliterate`.
    func literal(forKeys keys: String) -> String
    /// Whether the whole token, as typed, is a smiley or begins one
    /// (`obadh_smiley`, a Bangla digit matching the ASCII digit). Needs no model.
    func smiley(_ keys: String) -> SmileyMatch
    /// The generator's corrections in its own order (`obadh_model_detailed`).
    func detailed(keys: String, limit: Int) -> [DetailedCorrection]
    /// The emoji for the words that end `text`, the text before the caret
    /// (`obadh_model_word_emoji`).
    func wordEmoji(endingWith text: String) -> WordEmojiMatch
}

/// The keyboard's whole view of the engine (C ABI 4).
///
/// The model calls (`detailed`, `alternatives`, `frequency`, `wordEmoji`) are
/// safe from any thread. The session and personal calls (`rank`, `nextWords`,
/// `score`, `sync`, `learn`, `unlearn`, `isProtected`, and the personal
/// store's persistence) run on the keyboard's engine queue, one at a time.
/// `committed` is always the text before the word or caret; the engine reads
/// its last 4096 bytes.
protocol KeyboardEngine: CompositionEngine {
    /// Opens the model files once (on the engine queue); later calls return
    /// what the first loaded.
    @discardableResult
    func openModel(in bundle: Bundle) -> ModelParts
    /// What the open loaded; all false before it, or without a lexicon.
    var parts: ModelParts { get }
    /// Deterministic transliteration of free text, escapes as given
    /// (`obadh_transliterate`): search queries.
    func transliterate(_ text: String) -> String
    /// The candidates for the open word in the learned order, with the
    /// generator's own list (at `gateLimit`) for the auto-insert gate.
    func rank(committed: String, keys: String, gateLimit: Int) -> RankedCandidates
    /// Next words after `committed`, best first.
    func nextWords(committed: String, limit: Int) -> [NextWord]
    /// obadh-lm's view of each word after `committed`; empty without the model.
    func score(committed: String, words: [String]) -> [WordScore]
    /// Brings the session's model state up to `committed`, so the next query
    /// after a cursor move or an edit starts warm.
    func sync(committed: String)
    /// Does the work of a `score` after `committed` that does not depend on
    /// the words asked: the model's step and every band's normaliser (see
    /// `LanguageModelBands`). The session keeps them with the context, so a
    /// `score` after the same text soon after, about any words, does only its
    /// own words' share. Answers are the same either way.
    func prepareContext(committed: String)
    /// Other spellings of a committed Bangla word.
    func alternatives(for word: String, limit: Int) -> [String]
    /// Lexicon frequency of `word`; 0 when it is not a lexicon word.
    func frequency(of word: String) -> UInt64
    /// Learns one event; returns its receipt, or 0 when nothing was learned.
    func learn(committed: String, word: String, event: LearnEvent) -> UInt64
    func unlearn(_ receipt: UInt64)
    func isProtected(_ word: String) -> Bool
}

extension KeyboardEngine {
    func prepareContext(committed: String) {}
}

/// What `obadh_model_open` loaded (its `parts` bits). Every part but the
/// lexicon is optional: without obadh-lm there are no next words, without the
/// ranker the bar keeps the generator's order, without the word emoji file no
/// word emoji (engine invariant I4).
struct ModelParts: Equatable, Sendable {
    var lexicon = false
    var loanwords = false
    var transliteration = false
    var languageModel = false
    var ranker = false
    var wordEmoji = false
    /// The ranker's outcome code: 0 loaded, 17 not supplied, 8 unreadable,
    /// 9 invalid, 10 bound to other files.
    var rankerOutcome: UInt32 = 17

    init() {}

    init(bits: UInt32) {
        lexicon = true
        loanwords = bits & 1 != 0
        transliteration = bits & 2 != 0
        languageModel = bits & 4 != 0
        ranker = bits & 8 != 0
        wordEmoji = bits & 16 != 0
        rankerOutcome = (bits >> 8) & 0xFF
    }
}

/// The engine's bound on the keys of one word (`MAX_PREEDIT_SCALARS` and
/// `MAX_PREEDIT_BYTES` in its api.rs). Past it the keyed calls
/// (`obadh_transliterate_keys`, `obadh_model_detailed`, `obadh_session_rank`)
/// answer status 5 and nothing, so a longer word keeps its literal and gets
/// no ranking or correction.
enum PreeditBound {
    static let scalars = 64
    static let bytes = 256
    /// Status 5, input too long.
    static let tooLongStatus: UInt32 = 5

    static func contains(_ keys: String) -> Bool {
        keys.utf8.count <= bytes && keys.unicodeScalars.count <= scalars
    }

    /// The keys as `obadh_transliterate_keys` hands them to the
    /// transliterator: a single `q` after `t` or `T` is the khanda-ta escape
    /// (the engine's `engine_keys`), so `utqpol` reads `ut``pol`. The
    /// unbounded path applies it the same way, so a word past the bound gets
    /// the literal it would get within it.
    static func escaped(_ keys: String) -> String {
        let bytes = Array(keys.utf8)
        func hit(_ index: Int) -> Bool {
            (bytes[index] == UInt8(ascii: "t") || bytes[index] == UInt8(ascii: "T"))
                && index + 1 < bytes.count && bytes[index + 1] == UInt8(ascii: "q")
                && !(index + 2 < bytes.count && bytes[index + 2] == UInt8(ascii: "q"))
        }
        guard bytes.indices.contains(where: hit) else { return keys }
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count + 2)
        var index = 0
        while index < bytes.count {
            if hit(index) {
                out.append(bytes[index])
                out.append(contentsOf: [UInt8(ascii: "`"), UInt8(ascii: "`")])
                index += 2
            } else {
                out.append(bytes[index])
                index += 1
            }
        }
        return String(decoding: out, as: UTF8.self)
    }
}
