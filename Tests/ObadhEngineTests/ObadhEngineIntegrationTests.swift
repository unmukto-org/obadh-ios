import Foundation
import CryptoKit
import ObadhBridge
import os
import Testing

/// Resolves the test bundle so the shipped model artifacts (`bn.fst`, the
/// autosuggest n-gram) can be located the same way the keyboard locates them.
private final class BundleToken {}

/// Real-engine integration tests (ABI v3 / engine 0.10.0).
///
/// Unlike the pure-logic unit suite (which runs under SwiftPM and cannot see the
/// xcframework), this target links `ObadhBridge.xcframework` and bundles the real
/// `ObadhModels` artifacts, so it exercises the actual Swift↔C boundary: opaque-
/// handle lifecycle, the count+length-prefixed record-list decoding, snprintf-style
/// sizing, `word_frequency`, and the fingerprint surface. These are the tests that
/// catch a marshalling regression an engine bump could introduce.
///
/// Serialized because the snapshot test mutates the shared personal-overlay handle.
@Suite(.serialized)
struct ObadhEngineIntegrationTests {
    let engine = ObadhBridgeClient.shared
    let configuration: ObadhModelConfiguration

    init() {
        // Idempotent: opens the handles once, then no-ops on later instances.
        configuration = ObadhBridgeClient.shared.configureModels(in: Bundle(for: BundleToken.self))
    }

    // MARK: - Non-word tokens (engine 0.9.1, issue #34)

