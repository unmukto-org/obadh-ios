import Foundation

struct KeyboardSuggestion: Equatable {
    let text: String
    let source: Source

    enum Source: Equatable {
        case deterministic
        case autocorrect
        case autosuggest
    }
}

/// The word being typed: its keys, the literal the field shows, the bar's
/// entries, and what a commit inserts. The engine answers; the composition
/// policy (smileys, literal mode, the single-quote preview, exact loanwords,
/// the auto-insert gate, deletion units) is the app's.
final class KeyboardComposer {
    private let engine: CompositionEngine
    /// How many candidates to keep for the strip. Settable because it is a property
    /// of the layout, not of the engine: an iPad shows more of them than an iPhone,
    /// and rotating between layout families changes it.
    var compositionSuggestionLimit: Int
    private(set) var romanBuffer = ""
    private var compositionSuggestions: [KeyboardSuggestion] = []
    /// The word emoji for the open word, kept apart from the text candidates so
    /// the top two always survive.
    private(set) var emojiMatch = WordEmojiMatch.none
    /// Bumped on every buffer change so stale async answers (fetched off the
    /// main thread) can be discarded when they arrive out of order.
    private(set) var generation = 0
    /// Ordinary opt-in correction; exact loanwords have a separate default below.
    private(set) var autocorrectTarget: String?
    private(set) var exactLoanwordTarget: String?
    private var correctionsResolved = false
    private var literalInput = false
    private var allowsSmileys = false
    private var singleQuotePreview: String?
    /// The text on either side of the open word, read when it began. Nil when
    /// the field does not offer word emoji.
    private var wordContext: (before: String, after: String)?
    /// The smiley answer for the current keys, cached per buffer.
    private var smileyCache: (keys: String, match: SmileyMatch)?

    /// What ends a recognised smiley as typed and joins it as trailing text.
    static let smileyEnders: Set<String> = [".", ",", "!", "?", "\u{0964}", " ", "\n", "\t"]

    init(engine: CompositionEngine, compositionSuggestionLimit: Int = 3) {
        self.engine = engine
        self.compositionSuggestionLimit = compositionSuggestionLimit
    }

    /// The controller grants smileys only at a visible token boundary in a field
    /// that takes them. Keep this separate from statistical spelling correction.
    /// `wordContext` is the text before and after the word as it begins, for
    /// word emoji; nil turns them off for this word.
    func beginInput(
        literal: Bool,
        allowsSmileys: Bool,
        singleQuotePreview: String? = nil,
        wordContext: (before: String, after: String)? = nil
    ) {
        guard !hasActiveInput else { return }
        literalInput = literal
        self.allowsSmileys = allowsSmileys
        self.singleQuotePreview = singleQuotePreview
        self.wordContext = wordContext
    }

    // MARK: - Smileys

    private func smileyMatch(_ keys: String) -> SmileyMatch {
        if let smileyCache, smileyCache.keys == keys { return smileyCache.match }
        let match = engine.smiley(keys)
        smileyCache = (keys, match)
        return match
    }

    /// Whether `keys` continues (or starts) a smiley. A Bangla digit never
    /// starts one: on its own it is a numeral. It may finish one (`<৩`).
    func canAppendSmiley(_ keys: String) -> Bool {
        guard allowsSmileys else { return false }
        if !hasActiveInput, keys.unicodeScalars.contains(where: Self.isBanglaDigit) { return false }
        return engine.smiley(romanBuffer + keys).isPrefix
    }

    /// A lone x/o/T/B remains normal phonetic input until the smiley's syntax is
    /// established. This preserves words and colon-based bisarga spelling.
    var isSmileyInput: Bool {
        guard allowsSmileys, hasActiveInput else { return false }
        let match = smileyMatch(romanBuffer)
        guard match.isPrefix else { return false }
        return romanBuffer.contains { !$0.isLetter && !$0.isNumber } || match.emoji != nil
    }

    /// The emoji of a recognised smiley, offered in the bar; the text stays as typed.
    var smileyEmoji: String? {
        guard allowsSmileys, hasActiveInput else { return nil }
        return smileyMatch(romanBuffer).emoji
    }

    var isLiteralInput: Bool { literalInput }

    var hasActiveInput: Bool {
        !romanBuffer.isEmpty
    }

    /// How many generator records the caller asks for (one more than the
    /// strip, so the literal never crowds out a correction).
    var autocorrectFetchLimit: Int {
        compositionSuggestionLimit + 1
    }

    var preview: String {
        compositionSuggestions.first?.text ?? ""
    }

    var activeSuggestions: [KeyboardSuggestion] {
        if let emoji = smileyEmoji {
            return [KeyboardSuggestion(text: emoji, source: .autocorrect),
                    KeyboardSuggestion(text: preview, source: .deterministic)]
        }
        guard let exactLoanwordTarget else { return compositionSuggestions }
        return Self.mergeSuggestions(
            primary: [KeyboardSuggestion(text: exactLoanwordTarget, source: .autocorrect)]
                + Array(compositionSuggestions.prefix(1)),
            fallback: compositionSuggestions,
            limit: max(2, compositionSuggestionLimit)
        )
    }

