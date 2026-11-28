import Foundation
import XCTest
@testable import ObadhKeyboardCore

@MainActor
final class KeyboardComposerTests: XCTestCase {
    func testAllExactEmoticonsHaveLiteralPreviewsAndSeparateAutomaticCommits() {
        let composer = KeyboardComposer(engine: FixtureEngine())
        XCTAssertEqual(EmoticonRules.aliases.count, 322)
        for (alias, emoji) in EmoticonRules.aliases {
            composer.beginInput(literal: false, allowsEmoticons: true)
            for key in alias {
                XCTAssertTrue(composer.canAppendEmoticon(String(key)), alias)
                composer.append(String(key))
            }
            XCTAssertEqual(composer.preview, alias)
            XCTAssertEqual(composer.activeSuggestions.map(\.text), [emoji, alias])
            XCTAssertEqual(composer.quotedLiteral(isOutOfVocabulary: false), alias)
            XCTAssertEqual(composer.commitActiveInput(allowCorrections: false), emoji)
        }
    }

    func testEmoticonsCanBeKeptLiteralAndIncompletePrefixesNeverGuess() {
        let composer = KeyboardComposer(engine: FixtureEngine())
        for alias in [":)", ":D", "<3"] {
            composer.beginInput(literal: true, allowsEmoticons: true)
            composer.append(alias)
            XCTAssertEqual(composer.commitActiveInput(replaceEmoticon: false), alias)
        }
        for prefix in [":", ":--", "hi:)", ":):)", "http://a"] {
            composer.beginInput(literal: true, allowsEmoticons: true)
            composer.append(prefix)
            XCTAssertNil(composer.emoticonEmoji)
            XCTAssertEqual(composer.commitActiveInput(), prefix)
        }
        composer.beginInput(literal: false, allowsEmoticons: true)
        XCTAssertFalse(composer.canAppendEmoticon("৮"))
        composer.append("<")
        XCTAssertTrue(composer.canAppendEmoticon("৩"))
        composer.append(EmoticonRules.canonicalKeys("৩"))
        XCTAssertEqual(composer.commitActiveInput(), "❤️")
    }

    func testActiveInputRendersAsTextAndCommitsOnce() {
        let composer = KeyboardComposer(engine: FixtureEngine())
        let document = FakeCompositionDocument()
        let compositionController = TextCompositionController()

        composer.append("k")
        compositionController.setComposition(composer.preview, in: document)
        composer.append("a")
        compositionController.setComposition(composer.preview, in: document)
        composer.append("n")
        compositionController.setComposition(composer.preview, in: document)

        XCTAssertEqual(document.text, "কান")
        // Each keystroke appends only the changed suffix — the word is ordinary text.
        XCTAssertEqual(document.operations, [
            .insertText("ক"),
            .insertText("া"),
            .insertText("ন")
        ])

        let committed = composer.commitActiveInput()
        XCTAssertEqual(committed, "কান")
        compositionController.commit(finalText: committed ?? "", trailingText: " ", in: document)

        XCTAssertEqual(document.text, "কান ")
        // The word is already real; commit only appends the space.
        XCTAssertEqual(document.operations, [
            .insertText("ক"),
            .insertText("া"),
            .insertText("ন"),
            .insertText(" ")
        ])
    }

    func testDeterministicOutputStaysDefaultCommitWhenAutocorrectRanksFirst() {
        let engine = AutocorrectFirstFixtureEngine()
        let composer = KeyboardComposer(engine: engine)

        for scalar in "madar" {
            composer.append(String(scalar))
        }

        // Autocorrect candidates arrive asynchronously in the app; here we merge
        // them directly to assert the deterministic entry stays first.
        composer.mergeAutocorrectCandidates(
            engine.compositionSuggestions(for: "madar", limit: composer.autocorrectFetchLimit),
            generation: composer.generation
        )

        XCTAssertEqual(
            composer.activeSuggestions.map(\.text),
            ["মাদার", "তাদের", "থাকার"]
        )
        XCTAssertEqual(composer.activeSuggestions.first?.source, .deterministic)
        XCTAssertEqual(composer.commitActiveInput(), "মাদার")
    }

