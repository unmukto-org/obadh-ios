import Foundation
import XCTest
@testable import ObadhKeyboardCore

/// A composition engine answering from fixed tables, recording what it was asked.
final class FixtureCompositionEngine: CompositionEngine, @unchecked Sendable {
    var literals: [String: String]
    var smileys: [String: SmileyMatch]
    var detailedAnswers: [String: [DetailedCorrection]]
    var emoji: [String: WordEmojiMatch]
    private(set) var literalQueries: [String] = []
    private(set) var detailedQueries = 0
    private(set) var emojiQueries: [String] = []

    init(
        literals: [String: String] = [:],
        smileys: [String: SmileyMatch] = [:],
        detailed: [String: [DetailedCorrection]] = [:],
        emoji: [String: WordEmojiMatch] = [:]
    ) {
        self.literals = literals
        self.smileys = smileys
        self.detailedAnswers = detailed
        self.emoji = emoji
    }

    func literal(forKeys keys: String) -> String {
        literalQueries.append(keys)
        return literals[keys] ?? ""
    }

    func smiley(_ keys: String) -> SmileyMatch { smileys[keys] ?? .none }

    func detailed(keys: String, limit: Int) -> [DetailedCorrection] {
        detailedQueries += 1
        return Array((detailedAnswers[keys] ?? []).prefix(limit))
    }

    func wordEmoji(endingWith text: String) -> WordEmojiMatch {
        emojiQueries.append(text)
        return emoji[text] ?? .none
    }

    /// The smiley table for `:)`, `:-)` and `<3`, as `obadh_smiley` answers in
    /// mode 1 (a Bangla digit matches the ASCII digit in its place).
    static func smileyTable() -> [String: SmileyMatch] {
        [
            ":": SmileyMatch(exact: false, longer: true),
            ":-": SmileyMatch(exact: false, longer: true),
            ":)": SmileyMatch(exact: true, longer: false, emoji: "😃"),
            ":-)": SmileyMatch(exact: true, longer: false, emoji: "😃"),
            "<": SmileyMatch(exact: false, longer: true),
            "<3": SmileyMatch(exact: true, longer: false, emoji: "❤️"),
            "<৩": SmileyMatch(exact: true, longer: false, emoji: "❤️"),
        ]
    }
}

@MainActor
final class KeyboardComposerTests: XCTestCase {
    private func type(_ keys: String, into composer: KeyboardComposer) {
        for key in keys { composer.append(String(key)) }
    }

    // MARK: Smileys (emoji decisions A and B)

    func testASmileyStaysAsTypedWithItsEmojiOffered() {
        let composer = KeyboardComposer(engine: FixtureCompositionEngine(smileys: FixtureCompositionEngine.smileyTable()))
        for smiley in [":)", ":-)"] {
            composer.beginInput(literal: false, allowsSmileys: true)
            for key in smiley {
                XCTAssertTrue(composer.canAppendSmiley(String(key)), smiley)
                composer.append(String(key))
            }
            XCTAssertTrue(composer.isSmileyInput)
            XCTAssertEqual(composer.preview, smiley)
            XCTAssertEqual(composer.activeSuggestions.map(\.text), ["😃", smiley])
            XCTAssertEqual(composer.activeSuggestions.last?.source, .deterministic)
            XCTAssertEqual(composer.quotedLiteral(isOutOfVocabulary: false), smiley)
            XCTAssertEqual(composer.commitActiveInput(), smiley, "A smiley commits as typed")
        }
    }

    func testABanglaDigitFinishesButNeverStartsASmileyAndStaysAsTyped() {
        let composer = KeyboardComposer(engine: FixtureCompositionEngine(smileys: FixtureCompositionEngine.smileyTable()))
        composer.beginInput(literal: false, allowsSmileys: true)
        XCTAssertFalse(composer.canAppendSmiley("৩"), "A Bangla digit alone is a numeral")
        composer.append("<")
        XCTAssertTrue(composer.canAppendSmiley("৩"))
        composer.append("৩")
        XCTAssertEqual(composer.romanBuffer, "<৩")
        XCTAssertEqual(composer.preview, "<৩")
        XCTAssertEqual(composer.activeSuggestions.map(\.text), ["❤️", "<৩"])
        XCTAssertEqual(composer.commitActiveInput(), "<৩", "No ASCII digit the user did not type")
    }