    /// A smiley and an exact loanword always offer the literal in quotes, and so
    /// does a literal that is not a lexicon word.
    func quotedLiteral(isOutOfVocabulary: Bool) -> String? {
        smileyEmoji != nil || exactLoanwordTarget != nil || isOutOfVocabulary ? preview : nil
    }

    /// What committing right now (space, return, punctuation) inserts: the
    /// auto-insert correction when one is active, otherwise the literal.
    var commitText: String {
        exactLoanwordTarget ?? autocorrectTarget ?? preview
    }

    /// Exact English loanwords are default transliterations regardless of the
    /// correction toggle, learned-word protection, edit cost or frequency ratio.
    /// The engine owns case folding and ranking; fuzzy matches are excluded.
    /// All other corrections keep the opt-in AutoInsertGate policy, read from
    /// the generator's own order (`gate`), whatever order the bar shows.
    ///
    /// What a commit may insert follows two rules (docs/autocorrect.md):
    /// - Once the bar shows the engine's answer for the open word, a target
    ///   the bar does not show is never applied: not the exact loanword, not
    ///   the gate's correction, not a correction the open word's emoji push
    ///   out of the last slot.
    /// - A commit that arrives before any answer (`commitActiveInput`) finds
    ///   nothing shown for the word. It applies an exact loanword only, so the
    ///   word does not depend on typing speed (shared typing case
    ///   loanword-before-answer).
    func resolveAutocorrectTarget(
        autoInsertEnabled: Bool,
        baselineFrequency: UInt64,
        gate: [DetailedCorrection],
        literalProtected: Bool,
        topProtected: Bool
    ) {
        autocorrectTarget = nil
        exactLoanwordTarget = nil
        correctionsResolved = true
        guard hasActiveInput, !isSmileyInput, !literalInput else { return }
        guard let shown = compositionSuggestions.first, shown.source == .deterministic else { return }
        if let loanword = gate.first(where: {
            $0.source == DetailedCorrection.Source.englishLoanwordExact
                && $0.romanRepairCost == 0 && !$0.text.isEmpty
        }) {
            if loanword.text != shown.text {
                exactLoanwordTarget = loanword.text
                if !isShown(loanword.text) { exactLoanwordTarget = nil }
            }
            return
        }
        guard autoInsertEnabled else { return }
        guard AutoInsertGate.allowsCorrection(ofTyped: romanBuffer) else { return }
        guard !literalProtected else { return }
        guard let top = gate.first(where: { $0.text != shown.text }) else { return }
        guard AutoInsertGate.shouldAutoInsert(
            baselineFrequency: baselineFrequency,
            correction: top,
            isProtected: topProtected
        ) else { return }
        guard isShown(top.text) else { return }
        autocorrectTarget = top.text
    }

    /// Whether the bar shows `text` among its text candidates: its slots, less
    /// the last when the open word's emoji take it (SuggestionBarView's rule).
    private func isShown(_ text: String) -> Bool {
        let textSlots = max(1, compositionSuggestionLimit - (activeEmojis.isEmpty ? 0 : 1))
        return activeSuggestions.prefix(textSlots).contains { $0.text == text }
    }

    /// Up to 3 emoji for the open word (best first), rendered by the bar in its
    /// trailing region.
    var activeEmojis: [String] {
        Array(emojiMatch.emoji.prefix(3))
    }

    static func mergeSuggestions(
        primary: [KeyboardSuggestion],
        fallback: [KeyboardSuggestion],
        limit: Int
    ) -> [KeyboardSuggestion] {
        guard limit > 0 else { return [] }

        var merged: [KeyboardSuggestion] = []
        merged.reserveCapacity(limit)
        var seen = Set<String>()

        for suggestion in primary + fallback {
            guard !suggestion.text.isEmpty, seen.insert(suggestion.text).inserted else {
                continue
            }
            merged.append(suggestion)
            if merged.count == limit {
                break
            }
        }

        return merged
    }

    func append(_ keys: String) {
        // The keys as typed: the engine prepares them (the khanda-ta escape).
        romanBuffer.append(keys)
        refreshDeterministic()
    }

    func deleteBackward() -> Bool {
        guard hasActiveInput else { return false }
        var removeCount = 1
        let trailingQs = romanBuffer.reversed().prefix { $0 == "q" }.count
        if trailingQs > 0, trailingQs.isMultiple(of: 2) {
            // qq is one chandrabindu input unit. An odd trailing q is instead
            // the unpaired fallback letter: qqq → qq, but qqqq → qq.
            // This also applies after t: both tq and tqq delete back to t.
            removeCount = 2
        }
        romanBuffer.removeLast(removeCount)
        refreshDeterministic()
        return true
    }

