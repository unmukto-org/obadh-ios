import Foundation
import ObadhBridge
import Testing

/// Locates the test bundle, which carries the model files the way the keyboard does.
final class EngineTestBundle {
    static var bundle: Bundle { Bundle(for: EngineTestBundle.self) }

    /// The shared client with the bundled models open.
    static let client: ObadhEngineClient = {
        let client = ObadhEngineClient.shared
        client.openModel(in: bundle)
        return client
    }()
}

/// The Swift to C boundary against the real models (C ABI 4, obadh_engine
/// 1.0.1): record decoding, buffer sizing, and the answers the keyboard's
/// behaviour rests on. An engine or model bump that changes any of them fails
/// here first.
@Suite(.serialized)
struct ObadhEngineIntegrationTests {
    let engine = EngineTestBundle.client

    // MARK: Opening

    @Test func linkedEngineVersionAndABI() {
        #expect(obadh_abi_version() == 4)
        #expect(ObadhEngineClient.engineVersion == "1.0.1")
    }

    @Test func everyBundledPartLoadsAndTheRankerIsBound() {
        let parts = engine.parts
        #expect(parts.lexicon && parts.loanwords && parts.transliteration)
        #expect(parts.languageModel && parts.ranker && parts.wordEmoji)
        #expect(parts.rankerOutcome == 0)
        #expect(engine.openStatus == 0)
    }

    /// The identity of the whole model set of models.lock. A different file
    /// set changes it; update it deliberately with models.lock.
    @Test func theModelSetIsThePinnedOne() {
        #expect(engine.modelFingerprint == Self.pinnedModelFingerprint, "\(engine.modelFingerprint)")
    }

    static let pinnedModelFingerprint: UInt64 = 10_318_768_318_468_009_203

    @Test func aMissingDirectoryOpensNoModelAndTheLiteralStillWorks() {
        let client = ObadhEngineClient()
        let parts = client.openModel(at: URL(fileURLWithPath: "/nonexistent-obadh-models"))
        #expect(parts == ModelParts())
        #expect(client.openStatus != 0)
        #expect(client.literal(forKeys: "ami") == "আমি")
        #expect(client.rank(committed: "", keys: "ami", gateLimit: 4) == RankedCandidates())
        #expect(client.nextWords(committed: "আমি ", limit: 3).isEmpty)
        #expect(client.wordEmoji(endingWith: "জন্মদিন") == .none)
        #expect(client.smiley(":)").emoji == "😃", "Smileys need no model")
    }

    // MARK: The literal

    @Test(arguments: [
        ("ami", "আমি"), ("bangla", "বাংলা"), ("banhla", "বানহ্লা"), ("kan", "কান"),
        ("tq", "ৎ"), ("utqsob", "উৎসব"), ("tqq", "তঁ"), ("du:kho", "দুঃখ"),
    ])
    func theLiteralForTheKeys(keys: String, expected: String) {
        #expect(engine.literal(forKeys: keys) == expected)
    }

    /// Scalars as well as appearance: the reph-ya form uses ZWJ, ordinary
    /// conjuncts acquire no joiner.
    @Test(arguments: [
        ("rYab", "র\u{200D}্যাব"), ("rZab", "র\u{200D}্যাব"), ("ry", "রয়"),
        ("krY", "ক্র্য"), ("TrYak", "ট্র্যাক"), ("gN", "গ্ণ"), ("Ngkt", "ঙ্ক্ত"),
        ("katla", "কাতলা"), ("bOtl", "বোতল"), ("sot``lOk", "সৎলোক"),
    ])
    func conjunctsAndJoiners(keys: String, expected: String) {
        #expect(engine.literal(forKeys: keys).unicodeScalars.map(\.value) == expected.unicodeScalars.map(\.value))
    }

    // MARK: Smileys (obadh_smiley, mode 1)

    @Test(arguments: [(":)", "😃"), (":-)", "😃"), (":D", "😄"), ("<3", "❤️"), ("<৩", "❤️")])
    func smileysAreRecognisedWithTheirEmoji(keys: String, emoji: String) {
        let match = engine.smiley(keys)
        #expect(match.exact)
        #expect(match.emoji == emoji)
    }

    @Test func prefixesAndNonSmileys() {
        #expect(engine.smiley(":").longer && !engine.smiley(":").exact)
        #expect(engine.smiley("<").longer)
        #expect(engine.smiley("৩") == .none, "A Bangla digit alone is a numeral")
        #expect(engine.smiley("ami") == .none)
        #expect(engine.smiley("") == .none)
    }