    func testIncompleteSmileysOfferNothingAndSmileysNeedPermission() {
        let engine = FixtureCompositionEngine(smileys: FixtureCompositionEngine.smileyTable())
        let composer = KeyboardComposer(engine: engine)
        composer.beginInput(literal: true, allowsSmileys: true)
        composer.append(":")
        XCTAssertNil(composer.smileyEmoji)
        XCTAssertEqual(composer.commitActiveInput(), ":")
        composer.beginInput(literal: false, allowsSmileys: false)
        XCTAssertFalse(composer.canAppendSmiley(":"))
    }

    // MARK: The literal and ranked candidates

    func testActiveInputRendersAsTextAndCommitsOnce() {
        let composer = KeyboardComposer(engine: FixtureCompositionEngine(literals: ["k": "ক", "ka": "কা", "kan": "কান"]))
        let document = FakeCompositionDocument()
        let compositionController = TextCompositionController()

        for key in "kan" {
            composer.append(String(key))
            compositionController.setComposition(composer.preview, in: document)
        }

        XCTAssertEqual(document.text, "কান")
        // Each keystroke appends only the changed suffix: the word is ordinary text.
        XCTAssertEqual(document.operations, [.insertText("ক"), .insertText("া"), .insertText("ন")])

        let committed = composer.commitActiveInput()
        XCTAssertEqual(committed, "কান")
        compositionController.commit(finalText: committed ?? "", trailingText: " ", in: document)
        XCTAssertEqual(document.text, "কান ")
        XCTAssertEqual(document.operations.last, .insertText(" "))
    }

    func testTheKeysReachTheEngineAsTyped() {
        // The engine owns the khanda-ta escape: tq is sent as tq.
        let engine = FixtureCompositionEngine(literals: ["t": "ত", "tq": "ৎ", "tqq": "তঁ"])
        let composer = KeyboardComposer(engine: engine)
        type("tq", into: composer)
        XCTAssertEqual(engine.literalQueries, ["t", "tq"])
        XCTAssertEqual(composer.preview, "ৎ")
        XCTAssertEqual(composer.romanBuffer, "tq")
    }

    func testRankedCandidatesFollowTheLiteralInTheOrderGiven() {
        let composer = KeyboardComposer(engine: FixtureCompositionEngine(literals: ["madar": "মাদার"]))
        type("madar", into: composer)
        XCTAssertEqual(composer.activeSuggestions.map(\.text), ["মাদার"], "Before the ranking arrives")
        composer.mergeRankedCandidates(["থাকার", "তাদের", "মাদার", "খাবার"], generation: composer.generation)
        XCTAssertEqual(composer.activeSuggestions.map(\.text), ["মাদার", "থাকার", "তাদের"])
        XCTAssertEqual(composer.activeSuggestions.first?.source, .deterministic)
        XCTAssertEqual(composer.commitActiveInput(), "মাদার")
    }

    func testStaleRankedCandidatesAreIgnored() {
        let composer = KeyboardComposer(engine: FixtureCompositionEngine(literals: ["k": "ক", "ka": "কা"]))
        composer.append("k")
        let staleGeneration = composer.generation
        composer.append("a")
        composer.mergeRankedCandidates(["ক্যাব"], generation: staleGeneration)
        XCTAssertEqual(composer.activeSuggestions.map(\.text), ["কা"])
    }

    func testDoubleQPreservesRawInputButDeletesAsOneUnit() {
        let composer = KeyboardComposer(engine: FixtureCompositionEngine())
        type("qq", into: composer)
        XCTAssertTrue(composer.deleteBackward())
        XCTAssertEqual(composer.romanBuffer, "")
        composer.clear()
        type("aqq", into: composer)
        XCTAssertEqual(composer.romanBuffer, "aqq")
        composer.clear()
        composer.append("q")
        XCTAssertEqual(composer.romanBuffer, "q", "a single q must be untouched")
    }