    func testDeterministicPreviewIsAvailableBeforeAutocorrectMerges() {
        let composer = KeyboardComposer(engine: AutocorrectFirstFixtureEngine())

        for scalar in "madar" {
            composer.append(String(scalar))
        }

        // Before any async merge, only the deterministic preview is present.
        XCTAssertEqual(composer.preview, "মাদার")
        XCTAssertEqual(composer.activeSuggestions.map(\.text), ["মাদার"])
    }

    func testDoubleQPreservesRawInputButDeletesAsOneUnit() {
        let composer = KeyboardComposer(engine: FixtureEngine())

        composer.append("q")
        composer.append("q")
        XCTAssertEqual(composer.romanBuffer, "qq")
        XCTAssertTrue(composer.deleteBackward())
        XCTAssertEqual(composer.romanBuffer, "")
        composer.append("q")
        composer.append("q")
        XCTAssertEqual(composer.romanBuffer, "qq")

        composer.clear()
        for scalar in "aqq" { composer.append(String(scalar)) }
        XCTAssertEqual(composer.romanBuffer, "aqq")

        composer.clear()
        composer.append("q")
        XCTAssertEqual(composer.romanBuffer, "q", "a single q must be untouched")
    }

    func testTqAndTqqDeleteTheirWholeModifier() {
        for typed in ["tq", "tqq"] {
            let composer = KeyboardComposer(engine: KhandaTaAliasFixtureEngine())
            for key in typed { composer.append(String(key)) }
            XCTAssertTrue(composer.deleteBackward())
            XCTAssertEqual(composer.romanBuffer, "t", typed)
            XCTAssertEqual(composer.preview, "ত", typed)
        }
    }

    func testIOSShortcutNormalizationPreservesOtherEngineSignals() {
        for (raw, canonical) in [
            ("tq", "t``"), ("Tq", "T``"), ("utqsob", "ut``sob"),
            ("tqq", "tqq"), ("tqqq", "tqqq"), ("baqq", "baqq"),
            ("tt", "tt"), ("tQ", "tQ"), ("TQ", "TQ"), ("qQ", "qQ"),
            ("iraq", "iraq"), ("qatar", "qatar"), ("t``", "t``"), ("ba^", "ba^")
        ] {
            XCTAssertEqual(KeyboardComposer.engineInput(for: raw), canonical, raw)
            let composer = KeyboardComposer(engine: FixtureEngine())
            composer.append(raw)
            XCTAssertEqual(composer.engineInput, canonical)
            XCTAssertEqual(composer.romanBuffer, raw)
        }
    }

    func testEmojiSuggestionsAreExposedSeparatelyFromText() {
        let composer = KeyboardComposer(
            engine: AutocorrectFirstFixtureEngine(),
            emojiSuggester: FixtureEmojiSuggester(["মাদার": ["❤️", "😍", "🥰"]])
        )
        for scalar in "madar" { composer.append(String(scalar)) }

        XCTAssertEqual(composer.preview, "মাদার")
        XCTAssertEqual(composer.activeEmojis, ["❤️", "😍", "🥰"])
        // Emoji are a separate channel; text candidates never contain them.
        XCTAssertEqual(composer.activeSuggestions.first?.source, .deterministic)
        XCTAssertFalse(composer.activeSuggestions.contains { $0.text == "❤️" })
    }

    func testEmojiDoesNotDisturbTextCandidates() {
        let engine = AutocorrectFirstFixtureEngine()
        let composer = KeyboardComposer(engine: engine, emojiSuggester: FixtureEmojiSuggester(["মাদার": ["❤️"]]))
        for scalar in "madar" { composer.append(String(scalar)) }
        composer.mergeAutocorrectCandidates(
            engine.compositionSuggestions(for: "madar", limit: composer.autocorrectFetchLimit),
            generation: composer.generation
        )

        XCTAssertEqual(composer.activeSuggestions.first?.source, .deterministic)
        XCTAssertTrue(composer.activeSuggestions.contains { $0.source == .autocorrect })
        XCTAssertEqual(composer.activeEmojis, ["❤️"])
    }