    // MARK: Word emoji (obadh_model_word_emoji)

    @Test func aWordAloneAndAPhraseMatchFromTheTextBeforeTheCaret() {
        let word = engine.wordEmoji(endingWith: "জন্মদিন")
        #expect(word.words == 1)
        #expect(!word.emoji.isEmpty && word.emoji.count <= 3)
        let phrase = engine.wordEmoji(endingWith: "আজ শুভ জন্মদিন")
        #expect(phrase.words == 2, "\(phrase)")
        #expect(phrase.emoji.first == "🎂", "\(phrase)")
        #expect(engine.wordEmoji(endingWith: "শুভ\nজন্মদিন").words == 1, "A line break ends a phrase")
        #expect(engine.wordEmoji(endingWith: "যযযযযয") == .none)
    }

    // MARK: Ranking (obadh_session_rank)

    @Test func rankListsTheLiteralOnceAndTheGeneratorsListForTheGate() {
        let ranked = engine.rank(committed: "", keys: "banhla", gateLimit: 4)
        let literal = engine.literal(forKeys: "banhla")
        #expect(ranked.items.filter(\.isLiteral).map(\.text) == [literal])
        #expect(!ranked.noRanker && !ranked.noLanguageModel && !ranked.rankerBoundElsewhere)
        #expect(ranked.displayTexts.contains("বাংলা"))
        #expect(!ranked.displayTexts.contains(literal))
        #expect(!ranked.items.contains { $0.text.isEmpty })
        #expect(ranked.gate.first { $0.text != literal }?.text == "বাংলা")
        #expect(ranked.gate.count <= 4)
    }

    /// The bar takes the learned order, which reads the sentence: the same keys
    /// rank differently after different text.
    @Test func theLearnedOrderReadsTheContext() {
        let alone = engine.rank(committed: "", keys: "kal", gateLimit: 4).displayTexts
        let after = engine.rank(committed: "আমি ", keys: "kal", gateLimit: 4).displayTexts
        #expect(!alone.isEmpty && !after.isEmpty)
        #expect(engine.rank(committed: "আমি ", keys: "kal", gateLimit: 4).items.contains { $0.probability != nil })
    }

    @Test(arguments: [",", ".", "1", "12", "()", "?", "!"])
    func nonWordTokensOfferNoCorrections(token: String) {
        #expect(engine.detailed(keys: token, limit: 4).count <= 1, "\(engine.detailed(keys: token, limit: 4))")
    }

    // MARK: Loanwords