    /// Ends the open word and returns what it commits. A smiley and a
    /// literal-mode token commit as typed.
    func commitActiveInput(allowCorrections: Bool = true) -> String? {
        guard hasActiveInput else { return nil }
        // A rapid delimiter can beat the asynchronous ranking. Resolve once at
        // that boundary so exact loanwords do not depend on typing speed. This
        // never puts a correction query on each letter's preview path.
        if commitResolvesCorrections(allowCorrections: allowCorrections) {
            resolveAutocorrectTarget(
                autoInsertEnabled: false,
                baselineFrequency: 0,
                gate: engine.detailed(keys: romanBuffer, limit: autocorrectFetchLimit),
                literalProtected: false,
                topProtected: false
            )
        }
        let committed = committedText(allowCorrections: allowCorrections)
        reset()
        return committed
    }

    /// What `commitActiveInput(allowCorrections:)` returns if it runs before
    /// the next key, when that is settled already: nil when no word is open,
    /// or when the commit would first ask the engine for the word's
    /// correction (its ranking has not arrived).
    func settledCommit(allowCorrections: Bool = true) -> String? {
        guard hasActiveInput, !commitResolvesCorrections(allowCorrections: allowCorrections) else { return nil }
        return committedText(allowCorrections: allowCorrections)
    }

    private func commitResolvesCorrections(allowCorrections: Bool) -> Bool {
        allowCorrections && !correctionsResolved && !isSmileyInput && !literalInput
            && PreeditBound.contains(romanBuffer)
    }

    private func committedText(allowCorrections: Bool) -> String {
        isSmileyInput || literalInput || !allowCorrections ? preview : commitText
    }

    func clear() {
        reset()
    }

    private func reset() {
        romanBuffer.removeAll(keepingCapacity: true)
        compositionSuggestions.removeAll(keepingCapacity: true)
        emojiMatch = .none
        autocorrectTarget = nil
        exactLoanwordTarget = nil
        correctionsResolved = false
        smileyCache = nil
        generation &+= 1
    }

    /// Fast, synchronous: the literal for the field, and the open word's emoji.
    /// Ranked candidates are merged in later (`mergeRankedCandidates`), keeping
    /// them off the keystroke path.
    private func refreshDeterministic() {
        generation &+= 1
        // The buffer changed; any correction was for the old text. It's re-resolved
        // once fresh candidates merge.
        autocorrectTarget = nil
        exactLoanwordTarget = nil
        correctionsResolved = false
        guard hasActiveInput else {
            compositionSuggestions.removeAll(keepingCapacity: true)
            emojiMatch = .none
            return
        }

        let smiley = isSmileyInput
        let literal: String
        if allowsSmileys, romanBuffer == "'", let singleQuotePreview {
            literal = singleQuotePreview
        } else {
            literal = literalInput || smiley ? romanBuffer : engine.literal(forKeys: romanBuffer)
        }
        if literal.isEmpty {
            compositionSuggestions.removeAll(keepingCapacity: true)
            emojiMatch = .none
        } else {
            compositionSuggestions = [KeyboardSuggestion(text: literal, source: .deterministic)]
            emojiMatch = smiley || literalInput ? .none : wordEmoji(for: literal)
        }
    }

    /// Word emoji only for a whole word: nothing word-like is attached to it
    /// on either side.
    private func wordEmoji(for literal: String) -> WordEmojiMatch {
        guard let wordContext else { return .none }
        if let last = wordContext.before.unicodeScalars.last, Self.isWordScalar(last) { return .none }
        if let next = wordContext.after.unicodeScalars.first, Self.isWordScalar(next) { return .none }
        return engine.wordEmoji(endingWith: wordContext.before + literal)
    }

    /// Merges the asynchronously ranked candidates behind the literal, in the
    /// order given (the learned order). Ignored if the buffer changed since the
    /// query was made (generation mismatch).
    func mergeRankedCandidates(_ candidates: [String], generation: Int) {
        guard generation == self.generation, hasActiveInput, !isSmileyInput, !literalInput else { return }

        var merged: [KeyboardSuggestion] = []
        merged.reserveCapacity(compositionSuggestionLimit)
        var seen = Set<String>()

        if let literal = compositionSuggestions.first, literal.source == .deterministic {
            merged.append(literal)
            seen.insert(literal.text)
        }
        for text in candidates {
            guard !text.isEmpty, seen.insert(text).inserted else { continue }
            merged.append(KeyboardSuggestion(text: text, source: .autocorrect))
            if merged.count == compositionSuggestionLimit {
                break
            }
        }

        if !merged.isEmpty {
            compositionSuggestions = merged
        }
    }

    // MARK: - Characters

    static func isBanglaDigit(_ scalar: Unicode.Scalar) -> Bool {
        ("\u{09E6}"..."\u{09EF}").contains(scalar)
    }

    /// A letter, digit or mark, or a joiner: part of a word. Variation
    /// selectors and the keycap mark belong to emoji, not words.
    static func isWordScalar(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0xFE00...0xFE0F, 0x20E3, 0xE0100...0xE01EF: return false
        case 0x200C, 0x200D: return true
        default: break
        }
        let properties = scalar.properties
        if properties.isAlphabetic || properties.numericType != nil { return true }
        switch properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: return true
        default: return false
        }
    }
}