    func testNoEmojiWithoutAMatch() {
        let composer = KeyboardComposer(engine: FixtureEngine(), emojiSuggester: FixtureEmojiSuggester([:]))
        composer.append("k")
        XCTAssertTrue(composer.activeEmojis.isEmpty)
    }

    func testStaleAutocorrectCandidatesAreIgnored() {
        let composer = KeyboardComposer(engine: FixtureEngine())

        composer.append("k")
        let staleGeneration = composer.generation
        composer.append("a")

        composer.mergeAutocorrectCandidates(["ক্যাব"], generation: staleGeneration)

        XCTAssertEqual(composer.activeSuggestions.map(\.text), ["কা"])
    }

    func testAutosuggestMergeKeepsSessionFirstAndFallsBackToContext() {
        let session = [
            KeyboardSuggestion(text: "আমি", source: .autosuggest),
            KeyboardSuggestion(text: "আমার", source: .autosuggest)
        ]
        let context = [
            KeyboardSuggestion(text: "আমার", source: .autosuggest),
            KeyboardSuggestion(text: "সে", source: .autosuggest),
            KeyboardSuggestion(text: "তুমি", source: .autosuggest)
        ]

        XCTAssertEqual(
            KeyboardComposer.mergeSuggestions(primary: session, fallback: context, limit: 3),
            [
                KeyboardSuggestion(text: "আমি", source: .autosuggest),
                KeyboardSuggestion(text: "আমার", source: .autosuggest),
                KeyboardSuggestion(text: "সে", source: .autosuggest)
            ]
        )
    }
}

private struct KhandaTaAliasFixtureEngine: BanglaTypingEngine {
    func transliterate(_ input: String) -> String {
        switch input {
        case "t": "ত"
        case "t``": "ৎ"
        case "tqq": "তঁ"
        default: ""
        }
    }
    func compositionSuggestions(for romanInput: String, limit: Int) -> [String] { [] }
    func autosuggestSuggestions(for context: String, limit: Int) -> [String] { [] }
}

private struct FixtureEmojiSuggester: BanglaEmojiSuggesting {
    let map: [String: [String]]

    init(_ map: [String: [String]]) {
        self.map = map
    }

    func emojis(for banglaWord: String) -> [String] {
        map[banglaWord] ?? []
    }
}

private struct FixtureEngine: BanglaTypingEngine {
    func transliterate(_ input: String) -> String {
        switch input {
        case "k":
            "ক"
        case "ka":
            "কা"
        case "kan":
            "কান"
        default:
            ""
        }
    }

    func compositionSuggestions(for romanInput: String, limit: Int) -> [String] {
        switch romanInput {
        case "k":
            ["ক"]
        case "ka":
            ["কা"]
        case "kan":
            ["কান"]
        default:
            []
        }
    }

    func autosuggestSuggestions(for context: String, limit: Int) -> [String] {
        []
    }
}

extension KeyboardComposerTests {
    func testHostCorrectionOptOutOverridesAnAlreadyResolvedLoanword() {
        let composer = composerWithCorrection()
        let literal = composer.preview
        composer.resolveAutocorrectTarget(autoInsertEnabled: true, baselineFrequency: 0,
            detailedCorrections: [DetailedCorrection(text: "ঋণশব্দ", source: 9,
                editCost: 0, romanRepairCost: 0, frequency: 100)], isProtectedWord: { _ in false })
        XCTAssertNotEqual(composer.commitText, literal)
        XCTAssertEqual(composer.commitActiveInput(allowCorrections: false), literal)
        XCTAssertFalse(composer.hasActiveInput)
    }

    func testHostCorrectionOptOutNeverRunsTheRapidCommitFallbackQuery() {
        let engine = CountingFieldEngine()
        let composer = KeyboardComposer(engine: engine)
        composer.append("word")
        XCTAssertEqual(composer.commitActiveInput(allowCorrections: false), "শব্দ")
        XCTAssertEqual(engine.queries, 0)
    }