    func testTqAndTqqDeleteTheirWholeModifier() {
        for typed in ["tq", "tqq"] {
            let composer = KeyboardComposer(engine: FixtureCompositionEngine(literals: ["t": "ত", "tq": "ৎ", "tqq": "তঁ"]))
            type(typed, into: composer)
            XCTAssertTrue(composer.deleteBackward())
            XCTAssertEqual(composer.romanBuffer, "t", typed)
            XCTAssertEqual(composer.preview, "ত", typed)
        }
    }

    /// A colon typed mid-word stays in the keys and reaches the engine, so
    /// bisarga renders: `du` `:` `kho` is দুঃখ.
    func testColonJoinsTheCompositionSoBisargaRenders() {
        let composer = KeyboardComposer(engine: FixtureCompositionEngine(
            literals: ["d": "দ", "du": "দু", "du:": "দুঃ", "du:k": "দুঃক", "du:kh": "দুঃখ", "du:kho": "দুঃখ"]))
        type("du:kho", into: composer)
        XCTAssertEqual(composer.romanBuffer, "du:kho")
        XCTAssertEqual(composer.preview, "দুঃখ")
    }

    func testMergeSuggestionsKeepsOrderAndDropsDuplicates() {
        let primary = [KeyboardSuggestion(text: "আমি", source: .autosuggest), KeyboardSuggestion(text: "আমার", source: .autosuggest)]
        let fallback = [KeyboardSuggestion(text: "আমার", source: .autosuggest), KeyboardSuggestion(text: "সে", source: .autosuggest),
                        KeyboardSuggestion(text: "তুমি", source: .autosuggest)]
        XCTAssertEqual(KeyboardComposer.mergeSuggestions(primary: primary, fallback: fallback, limit: 3).map(\.text),
                       ["আমি", "আমার", "সে"])
    }

    // MARK: Word emoji

    private func emojiComposer(_ engine: FixtureCompositionEngine, before: String = "", after: String = "") -> KeyboardComposer {
        let composer = KeyboardComposer(engine: engine)
        composer.beginInput(literal: false, allowsSmileys: false, wordContext: (before, after))
        return composer
    }

    func testWordEmojiAreAskedForTheTextBeforeTheCaretAndKeptApartFromText() {
        let engine = FixtureCompositionEngine(
            literals: ["j": "জ", "jo": "জো", "jon": "জন", "jonm": "জন্ম", "jonmo": "জন্ম", "jonmod": "জন্মদ",
                       "jonmodi": "জন্মদি", "jonmodin": "জন্মদিন"],
            emoji: ["শুভ জন্মদিন": WordEmojiMatch(words: 2, emoji: ["🎂", "🎉", "🥳", "🎈"])])
        let composer = emojiComposer(engine, before: "শুভ ")
        type("jonmodin", into: composer)
        XCTAssertEqual(engine.emojiQueries.last, "শুভ জন্মদিন")
        XCTAssertEqual(composer.emojiMatch.words, 2)
        XCTAssertEqual(composer.activeEmojis, ["🎂", "🎉", "🥳"], "At most three")
        XCTAssertFalse(composer.activeSuggestions.contains { $0.text == "🎂" })
    }

    func testWordEmojiOnlyForAWholeWord() {
        let engine = FixtureCompositionEngine(literals: ["b": "ব"], emoji: ["ব": WordEmojiMatch(words: 1, emoji: ["🅱️"])])
        XCTAssertEqual(emojiComposer(engine, before: "").activeEmojisAfter("b"), ["🅱️"])
        XCTAssertEqual(emojiComposer(engine, before: "কিছু ").activeEmojisAfter("b"), [], "No match for কিছু ব")
        XCTAssertEqual(emojiComposer(engine, before: "আ").activeEmojisAfter("b"), [], "Attached before")
        XCTAssertEqual(emojiComposer(engine, after: "ল").activeEmojisAfter("b"), [], "Attached after")
        let none = KeyboardComposer(engine: engine)
        none.beginInput(literal: false, allowsSmileys: false, wordContext: nil)
        XCTAssertEqual(none.activeEmojisAfter("b"), [], "A field without word emoji")
    }

    func testNoWordEmojiForSmileysOrLiteralTokens() {
        let engine = FixtureCompositionEngine(smileys: FixtureCompositionEngine.smileyTable(),
                                              emoji: [":)": WordEmojiMatch(words: 1, emoji: ["🙂"])])
        let composer = KeyboardComposer(engine: engine)
        composer.beginInput(literal: false, allowsSmileys: true, wordContext: ("", ""))
        type(":)", into: composer)
        XCTAssertTrue(composer.activeEmojis.isEmpty)
        XCTAssertTrue(engine.emojiQueries.isEmpty)
    }