    /// A token with no Bangla letter must yield ONLY its deterministic baseline.
    /// Before 0.9.1 the edit-distance channel ran on every baseline, so punctuation
    /// and digits fell within edit distance of the shortest, most frequent lexicon
    /// entries and surfaced as "corrections" in the suggestion bar (`,` pulled in
    /// ও/এ/অং). Pinned here because it is user-visible in our candidate strip and a
    /// future engine bump could regress it.
    @Test(arguments: [",", ".", "1", "12", "()", "?", "!"])
    func nonWordTokensOfferNoLexiconCorrections(token: String) {
        let suggestions = engine.compositionSuggestions(for: token, limit: 4)
        #expect(
            suggestions.count <= 1,
            "\(token) offered \(suggestions.count) candidates: \(suggestions)"
        )
    }

    // MARK: - Configuration

    @Test func modelsLoadFromTheBundledArtifacts() {
        #expect(configuration.autocorrectAvailable)
        #expect(configuration.autosuggestAvailable)
    }

    @Test func linkedEngineVersionAndABI() {
        #expect(obadh_abi_version() == 3)
        let count = obadh_engine_version(nil, 0)
        var bytes = [UInt8](repeating: 0, count: count)
        let written = bytes.withUnsafeMutableBufferPointer {
            obadh_engine_version($0.baseAddress, $0.count)
        }
        #expect(written == count)
        #expect(String(bytes: bytes, encoding: .utf8) == "0.12.0")
    }

    /// Pin the separately loaded release loanword artifact: the engine's existing
    /// autocorrect fingerprint covers bn.fst, not this second dictionary.
    @Test func loanwordArtifactMatchesEngine095Release() throws {
        let url = try #require(Bundle(for: BundleToken.self).url(
            forResource: "en_bn_loanwords", withExtension: "fst",
            subdirectory: "ObadhModels/autocorrect"))
        let bytes = try Data(contentsOf: url)
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        #expect(hash == "2d92cda223dfa405ff9f1e8e3f72051cf99be510b94fee5702395f0dfd20bf4a")
    }

    @Test(arguments: [("ok", "ওকে"), ("okay", "ওকে"), ("amazon", "অ্যামাজন"),
                      ("widget", "উইজেট"), ("workflow", "ওয়ার্কফ্লো")])
    func engine095LoanwordExpansionReachesTheSwiftClient(roman: String, expected: String) {
        let candidates = engine.detailedCorrections(for: roman, limit: 8)
        #expect(candidates.contains {
            $0.text == expected && $0.source == DetailedCorrection.Source.englishLoanwordExact
        })
    }

    @Test(arguments: [(":)", "😃"), (":-)", "😃"), (":D", "😄")])
    func engine095EmoticonsAreExplicitAlternatives(roman: String, expected: String) {
        let candidates = engine.compositionSuggestions(for: roman, limit: 4)
        #expect(candidates.first == roman)
        #expect(candidates.contains(expected))
        let detailed = engine.detailedCorrections(for: roman, limit: 4)
        #expect(detailed.contains {
            $0.text == expected && $0.source == DetailedCorrection.Source.emoticonExact
        })
        // Exact emoticons have their own client rule, independent of typo confidence.
        let correction = DetailedCorrection(text: expected, source: DetailedCorrection.Source.emoticonExact,
            editCost: 0, romanRepairCost: nil, frequency: 1_000_000)
        #expect(!AutoInsertGate.shouldAutoInsert(baselineFrequency: 0,
            correction: correction, isProtected: false))
    }

    @Test func iosEmoticonIndexMatchesEveryEngine095Alias() {
        #expect(EmoticonRules.aliases.count == 322)
        for (alias, emoji) in EmoticonRules.aliases {
            let candidates = engine.detailedCorrections(for: alias, limit: 2)
            #expect(candidates.contains {
                $0.text == emoji && $0.source == DetailedCorrection.Source.emoticonExact
                    && $0.editCost == 0 && $0.frequency == 0
            }, "Canonical alias \(alias) diverged from engine 0.9.5")
        }
    }

    /// Check scalars as well as appearance: the reph-ya form must use ZWJ,
    /// while ordinary conjuncts must not acquire either kind of joiner.
    @Test(arguments: [
        ("rYab", "র\u{200D}্যাব"), ("rZab", "র\u{200D}্যাব"),
        ("rZy", "র\u{200D}্যয়"), ("ry", "রয়"),
        ("krY", "ক্র্য"), ("TrYak", "ট্র্যাক"), ("eksTrYak", "এক্সট্র্যাক"),
        ("gN", "গ্ণ"), ("Ngkt", "ঙ্ক্ত"), ("spl", "স্প্ল"),
        ("katla", "কাতলা"), ("patla", "পাতলা"), ("bOtl", "বোতল"),
        ("sot``lOk", "সৎলোক"),
    ])
    func engine094ConjunctAndJoinerOutputs(roman: String, expected: String) {
        let actual = engine.transliterate(roman)
        #expect(actual.unicodeScalars.map(\.value) == expected.unicodeScalars.map(\.value))
    }

    // MARK: - Deterministic transliteration (goldens)

    @Test(arguments: [
        ("ami", "আমি"),
        ("bangla", "বাংলা"),
        ("banhla", "বানহ্লা"),
        ("kan", "কান"),
        ("", ""),
    ])
    func transliterates(roman: String, expected: String) {
        #expect(engine.transliterate(roman) == expected)
    }

    // MARK: - Compose bar (record-list decoding + baseline-first)

    @Test func composeLeadsWithTheDeterministicBaselineAndDecodesMultipleRecords() {
        let baseline = engine.transliterate("banhla")
        let candidates = engine.compositionSuggestions(for: "banhla", limit: 5)
        #expect(candidates.first == baseline)   // the baseline always leads
        #expect(candidates.count >= 2)           // a multi-record list decoded correctly
        #expect(candidates.contains("বাংলা"))    // the correction is offered behind it
        #expect(!candidates.contains(""))        // framing never yields an empty candidate
    }

    /// Baseline-first is a hard invariant of the compose channel, so it must hold
    /// across a sweep of unrelated inputs — a cheap regression net for the record
    /// framing and the ranker wiring.
    @Test(arguments: ["ami", "tumi", "bangla", "banhla", "boi", "kemon", "bhalo", "pani"])
    func composeBaselineFirstInvariantHolds(roman: String) {
        let baseline = engine.transliterate(roman)
        let candidates = engine.compositionSuggestions(for: roman, limit: 5)
        #expect(candidates.first == baseline)
        #expect(!candidates.contains(""))
    }

    // MARK: - Lexicon frequency (the ratio-gate foundation) + membership

    /// `word_frequency` returns the stored count, 0 for a non-entry. Pinned to the
    /// real `bn.fst` — these are the exact numbers a frequency-ratio auto-insert
    /// gate divides (baseline vs correction), so a shift here would move the gate.
    @Test func wordFrequencyReturnsPinnedCounts() {
        #expect(engine.wordFrequency("বাংলা") == 137_381)
        #expect(engine.wordFrequency("মানুস") == 49)     // the rare typo entry the ratio overrides
        #expect(engine.wordFrequency("যযযযযয") == 0)     // absent → 0 sentinel
    }

    @Test func lexiconMembershipDistinguishesRealWordsFromNonsense() {
        #expect(engine.isLexiconWord("বাংলা"))           // wordFrequency > 0
        #expect(!engine.isLexiconWord("যযযযযয"))
    }

    @Test func wordAlternativesForARealWordAreNonEmpty() {
        #expect(!engine.wordAlternatives(for: "বাংলা", limit: 4).isEmpty)
    }

    // MARK: - Personal overlay snapshot round-trip

    /// Commit a learned word, export the overlay, clear it, and import it back —
    /// exercising commit + snapshot export/import across the boundary.
    @Test func personalSnapshotRoundTripsThroughExportAndImport() throws {
        let word = "খটখটানয়" // out-of-vocabulary nonce
        engine.clearPersonalAutosuggest()
        #expect(engine.commitAutosuggestToken(word))

        let snapshot = try #require(engine.exportPersonalAutosuggestSnapshot())
        #expect(!snapshot.isEmpty)

        engine.clearPersonalAutosuggest()
        #expect(engine.importPersonalAutosuggestSnapshot(snapshot))
    }

    // MARK: - Artifact fingerprints (pinned; catch a silent data swap on a bump)

    /// The engine exposes a content hash of each artifact. Pinning it makes an
    /// unintended artifact change on an engine bump fail loudly here instead of
    /// silently altering suggestions. Update deliberately when the bundled `data/`
    /// submodule is revved. (Unchanged 0.8.1 → 0.9.0 — 0.9.0 is an ABI-only reshape.)
    @Test func artifactFingerprintsMatchThePinnedArtifacts() {
        #expect(engine.autocorrectFingerprint() == Self.pinnedAutocorrectFingerprint)
        #expect(engine.autosuggestFingerprint() == Self.pinnedAutosuggestFingerprint)
        #expect(engine.transliterationFingerprint() == Self.pinnedTransliterationFingerprint,
                "translit fingerprint \(engine.transliterationFingerprint())")
    }

    static let pinnedTransliterationFingerprint: UInt64 = 6_498_383_844_262_343_590

    static let pinnedAutocorrectFingerprint: UInt64 = 16_395_964_778_339_222_933
    static let pinnedAutosuggestFingerprint: UInt64 = 10_748_285_845_343_771_082

    // MARK: - Detailed corrections + the auto-insert gate (real artifacts)

    @Test func detailedCorrectionsDecodeForKnownInput() {
        let detailed = engine.detailedCorrections(for: "manus", limit: 5)
        #expect(!detailed.isEmpty)
        #expect(detailed.contains { $0.text == "মানুষ" })
    }

    /// The canonical rare-baseline cases the ratio rule exists for: the typed
    /// forms ARE lexicon words (so a non-word gate can never fire), but the
    /// corrections are overwhelmingly more frequent.
    @Test(arguments: [("manus", "মানুষ"), ("bondu", "বন্ধু")])
    func gateFiresForRareLexiconBaselines(roman: String, expected: String) {
        let baseline = engine.transliterate(roman)
        let baselineFrequency = engine.wordFrequency(baseline)
        #expect(baselineFrequency > 0, "the premise: \(baseline) is a (rare) lexicon word")
        let detailed = engine.detailedCorrections(for: roman, limit: 5)
        let top = detailed.first { $0.text != baseline }
        #expect(top?.text == expected)
        if let top {
            #expect(AutoInsertGate.shouldAutoInsert(
                baselineFrequency: baselineFrequency,
                correction: top,
                isProtected: false
            ), "\(roman) top \(top.text) source \(top.source) confidence \(top.confidence.map(String.init) ?? "-") edit \(top.editCost)")
        }
    }

    /// Casual spellings the rule-based channels missed, measured as the costliest
    /// misses on the open romanization benchmark. The learned channel offers them
    /// with enough confidence for space to insert them.
    @Test(arguments: [("valo", "ভালো"), ("plz", "প্লিজ"), ("jonno", "জন্য"), ("bondu", "বন্ধু"),
                      ("banhla", "বাংলা"), ("manus", "মানুষ")])
    func learnedChannelCorrectsCasualSpellings(roman: String, expected: String) {
        let baseline = engine.transliterate(roman)
        let detailed = engine.detailedCorrections(for: roman, limit: 8)
        let top = detailed.first { $0.text != baseline }
        #expect(top?.text == expected, "\(roman): \(detailed.map { "\($0.text)/\($0.source)/\($0.confidence.map(String.init) ?? "-")" })")
        if let top {
            #expect(top.source == DetailedCorrection.Source.transliteration)
            #expect(AutoInsertGate.shouldAutoInsert(
                baselineFrequency: engine.wordFrequency(baseline),
                correction: top,
                isProtected: false
            ), "\(roman) top \(top.text) source \(top.source) confidence \(top.confidence.map(String.init) ?? "-")")
        }
    }

    /// Deliberate Obadh spellings (a capital after the first letter, digits,
    /// symbols) never reach the learned channel, so they are never rewritten.
    @Test(arguments: ["TrYak", "kSh", "praNer", "12", ","])
    func deliberateInputNeverReachesTheLearnedChannel(roman: String) {
        let detailed = engine.detailedCorrections(for: roman, limit: 8)
        #expect(!detailed.contains { $0.source == DetailedCorrection.Source.transliteration })
    }

    /// A common word must never be overridden by any of its own candidates.
    @Test(arguments: ["amar", "tumi", "kemon", "bangla", "korchi", "ami"])
    func gateHoldsForCommonBaselines(roman: String) {
        let baseline = engine.transliterate(roman)
        let baselineFrequency = engine.wordFrequency(baseline)
        #expect(baselineFrequency > 0)
        for candidate in engine.detailedCorrections(for: roman, limit: 5)
        where candidate.text != baseline {
            #expect(!AutoInsertGate.shouldAutoInsert(
                baselineFrequency: baselineFrequency,
                correction: candidate,
                isProtected: false
            ))
        }
    }

    @Test func gateRespectsProtectedWords() {
        let correction = DetailedCorrection(
            text: "মানুষ",
            source: DetailedCorrection.Source.editDistance,
            editCost: 1,
            romanRepairCost: nil,
            frequency: 1_000_000
        )
        #expect(!AutoInsertGate.shouldAutoInsert(
            baselineFrequency: 0,
            correction: correction,
            isProtected: true
        ))
    }

    // MARK: - Candidate context scores (swipe typing)

    /// `obadh_autosuggest_score_candidates` through the bridge and the real
    /// model: one 10-byte record per candidate, in order, and a word the model
    /// has seen after the context costs less than one it has not.
    @Test func candidateScoresComeBackOnePerCandidateAndFollowTheContext() {
        func packed(_ words: [String]) -> [UInt8] {
            var bytes: [UInt8] = []
            func append(_ value: Int) { withUnsafeBytes(of: UInt32(value).littleEndian) { bytes.append(contentsOf: $0) } }
            append(words.count)
            for word in words {
                append(word.utf8.count)
                bytes.append(contentsOf: word.utf8)
            }
            return bytes
        }
        struct Record { let cost: UInt32, unigram: UInt32, order: UInt8, flags: UInt8 }
        func records(_ bytes: [UInt8]) -> [Record] {
            func word(_ offset: Int) -> UInt32 {
                UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8 | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
            }
            guard bytes.count >= 4, bytes.count == 4 + Int(word(0)) * 10 else { return [] }
            return (0..<Int(word(0))).map { index in
                let offset = 4 + index * 10
                return Record(cost: word(offset), unigram: word(offset + 4), order: bytes[offset + 8], flags: bytes[offset + 9])
            }
        }
        let words = ["খাই", "বাংলাদেশ", "অচেনাশব্দটি"]
        let scored = records(engine.autosuggestCandidateScores(packedCandidates: packed(words), after: "আমি ভাত "))
        #expect(scored.count == 3)
        guard scored.count == 3 else { return }
        // খাই is listed after "আমি ভাত"; the made-up word is not in the vocabulary.
        #expect(scored[0].order >= 2)
        #expect(scored[0].flags & 1 == 1)
        #expect(scored[2].order == 0)
        #expect(scored[2].flags & 1 == 0)
        #expect(scored[2].unigram == UInt32.max)
        // The fit after this context: খাই is likelier here than it is alone,
        // and likelier here than বাংলাদেশ.
        let alone = records(engine.autosuggestCandidateScores(packedCandidates: packed(words), after: "কখগ "))
        #expect(alone.count == 3)
        if alone.count == 3, alone[0].order > 0 { #expect(scored[0].cost < alone[0].cost) }
        if scored[1].order > 0 { #expect(scored[0].cost < scored[1].cost) }
        // An empty list and a damaged one.
        #expect(engine.autosuggestCandidateScores(packedCandidates: packed([]), after: "আমি ") == [0, 0, 0, 0])
        #expect(engine.autosuggestCandidateScores(packedCandidates: [5, 0, 0, 0, 1], after: "আমি ").isEmpty)
        #expect(engine.autosuggestCandidateScores(packedCandidates: [], after: "আমি ").isEmpty)
    }
}