    /// A colon typed mid-word stays in the roman buffer and reaches the engine, so
    /// bisarga renders. The keyboard routes it here rather than through the literal
    /// symbol path, which would commit the word first.
    func testColonJoinsTheCompositionSoBisargaRenders() {
        let composer = KeyboardComposer(engine: BisargaFixtureEngine())
        for scalar in "du" { composer.append(String(scalar)) }
        XCTAssertEqual(composer.preview, "দু")

        composer.append(":")
        XCTAssertEqual(composer.romanBuffer, "du:")
        XCTAssertEqual(composer.preview, "দুঃ")

        for scalar in "kho" { composer.append(String(scalar)) }
        XCTAssertEqual(composer.romanBuffer, "du:kho")
        XCTAssertEqual(composer.preview, "দুঃখ")
    }

    /// Builds a composer at a word with a deterministic + one autocorrect candidate.
    private func composerWithCorrection() -> KeyboardComposer {
        let composer = KeyboardComposer(engine: BanhlaFixtureEngine())
        for scalar in "banhla" { composer.append(String(scalar)) }
        composer.mergeAutocorrectCandidates(
            ["বাংলা", "বনিহালা"], generation: composer.generation
        )
        return composer
    }

    /// A correction the gate accepts on its own terms: a confident channel, a
    /// one-unit slip, and a common enough word. These tests are about what the
    /// COMPOSER does with a gate decision — the policy itself is AutoInsertGate's
    /// to test — so the correction is held constant and the baseline is what moves.
    private func confidentCorrection(
        _ text: String,
        frequency: UInt64 = 5_000
    ) -> DetailedCorrection {
        DetailedCorrection(
            text: text,
            source: DetailedCorrection.Source.editDistance,
            editCost: 1,
            romanRepairCost: nil,
            frequency: frequency
        )
    }

    /// Feature off: no target, so space commits exactly what is shown.
    func testNoAutocorrectTargetWhenFeatureOff() {
        let composer = composerWithCorrection()
        composer.resolveAutocorrectTarget(
            autoInsertEnabled: false,
            baselineFrequency: 0,
            detailedCorrections: [confidentCorrection("বাংলা")],
            isProtectedWord: { _ in false }
        )
        XCTAssertNil(composer.autocorrectTarget)
        XCTAssertEqual(composer.commitText, composer.preview) // the deterministic
    }

    /// Feature on, typed word isn't in the lexicon at all (baseline frequency 0),
    /// a correction exists: space commits the correction, and the shown
    /// deterministic word is what gets quoted.
    func testAutocorrectTargetIsTheTopCorrectionForAnUnknownWord() {
        let composer = composerWithCorrection()
        composer.resolveAutocorrectTarget(
            autoInsertEnabled: true,
            baselineFrequency: 0,
            detailedCorrections: [confidentCorrection("বাংলা")],
            isProtectedWord: { _ in false }
        )
        XCTAssertEqual(composer.autocorrectTarget, "বাংলা")
        XCTAssertEqual(composer.commitText, "বাংলা")
    }

    /// The typed word is itself a common lexicon word: the frequency-ratio rule
    /// declines, so it is not second-guessed even with the feature on.
    func testNoTargetWhenShownWordIsACommonLexiconWord() {
        let composer = composerWithCorrection()
        composer.resolveAutocorrectTarget(
            autoInsertEnabled: true,
            baselineFrequency: 5_000,
            detailedCorrections: [confidentCorrection("বাংলা")],
            isProtectedWord: { _ in false }
        )
        XCTAssertNil(composer.autocorrectTarget)
    }

    /// A lexicon word so much rarer than the correction that the user almost
    /// surely meant the common one — the case that fixes manus→মানুষ. The composer
    /// must pass the baseline through rather than treating "is a word" as final.
    func testTargetOverridesALexiconWordThatIsFarRarer() {
        let composer = composerWithCorrection()
        composer.resolveAutocorrectTarget(
            autoInsertEnabled: true,
            baselineFrequency: 10,
            detailedCorrections: [confidentCorrection("বাংলা")],
            isProtectedWord: { _ in false }
        )
        XCTAssertEqual(composer.autocorrectTarget, "বাংলা")
    }