    func testCommittingEndsTheWordsEmoji() {
        let engine = FixtureCompositionEngine(literals: ["b": "ব"], emoji: ["ব": WordEmojiMatch(words: 1, emoji: ["🅱️"])])
        let composer = emojiComposer(engine)
        composer.append("b")
        XCTAssertEqual(composer.activeEmojis, ["🅱️"])
        _ = composer.commitActiveInput()
        XCTAssertTrue(composer.activeEmojis.isEmpty)
        XCTAssertEqual(composer.emojiMatch, .none)
    }

    func testWordScalarsAreLettersDigitsMarksAndJoiners() {
        for scalar: Unicode.Scalar in ["a", "ক", "\u{09BE}", "\u{09CD}", "৩", "3", "\u{200C}", "\u{200D}"] {
            XCTAssertTrue(KeyboardComposer.isWordScalar(scalar), "\(scalar.value)")
        }
        for scalar: Unicode.Scalar in [" ", "\n", "।", ",", "(", "😀", "\u{FE0F}", "\u{20E3}"] {
            XCTAssertFalse(KeyboardComposer.isWordScalar(scalar), "\(scalar.value)")
        }
    }
}

private extension KeyboardComposer {
    func activeEmojisAfter(_ keys: String) -> [String] {
        for key in keys { append(String(key)) }
        return activeEmojis
    }
}

// MARK: - The auto-insert gate and exact loanwords

extension KeyboardComposerTests {
    /// A composer at `banhla` with the literal and two ranked candidates shown.
    private func composerWithCorrection() -> KeyboardComposer {
        var literals: [String: String] = [:]
        for length in 1...6 { literals[String("banhla".prefix(length))] = "বানহ্লা" }
        literals["banhlax"] = "বানহ্লাক্স"
        let composer = KeyboardComposer(engine: FixtureCompositionEngine(literals: literals))
        for key in "banhla" { composer.append(String(key)) }
        composer.mergeRankedCandidates(["বাংলা", "বনিহালা"], generation: composer.generation)
        return composer
    }

    /// A correction the gate accepts on its own terms. These tests are about what
    /// the composer does with a gate decision; the policy is AutoInsertGate's.
    private func confidentCorrection(_ text: String, frequency: UInt64 = 5_000) -> DetailedCorrection {
        DetailedCorrection(text: text, source: DetailedCorrection.Source.editDistance,
                           editCost: 1, romanRepairCost: nil, frequency: frequency)
    }

    private func resolve(
        _ composer: KeyboardComposer, enabled: Bool = true, baseline: UInt64 = 0,
        gate: [DetailedCorrection], literalProtected: Bool = false, topProtected: Bool = false
    ) {
        composer.resolveAutocorrectTarget(autoInsertEnabled: enabled, baselineFrequency: baseline, gate: gate,
                                          literalProtected: literalProtected, topProtected: topProtected)
    }

    func testNoAutocorrectTargetWhenFeatureOff() {
        let composer = composerWithCorrection()
        resolve(composer, enabled: false, gate: [confidentCorrection("বাংলা")])
        XCTAssertNil(composer.autocorrectTarget)
        XCTAssertEqual(composer.commitText, composer.preview)
    }

    func testAutocorrectTargetIsTheTopCorrectionForAnUnknownWord() {
        let composer = composerWithCorrection()
        resolve(composer, gate: [confidentCorrection("বাংলা")])
        XCTAssertEqual(composer.autocorrectTarget, "বাংলা")
        XCTAssertEqual(composer.commitText, "বাংলা")
    }