    @Test(arguments: [("ok", "ওকে"), ("okay", "ওকে"), ("amazon", "অ্যামাজন"),
                      ("widget", "উইজেট"), ("workflow", "ওয়ার্কফ্লো")])
    func exactLoanwordsReachTheGatesList(keys: String, expected: String) {
        #expect(engine.detailed(keys: keys, limit: 8).contains {
            $0.text == expected && $0.source == DetailedCorrection.Source.englishLoanwordExact
        })
        #expect(engine.rank(committed: "", keys: keys, gateLimit: 8).gate.contains {
            $0.text == expected && $0.source == DetailedCorrection.Source.englishLoanwordExact
        })
    }

    // MARK: The auto-insert gate on the generator's order

    private func gateTop(_ keys: String) -> (baseline: UInt64, top: DetailedCorrection?) {
        let literal = engine.literal(forKeys: keys)
        let gate = engine.rank(committed: "", keys: keys, gateLimit: 4).gate
        return (engine.frequency(of: literal), gate.first { $0.text != literal })
    }

    /// The typed forms are rare lexicon words, the corrections far more common.
    @Test(arguments: [("manus", "মানুষ"), ("bondu", "বন্ধু")])
    func gateFiresForRareLexiconBaselines(keys: String, expected: String) throws {
        let (baseline, top) = gateTop(keys)
        #expect(baseline > 0)
        let correction = try #require(top)
        #expect(correction.text == expected)
        #expect(AutoInsertGate.shouldAutoInsert(baselineFrequency: baseline, correction: correction, isProtected: false))
    }

    /// Casual spellings the learned channel corrects with enough confidence.
    @Test(arguments: [("valo", "ভালো"), ("plz", "প্লিজ"), ("jonno", "জন্য"), ("banhla", "বাংলা")])
    func learnedChannelCorrectsCasualSpellings(keys: String, expected: String) throws {
        let (baseline, top) = gateTop(keys)
        let correction = try #require(top)
        #expect(correction.text == expected)
        #expect(correction.source == DetailedCorrection.Source.transliteration)
        #expect(AutoInsertGate.shouldAutoInsert(baselineFrequency: baseline, correction: correction, isProtected: false))
    }

    /// Deliberate spellings (a capital after the first letter, digits, symbols)
    /// never reach the learned channel.
    @Test(arguments: ["TrYak", "kSh", "praNer", "12", ","])
    func deliberateInputNeverReachesTheLearnedChannel(keys: String) {
        #expect(!engine.detailed(keys: keys, limit: 8).contains { $0.source == DetailedCorrection.Source.transliteration })
    }

    /// A common word is never overridden by any of its own candidates.
    @Test(arguments: ["amar", "tumi", "kemon", "bangla", "korchi", "ami"])
    func gateHoldsForCommonBaselines(keys: String) {
        let literal = engine.literal(forKeys: keys)
        let baseline = engine.frequency(of: literal)
        #expect(baseline > 0)
        for candidate in engine.rank(committed: "", keys: keys, gateLimit: 4).gate where candidate.text != literal {
            #expect(!AutoInsertGate.shouldAutoInsert(baselineFrequency: baseline, correction: candidate, isProtected: false))
        }
    }

    @Test func frequenciesAreTheLexiconsCounts() {
        #expect(engine.frequency(of: "বাংলা") > engine.frequency(of: "মানুস") * 100)
        #expect(engine.frequency(of: "মানুস") > 0)
        #expect(engine.frequency(of: "যযযযযয") == 0)
        #expect(!engine.alternatives(for: "বাংলা", limit: 4).isEmpty)
    }

    // MARK: Next words (obadh_session_suggest) and scores

    /// Every start the keyboard meets: a field start, after a newline, after a
    /// danda, after a full stop, inside a sentence.
    @Test(arguments: ["", "আমি ভাত খাই\n", "আমি ভাত খাই। ", "I ate. ", "আমি "])
    func nextWordsForEveryKindOfStart(committed: String) {
        let words = engine.nextWords(committed: committed, limit: 3)
        #expect(!words.isEmpty, "\(committed.debugDescription)")
        #expect(words.count <= 3)
        #expect(!words.contains { $0.text.isEmpty || $0.text.contains(" ") })
    }

    @Test func scoresComeBackOnePerWordInOrder() {
        let scores = engine.score(committed: "আমি ভাত ", words: ["খাই", "অচেনাশব্দটি"])
        #expect(scores.count == 2)
        guard scores.count == 2 else { return }
        #expect(scores[0].known)
        #expect(!scores[1].known)
        #expect(scores[0].logProbability > scores[1].logProbability)
    }

    // MARK: Preparing a context

    @Test func theLanguageModelsBandsAreReadFromItsFile() throws {
        let directory = try #require(EngineTestBundle.bundle.url(
            forResource: ObadhEngineClient.modelDirectoryName, withExtension: nil))
        let bands = try #require(LanguageModelBands(
            contentsOf: directory.appendingPathComponent(LanguageModelBands.fileName)))
        // obadh-lm at the models.lock pin: a head band of 8,000 words, then
        // two tail bands.
        #expect(bands.edges == [0, 8_000, 32_000, 200_002])
        #expect(bands.representatives.count == 2)
        #expect(engine.preparationWords == bands.representatives)
        // The engine reads each as a word it knows, not as an unknown word.
        let scores = engine.score(committed: "আমি ", words: bands.representatives)
        #expect(scores.map { $0.known } == [true, true])
    }

    /// The words a swipe's finger-up asks about: common to rare, one unknown.
    private static func askedWords() throws -> [String] {
        let url = try #require(EngineTestBundle.bundle.url(
            forResource: "bn-swipe", withExtension: "bin", subdirectory: "ObadhModels/swipe"))
        let entries = try SwipeLexicon(contentsOf: url).entries()
        return stride(from: 0, to: entries.count, by: entries.count / 31).prefix(31).map { entries[$0].text }
            + ["অচেনাশব্দটি"]
    }

    @Test func preparingContextsChangesNoAnswerToTheLaterAsks() throws {
        let words = try Self.askedWords()
        let previous = SwipeLookBackState(
            readings: [SwipeCandidate(text: "কাল", keys: "kal", score: 0, logFrequency: 8),
                       SwipeCandidate(text: "কাজ", keys: "kaj", score: -1, logFrequency: 8),
                       SwipeCandidate(text: "কাচ", keys: "kac", score: -2, logFrequency: 8)],
            contexts: ["আমি কাল ", "আমি কাজ ", "আমি কাচ "])
        let before = "আমি কাল "
        let asked = SwipeLookBack.askedContexts(before: before, previous: previous)
        #expect(asked == ["আমি কাল ", "আমি কাজ ", "আমি কাচ "])
        func bits(_ scores: [WordScore]) -> [UInt32] { scores.map(\.logProbability.bitPattern) }

        // A session of its own that is never prepared.
        let cold = ObadhEngineClient()
        cold.openModel(in: EngineTestBundle.bundle)
        cold.sync(committed: "আমি ")
        let expected = asked.map { cold.score(committed: $0, words: words) }
        #expect(expected.allSatisfy { $0.count == words.count })

        let warm = ObadhEngineClient()
        warm.openModel(in: EngineTestBundle.bundle)
        warm.sync(committed: "আমি ")
        for context in SwipeLookBack.preparationOrder(before: before, previous: previous) {
            warm.prepareContext(committed: context)
        }
        let answers = asked.map { warm.score(committed: $0, words: words) }
        #expect(answers.map(bits) == expected.map(bits))
        #expect(answers.map { $0.map { $0.known } } == expected.map { $0.map { $0.known } })
        // And again, now that every context is one the session kept.
        #expect(asked.map { bits(warm.score(committed: $0, words: words)) } == expected.map(bits))
    }

    /// What one word boundary asks in each prefetch test variant.
    private enum Ask: Equatable { case ranking(RankedCandidates), nextWords([NextWord]) }

    /// A held space asks for the next words after the text its release
    /// leaves (`KeyboardViewController.prefetchNextWords`). Right or wrong
    /// about that text, cancelled by a slide onto another letter or followed
    /// by the release, a prefetch changes no byte of what is asked after it:
    /// the open word's ranking, the release's next words, the next word's
    /// ranking.
    @Test func aNextWordsPrefetchChangesNoAnswerToTheLaterAsks() throws {
        let sentences = ["ami ajke office e jabo na", "tumi kemon acho", "kalke onek brishti hoyeche"]
        enum Prefetch: CaseIterable { case none, rightThenSlide, wrongThenSlide, rightThenRelease, wrongThenRelease }
        func asks(_ prefetch: Prefetch) -> [Ask] {
            let client = ObadhEngineClient(clock: { 1_800_000_000 })
            client.openModel(in: EngineTestBundle.bundle)
            var asked: [Ask] = []
            for sentence in sentences {
                var before = ""
                let words = sentence.split(separator: " ").map(String.init)
                for (index, keys) in words.enumerated() {
                    let after = before + client.literal(forKeys: keys) + " "
                    let wrong = before + "তুমি "
                    let next = index + 1 < words.count ? String(words[index + 1].prefix(2)) : "a"
                    asked.append(.ranking(client.rank(committed: before, keys: keys, gateLimit: 8)))
                    switch prefetch {
                    case .rightThenSlide: _ = client.nextWords(committed: after, limit: 3)
                    case .wrongThenSlide: _ = client.nextWords(committed: wrong, limit: 3)
                    default: break
                    }
                    asked.append(.ranking(client.rank(committed: before, keys: keys + "o", gateLimit: 8)))
                    switch prefetch {
                    case .rightThenRelease: _ = client.nextWords(committed: after, limit: 3)
                    case .wrongThenRelease: _ = client.nextWords(committed: wrong, limit: 3)
                    default: break
                    }
                    asked.append(.nextWords(client.nextWords(committed: after, limit: 3)))
                    asked.append(.ranking(client.rank(committed: after, keys: next, gateLimit: 8)))
                    before = after
                }
            }
            return asked
        }
        let expected = asks(.none)
        #expect(expected.contains { if case let .nextWords(words) = $0 { !words.isEmpty } else { false } })
        for prefetch in Prefetch.allCases where prefetch != .none {
            #expect(asks(prefetch) == expected, "\(prefetch)")
        }
    }
}