    /// A word the user has established is protected: no correction.
    func testNoTargetWhenShownWordIsProtected() {
        let composer = composerWithCorrection()
        composer.resolveAutocorrectTarget(
            autoInsertEnabled: true,
            baselineFrequency: 0,
            detailedCorrections: [confidentCorrection("বাংলা")],
            isProtectedWord: { $0 == composer.preview }
        )
        XCTAssertNil(composer.autocorrectTarget)
    }

    /// Only corrections the bar is actually showing may be committed: the strip has
    /// to display what space will insert.
    func testNoTargetWhenTheCorrectionIsNotOffered() {
        let composer = composerWithCorrection()
        composer.resolveAutocorrectTarget(
            autoInsertEnabled: true,
            baselineFrequency: 0,
            detailedCorrections: [confidentCorrection("অন্যকিছু")],
            isProtectedWord: { _ in false }
        )
        XCTAssertNil(composer.autocorrectTarget)
    }

    /// A keystroke invalidates a resolved target until fresh candidates re-resolve it.
    func testTargetClearsWhenTheBufferChanges() {
        let composer = composerWithCorrection()
        composer.resolveAutocorrectTarget(
            autoInsertEnabled: true,
            baselineFrequency: 0,
            detailedCorrections: [confidentCorrection("বাংলা")],
            isProtectedWord: { _ in false }
        )
        XCTAssertNotNil(composer.autocorrectTarget)

        composer.append("x")
        XCTAssertNil(composer.autocorrectTarget)
    }
}

private final class CountingFieldEngine: BanglaTypingEngine {
    var queries = 0
    func transliterate(_ input: String) -> String { "শব্দ" }
    func detailedCorrections(for romanInput: String, limit: Int) -> [DetailedCorrection] {
        queries += 1
        return [DetailedCorrection(text: "ঋণশব্দ", source: 9, editCost: 0, romanRepairCost: 0, frequency: 100)]
    }
    func compositionSuggestions(for romanInput: String, limit: Int) -> [String] { [] }
    func autosuggestSuggestions(for context: String, limit: Int) -> [String] { [] }
}

/// Bisarga is typed as a colon inside a word: `du` `:` `kho` is দুঃখ. The colon
/// therefore has to reach the engine as part of the roman token — if anything
/// commits the composition when it is pressed, the engine sees `du` and a separate
/// `:`, and bisarga becomes unreachable from this keyboard entirely.
private struct BisargaFixtureEngine: BanglaTypingEngine {
    func transliterate(_ input: String) -> String {
        switch input {
        case "du:kho": "দুঃখ"
        case "du:": "দুঃ"
        case "du": "দু"
        default: ""
        }
    }

    func compositionSuggestions(for romanInput: String, limit: Int) -> [String] { [] }
    func autosuggestSuggestions(for context: String, limit: Int) -> [String] { [] }
}

private struct BanhlaFixtureEngine: BanglaTypingEngine {
    func transliterate(_ input: String) -> String {
        input == "banhla" ? "বানহ্লা" : (input.isEmpty ? "" : "বানহ্লা")
    }

    func compositionSuggestions(for romanInput: String, limit: Int) -> [String] {
        romanInput == "banhla" ? ["বাংলা", "বনিহালা"] : []
    }

    func autosuggestSuggestions(for context: String, limit: Int) -> [String] { [] }
}

private struct AutocorrectFirstFixtureEngine: BanglaTypingEngine {
    func transliterate(_ input: String) -> String {
        input == "madar" ? "মাদার" : ""
    }

    func compositionSuggestions(for romanInput: String, limit: Int) -> [String] {
        romanInput == "madar" ? ["তাদের", "মাদার", "থাকার", "খাবার"] : []
    }

    func autosuggestSuggestions(for context: String, limit: Int) -> [String] {
        []
    }
}