    /// The bar shows the learned order; the gate reads the generator's.
    func testTheGateReadsTheGeneratorsOrderNotTheBars() {
        let composer = composerWithCorrection()
        XCTAssertEqual(composer.activeSuggestions.map(\.text), ["বানহ্লা", "বাংলা", "বনিহালা"])
        resolve(composer, gate: [confidentCorrection("বনিহালা"), confidentCorrection("বাংলা")])
        XCTAssertEqual(composer.autocorrectTarget, "বনিহালা")
        // The generator's first differing record decides; a later one is not
        // taken when it fails.
        let refused = composerWithCorrection()
        resolve(refused, gate: [DetailedCorrection(text: "বনিহালা", source: DetailedCorrection.Source.prefixCompletion,
                                                   editCost: 0, romanRepairCost: nil, frequency: 9_000),
                                confidentCorrection("বাংলা")])
        XCTAssertNil(refused.autocorrectTarget)
    }

    func testNoTargetWhenShownWordIsACommonLexiconWord() {
        let composer = composerWithCorrection()
        resolve(composer, baseline: 5_000, gate: [confidentCorrection("বাংলা")])
        XCTAssertNil(composer.autocorrectTarget)
    }

    func testTargetOverridesALexiconWordThatIsFarRarer() {
        let composer = composerWithCorrection()
        resolve(composer, baseline: 10, gate: [confidentCorrection("বাংলা")])
        XCTAssertEqual(composer.autocorrectTarget, "বাংলা")
    }

    func testNoTargetWhenTheLiteralOrTheCorrectionIsProtected() {
        let literal = composerWithCorrection()
        resolve(literal, gate: [confidentCorrection("বাংলা")], literalProtected: true)
        XCTAssertNil(literal.autocorrectTarget)
        let top = composerWithCorrection()
        resolve(top, gate: [confidentCorrection("বাংলা")], topProtected: true)
        XCTAssertNil(top.autocorrectTarget)
    }

    func testNoTargetWhenTheCorrectionIsNotOffered() {
        let composer = composerWithCorrection()
        resolve(composer, gate: [confidentCorrection("অন্যকিছু")])
        XCTAssertNil(composer.autocorrectTarget)
    }

    /// The open word's emoji take the bar's last slot, so a correction ranked
    /// third is not on the bar and is never applied; one ranked second is.
    func testNoTargetInTheSlotTheWordsEmojiTake() {
        let engine = FixtureCompositionEngine(
            literals: ["b": "ব", "ba": "বা", "bag": "বাগ"],
            emoji: ["বাগ": WordEmojiMatch(words: 1, emoji: ["🐞"])])
        let composer = emojiComposer(engine)
        type("bag", into: composer)
        composer.mergeRankedCandidates(["বাঘ", "ব্যাগ"], generation: composer.generation)
        XCTAssertEqual(composer.activeEmojis, ["🐞"])
        resolve(composer, gate: [confidentCorrection("ব্যাগ")])
        XCTAssertNil(composer.autocorrectTarget, "Third of three slots, where the emoji sit")
        XCTAssertEqual(composer.commitText, "বাগ")
        resolve(composer, gate: [confidentCorrection("বাঘ")])
        XCTAssertEqual(composer.autocorrectTarget, "বাঘ")

        let wide = emojiComposer(engine)
        wide.compositionSuggestionLimit = 4
        type("bag", into: wide)
        wide.mergeRankedCandidates(["বাঘ", "ব্যাগ"], generation: wide.generation)
        resolve(wide, gate: [confidentCorrection("ব্যাগ")])
        XCTAssertEqual(wide.autocorrectTarget, "ব্যাগ", "Four slots leave three for text")
    }

    /// With the answer on the bar, the exact loanword leads it, emoji or not.
    func testAnExactLoanwordIsShownFirstBesideTheWordsEmoji() {
        let engine = FixtureCompositionEngine(
            literals: ["b": "ব", "bu": "বু", "bus": "বুস"],
            emoji: ["বুস": WordEmojiMatch(words: 1, emoji: ["🚌"])])
        let composer = emojiComposer(engine)
        type("bus", into: composer)
        composer.mergeRankedCandidates(["বুঝ", "বস"], generation: composer.generation)
        resolve(composer, gate: [DetailedCorrection(text: "বাস", source: 9, editCost: 1, romanRepairCost: 0,
                                                    frequency: 39_980)])
        XCTAssertEqual(composer.activeSuggestions.prefix(2).map(\.text), ["বাস", "বুস"])
        XCTAssertEqual(composer.commitText, "বাস")
    }