extension KeyboardComposerTests {
    func testExactLoanwordBypassesToggleCostsFrequencyAndProtection() {
        for enabled in [false, true] {
            let composer = composerWithCorrection()
            let literal = composer.preview
            composer.resolveAutocorrectTarget(
                autoInsertEnabled: enabled, baselineFrequency: 1_000_000,
                detailedCorrections: [DetailedCorrection(text: "ঋণশব্দ", source: 9,
                    editCost: 100, romanRepairCost: 0, frequency: 1)],
                isProtectedWord: { _ in true }
            )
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
            composer.resolveAutocorrectTarget(
                autoInsertEnabled: false, baselineFrequency: 0,
                detailedCorrections: [DetailedCorrection(text: "বাংলা", source: source,
                    editCost: 0, romanRepairCost: repair, frequency: 50_000)],
                isProtectedWord: { _ in false }
            )
            XCTAssertNil(composer.exactLoanwordTarget)
            XCTAssertNil(composer.autocorrectTarget)
            XCTAssertEqual(composer.commitText, composer.preview)
        }
    }

    func testLoanwordDefaultsClearOnEditAndIgnoreStaleCandidates() {
        let composer = composerWithCorrection()
        composer.resolveAutocorrectTarget(autoInsertEnabled: false, baselineFrequency: 0,
            detailedCorrections: [DetailedCorrection(text: "ঋণশব্দ", source: 9,
                editCost: 8, romanRepairCost: 0, frequency: 1)], isProtectedWord: { _ in false })
        let oldGeneration = composer.generation
        composer.append("x")
        composer.mergeAutocorrectCandidates(["ঋণশব্দ"], generation: oldGeneration)
        XCTAssertNil(composer.exactLoanwordTarget)
        XCTAssertEqual(composer.activeSuggestions.map(\.text), [composer.preview])
        XCTAssertTrue(composer.deleteBackward())
        XCTAssertNil(composer.exactLoanwordTarget)
    }

    func testIdenticalLoanwordAndLiteralAreNotDuplicated() {
        let composer = composerWithCorrection()
        composer.resolveAutocorrectTarget(autoInsertEnabled: true, baselineFrequency: 0,
            detailedCorrections: [DetailedCorrection(text: composer.preview, source: 9,
                editCost: 0, romanRepairCost: 0, frequency: 1)], isProtectedWord: { _ in false })
        XCTAssertNil(composer.exactLoanwordTarget)
        XCTAssertNil(composer.autocorrectTarget)
        XCTAssertEqual(composer.activeSuggestions.filter { $0.text == composer.preview }.count, 1)
    }
}

/// `a` is আ and `ab` is আব as typed; the learned channel still rates এ and এবং
/// above its confidence floor for them.
private struct ShortWordFixtureEngine: BanglaTypingEngine {
    func transliterate(_ input: String) -> String {
        ["a": "আ", "ab": "আব", "abr": "আবর", "Nar": "ণার"][input] ?? ""
    }

    func compositionSuggestions(for romanInput: String, limit: Int) -> [String] {
        ["a": ["এ"], "ab": ["এবং"], "abr": ["আবার"], "Nar": ["নার"]][romanInput] ?? []
    }

    func autosuggestSuggestions(for context: String, limit: Int) -> [String] { [] }
}

extension KeyboardComposerTests {
    /// One- and two-letter words, and anything with a capital, commit as typed
    /// even when a confident correction exists.
    func testShortInputsAreNeverAutoCorrected() {
        for (roman, correction, fires) in [("a", "এ", false), ("ab", "এবং", false), ("abr", "আবার", true), ("Nar", "নার", false)] {
            let composer = KeyboardComposer(engine: ShortWordFixtureEngine())
            for scalar in roman { composer.append(String(scalar)) }
            composer.mergeAutocorrectCandidates([correction], generation: composer.generation)
            composer.resolveAutocorrectTarget(
                autoInsertEnabled: true,
                baselineFrequency: 0,
                detailedCorrections: [DetailedCorrection(
                    text: correction, source: DetailedCorrection.Source.transliteration,
                    editCost: 0, romanRepairCost: nil, frequency: 50_000, confidence: 990
                )],
                isProtectedWord: { _ in false }
            )
            XCTAssertEqual(composer.autocorrectTarget, fires ? correction : nil, roman)
        }
    }
}