    func testTargetClearsWhenTheBufferChanges() {
        let composer = composerWithCorrection()
        resolve(composer, gate: [confidentCorrection("বাংলা")])
        XCTAssertNotNil(composer.autocorrectTarget)
        composer.append("x")
        XCTAssertNil(composer.autocorrectTarget)
    }

    func testHostCorrectionOptOutOverridesAnAlreadyResolvedLoanword() {
        let composer = composerWithCorrection()
        let literal = composer.preview
        resolve(composer, gate: [DetailedCorrection(text: "ঋণশব্দ", source: 9, editCost: 0, romanRepairCost: 0, frequency: 100)])
        XCTAssertNotEqual(composer.commitText, literal)
        XCTAssertEqual(composer.commitActiveInput(allowCorrections: false), literal)
        XCTAssertFalse(composer.hasActiveInput)
    }

    func testARapidCommitAsksTheGeneratorOnceForAnExactLoanword() {
        let engine = FixtureCompositionEngine(
            literals: ["w": "w", "wo": "wo", "wor": "wor", "word": "শব্দ"],
            detailed: ["word": [DetailedCorrection(text: "ঋণশব্দ", source: 9, editCost: 0, romanRepairCost: 0, frequency: 100)]])
        let composer = KeyboardComposer(engine: engine)
        type("word", into: composer)
        XCTAssertEqual(composer.commitActiveInput(allowCorrections: false), "শব্দ")
        XCTAssertEqual(engine.detailedQueries, 0, "The host's opt-out never runs the query")
        type("word", into: composer)
        XCTAssertEqual(composer.commitActiveInput(), "ঋণশব্দ")
        XCTAssertEqual(engine.detailedQueries, 1)
    }

    /// A held space asks for the next words after the text its release will
    /// leave, so the composer says what a commit inserts only when nothing is
    /// left to decide, and never asks the engine to find out.
    func testASettledCommitIsWhatTheCommitInsertsAndAsksTheEngineNothing() {
        let engine = FixtureCompositionEngine(
            literals: ["w": "w", "wo": "wo", "wor": "wor", "word": "শব্দ"],
            detailed: ["word": [DetailedCorrection(text: "ঋণশব্দ", source: 9, editCost: 0, romanRepairCost: 0, frequency: 100)]])
        let composer = KeyboardComposer(engine: engine)
        XCTAssertNil(composer.settledCommit(), "No word is open")
        type("word", into: composer)
        XCTAssertNil(composer.settledCommit(), "The commit would first ask for the word's correction")
        XCTAssertEqual(composer.settledCommit(allowCorrections: false), "শব্দ")
        XCTAssertEqual(engine.detailedQueries, 0)
        XCTAssertEqual(composer.commitActiveInput(allowCorrections: false), "শব্দ")

        // Once the ranking has arrived, whatever the gate decided.
        for gate in [[confidentCorrection("বাংলা")], [], [DetailedCorrection(text: "ঋণশব্দ", source: 9, editCost: 0, romanRepairCost: 0, frequency: 100)]] {
            for enabled in [false, true] {
                for allowCorrections in [false, true] {
                    let composer = composerWithCorrection()
                    resolve(composer, enabled: enabled, gate: gate)
                    let settled = composer.settledCommit(allowCorrections: allowCorrections)
                    XCTAssertNotNil(settled)
                    XCTAssertEqual(composer.commitActiveInput(allowCorrections: allowCorrections), settled)
                }
            }
        }

        // A smiley, a literal token and a word past the engine's bound commit as typed.
        let smileys = KeyboardComposer(engine: FixtureCompositionEngine(smileys: FixtureCompositionEngine.smileyTable()))
        smileys.beginInput(literal: false, allowsSmileys: true)
        type(":)", into: smileys)
        XCTAssertEqual(smileys.settledCommit(), ":)")
        XCTAssertEqual(smileys.commitActiveInput(), ":)")
        let literal = KeyboardComposer(engine: FixtureCompositionEngine())
        literal.beginInput(literal: true, allowsSmileys: false)
        type("abc", into: literal)
        let literalCommit = literal.settledCommit()
        XCTAssertEqual(literalCommit, literal.preview)
        XCTAssertEqual(literal.commitActiveInput(), literalCommit)
        let long = KeyboardComposer(engine: engine)
        type(String(repeating: "w", count: PreeditBound.scalars + 1), into: long)
        let settled = long.settledCommit()
        XCTAssertNotNil(settled)
        XCTAssertEqual(long.commitActiveInput(), settled)
        XCTAssertEqual(engine.detailedQueries, 0)
    }

    func testExactLoanwordBypassesToggleCostsFrequencyAndProtection() {
        for enabled in [false, true] {
            let composer = composerWithCorrection()
            let literal = composer.preview
            resolve(composer, enabled: enabled, baseline: 1_000_000,
                    gate: [DetailedCorrection(text: "ঋণশব্দ", source: 9, editCost: 100, romanRepairCost: 0, frequency: 1)],
                    literalProtected: true, topProtected: true)
            XCTAssertEqual(composer.commitText, "ঋণশব্দ")
            XCTAssertEqual(composer.preview, literal, "Display ordering must not alter the inline literal")
            XCTAssertEqual(Array(composer.activeSuggestions.prefix(2)).map(\.text), ["ঋণশব্দ", literal])
            XCTAssertEqual(composer.activeSuggestions[1].source, .deterministic)
            XCTAssertEqual(composer.quotedLiteral(isOutOfVocabulary: false), literal)
            XCTAssertEqual(composer.commitActiveInput(), "ঋণশব্দ")
            XCTAssertNil(composer.exactLoanwordTarget)
        }
    }

    func testFuzzyUnknownAndRepairedLoanwordsDoNotBypassToggle() {
        for (source, repair) in [(UInt8(10), UInt16(1)), (UInt8(255), UInt16(0)), (UInt8(9), UInt16(1))] {
            let composer = composerWithCorrection()
            resolve(composer, enabled: false,
                    gate: [DetailedCorrection(text: "বাংলা", source: source, editCost: 0, romanRepairCost: repair, frequency: 50_000)])
            XCTAssertNil(composer.exactLoanwordTarget)
            XCTAssertNil(composer.autocorrectTarget)
            XCTAssertEqual(composer.commitText, composer.preview)
        }
    }

    func testLoanwordDefaultsClearOnEditAndIgnoreStaleCandidates() {
        let composer = composerWithCorrection()
        resolve(composer, enabled: false,
                gate: [DetailedCorrection(text: "ঋণশব্দ", source: 9, editCost: 8, romanRepairCost: 0, frequency: 1)])
        let oldGeneration = composer.generation
        composer.append("x")
        composer.mergeRankedCandidates(["ঋণশব্দ"], generation: oldGeneration)
        XCTAssertNil(composer.exactLoanwordTarget)
        XCTAssertEqual(composer.activeSuggestions.map(\.text), [composer.preview])
        XCTAssertTrue(composer.deleteBackward())
        XCTAssertNil(composer.exactLoanwordTarget)
    }

    func testIdenticalLoanwordAndLiteralAreNotDuplicated() {
        let composer = composerWithCorrection()
        resolve(composer, gate: [DetailedCorrection(text: composer.preview, source: 9, editCost: 0, romanRepairCost: 0, frequency: 1)])
        XCTAssertNil(composer.exactLoanwordTarget)
        XCTAssertNil(composer.autocorrectTarget)
        XCTAssertEqual(composer.activeSuggestions.filter { $0.text == composer.preview }.count, 1)
    }

    /// One- and two-letter words, and anything with a capital, commit as typed
    /// even when a confident correction exists.
    func testShortInputsAreNeverAutoCorrected() {
        let literals = ["a": "আ", "ab": "আব", "abr": "আবর", "N": "ণ", "Na": "ণা", "Nar": "ণার"]
        for (roman, correction, fires) in [("a", "এ", false), ("ab", "এবং", false), ("abr", "আবার", true), ("Nar", "নার", false)] {
            let composer = KeyboardComposer(engine: FixtureCompositionEngine(literals: literals))
            type(roman, into: composer)
            composer.mergeRankedCandidates([correction], generation: composer.generation)
            resolve(composer, gate: [DetailedCorrection(
                text: correction, source: DetailedCorrection.Source.transliteration,
                editCost: 0, romanRepairCost: nil, frequency: 50_000, confidence: 990)])
            XCTAssertEqual(composer.autocorrectTarget, fires ? correction : nil, roman)
        }
    }
}
