import SwipeEvaluation
import XCTest
@testable import ObadhKeyboardCore

/// Sentence context for swipe typing: obadh-lm's candidate scores, the
/// re-ranking they drive, and the look-back that may change the previous
/// swiped word. The accuracy these buy is measured by `swipe-eval sentences`
/// (docs/swipe-typing.md); these tests pin the mechanics.
final class SwipeContextTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let lexicon = Result {
        try SwipeLexicon(contentsOf: root.appendingPathComponent("Resources/ObadhModels/swipe/bn-swipe.bin"))
    }
    private let geometry = SwipeKeyboardGeometry.qwerty(width: 393, rowHeight: 54)

    private func straight(_ keys: String) -> [SwipePoint] {
        let centers = keys.utf8.map { geometry.centers[Int($0 - 97)] }
        var points = [SwipePoint(x: centers[0].x, y: centers[0].y, time: 0)]
        for index in 1..<centers.count {
            for step in 1...10 {
                let position = centers[index - 1] + (centers[index] - centers[index - 1]) * (Float(step) / 10)
                points.append(SwipePoint(x: position.x, y: position.y, time: Float(points.count) / 60))
            }
        }
        return points
    }

    private func candidate(_ text: String, _ score: Float, logFrequency: Float = 8) -> SwipeCandidate {
        SwipeCandidate(text: text, keys: "", score: score, logFrequency: logFrequency)
    }

    // MARK: Re-ranking

    func testTheFittedWeightsMatchTheMeasurementsAndFavourLikelyWords() {
        let rescorer = SwipeContextRescorer()
        XCTAssertEqual(rescorer.weights.count, SwipeContextRescorer.Feature.allCases.count)
        XCTAssertGreaterThan(rescorer.weights[SwipeContextRescorer.Feature.knownLogProbability.rawValue], 0)
        XCTAssertGreaterThan(SwipeContextWeights.lookBackMargin, 0)
        XCTAssertGreaterThanOrEqual(SwipeContextWeights.lookBackAlternatives, 2)
        // A word the model expects gains on one it finds unlikely here.
        let likely = rescorer.adjustment(logFrequency: 8, score: SwipeContextScore(logProbability: -2))
        let unlikely = rescorer.adjustment(logFrequency: 8, score: SwipeContextScore(logProbability: -12))
        XCTAssertGreaterThan(likely, unlikely)
        // A word the model does not know gains with the room the context
        // leaves for one, and less than a word it knows and expects.
        let open = rescorer.adjustment(logFrequency: 8, score: SwipeContextScore(logProbability: -3, known: false))
        let closed = rescorer.adjustment(logFrequency: 8, score: SwipeContextScore(logProbability: -9, known: false))
        XCTAssertGreaterThan(open, closed)
        XCTAssertGreaterThan(likely, open)
    }

    func testRescoringReordersKeepsEveryAskedCandidateAndPutsAForbiddenPairLast() {
        let rescorer = SwipeContextRescorer()
        let pool = [candidate("ক", 0), candidate("খ", -0.5), candidate("গ", -1), candidate("ঘ", -9)]
        let scores = [
            SwipeContextScore(logProbability: -9),
            SwipeContextScore(logProbability: -1),
            SwipeContextScore(logProbability: -0.25, suppressed: true)
        ]
        let ranked = rescorer.rescore(pool, scores: scores)
        // Only the three asked about come back.
        XCTAssertEqual(ranked.map(\.text), ["খ", "ক", "গ"])
        XCTAssertEqual(ranked.map(\.score), ranked.map(\.score).sorted(by: >))
        XCTAssertEqual(ranked.first?.logFrequency, 8)
        // With every weight at zero the decoder's order stands.
        let neutral = SwipeContextRescorer(
            weights: [Float](repeating: 0, count: SwipeContextRescorer.Feature.allCases.count), poolSize: 4)
        XCTAssertEqual(neutral.rescore(Array(pool.prefix(2)), scores: Array(scores.prefix(2))), Array(pool.prefix(2)))
    }

    func testAnEmptyFieldIsNotContext() {
        XCTAssertFalse(SwipeContextRescorer.hasContext(""))
        XCTAssertFalse(SwipeContextRescorer.hasContext(" \n"))
        XCTAssertTrue(SwipeContextRescorer.hasContext("আমি "))
        XCTAssertTrue(SwipeContextRescorer.hasContext("আমি যাই। "))
    }

    func testASwipeInAnEmptyFieldIsReadByTheDecoderAlone() throws {
        let decoder = SwipeDecoder(lexicon: try Self.lexicon.get())
        var random = SwipeRandom(seed: 11)
        let synthesizer = SwipeTraceSynthesizer()
        for keys in ["ami", "kore", "ada", "bhalo", "manush"] {
            let trace = synthesizer.trace(for: keys, geometry: geometry, random: &random)
            let plain = decoder.decode(trace, geometry: geometry, limit: 4)
            for before in ["", "  "] {
                let reading = SwipeLookBack.read(
                    decoder.decode(trace, geometry: geometry, limit: 32), limit: 4, before: before, previous: nil,
                    scores: { _, _ in XCTFail("the model must not be asked"); return nil })
                XCTAssertEqual(reading.candidates, plain)
                XCTAssertNil(reading.revisedPrevious)
            }
            // A model with no answer leaves the decoder's order too.
            let unanswered = SwipeLookBack.read(
                decoder.decode(trace, geometry: geometry, limit: 32), limit: 4, before: "আমি ", previous: nil,
                scores: { _, _ in nil })
            XCTAssertEqual(unanswered.candidates, plain)
        }
    }

    func testContextIsAskedAboutTheDecodersPoolWithTheWholeTextBeforeTheCursor() throws {
        // The engine reads its own window of the text, the one its session is
        // kept in step with; the swipe passes all of it.
        let decoder = SwipeDecoder(lexicon: try Self.lexicon.get())
        let long = String(repeating: "আমি ", count: 200)
        var asked: [(Int, String)] = []
        let reading = SwipeLookBack.read(
            decoder.decode(straight("kore"), geometry: geometry, limit: 96), limit: 4, before: long, previous: nil,
            scores: { words, before in
                asked.append((words.count, before))
                return words.map { _ in SwipeContextScore(logProbability: -1) }
            })
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked[0].0, SwipeContextWeights.poolSize)
        XCTAssertEqual(asked[0].1, long)
        XCTAssertEqual(reading.candidates.count, 4)
        XCTAssertEqual(reading.readings.count, SwipeContextWeights.lookBackAlternatives)
        XCTAssertEqual(reading.readings, Array(reading.candidates.prefix(reading.readings.count)))
    }

    // MARK: Look-back

    func testLookBackNeedsAnotherReadingToWinThePairByTheMargin() {
        let previous = [candidate("ক", 0), candidate("খ", -1), candidate("গ", -2)]
        func following(_ scores: Float...) -> [[SwipeCandidate]] { scores.map { [candidate("চ", $0), candidate("ছ", $0 - 20)] } }
        // The second reading makes the next swipe 5 likelier and starts 1 behind: 4 ahead.
        XCTAssertEqual(SwipeLookBack.revision(previous: previous, following: following(0, 5, 0), margin: 3), 1)
        XCTAssertNil(SwipeLookBack.revision(previous: previous, following: following(0, 5, 0), margin: 4.5))
        // The best of several wins.
        XCTAssertEqual(SwipeLookBack.revision(previous: previous, following: following(0, 5, 9), margin: 3), 2)
        // The written word is kept when it is the best, or nothing else is weighed.
        XCTAssertNil(SwipeLookBack.revision(previous: previous, following: following(3, 0, 0), margin: 0))
        XCTAssertNil(SwipeLookBack.revision(previous: previous, following: following(0), margin: 0))
        XCTAssertNil(SwipeLookBack.revision(previous: [], following: [], margin: 0))
        // Never more readings weighed than the previous swipe kept.
        XCTAssertNil(SwipeLookBack.revision(previous: [candidate("ক", 0)], following: following(0, 9), margin: 0))
    }

    func testLookBackSumsOverTheNextSwipesReadings() {
        let previous = [candidate("ক", 0), candidate("খ", 0)]
        // Two equally good readings after খ outweigh one after ক by ln 2.
        let following = [[candidate("চ", 0)], [candidate("চ", 0), candidate("ছ", 0)]]
        XCTAssertEqual(SwipeLookBack.revision(previous: previous, following: following, margin: 0.6), 1)
        XCTAssertNil(SwipeLookBack.revision(previous: previous, following: following, margin: 0.8))
    }

    func testOnlyAnUntouchedSwipedWordIsOfferedForLookBack() throws {
        let readings = [candidate("কাল", 0), candidate("কাজ", -1), candidate("কাক", -2)]
        let commit = SwipeCommit(word: "কাল", alternatives: ["কাজ", "কাক"], readings: readings,
                                 contextBefore: "আমি", insertsSpaces: true)
        XCTAssertEqual(commit.inserted, " কাল ")
        let state = try XCTUnwrap(commit.lookBack(contextBefore: "আমি কাল "))
        XCTAssertEqual(state.readings, readings)
        XCTAssertEqual(state.contexts, ["আমি কাল ", "আমি কাজ ", "আমি কাক "])
        // The document moved on, lost its space, or cannot be read.
        XCTAssertNil(commit.lookBack(contextBefore: "আমি কাল ক"))
        XCTAssertNil(commit.lookBack(contextBefore: "আমি কাল"))
        XCTAssertNil(commit.lookBack(contextBefore: nil))
        // A reading the user chose is theirs.
        XCTAssertNil(commit.replacing(with: "কাজ").lookBack(contextBefore: "আমি কাজ "))
        // A field without automatic spaces, a lone reading, readings of another word.
        XCTAssertNil(SwipeCommit(word: "কাল", alternatives: [], readings: readings, contextBefore: "", insertsSpaces: false)
            .lookBack(contextBefore: "কাল"))
        XCTAssertNil(SwipeCommit(word: "কাল", alternatives: [], readings: [readings[0]], contextBefore: "", insertsSpaces: true)
            .lookBack(contextBefore: "কাল "))
        XCTAssertTrue(SwipeCommit(word: "কাজ", alternatives: [], readings: readings, contextBefore: "", insertsSpaces: true)
            .readings.isEmpty)
        // At the start of the text there is no space before the word.
        let first = SwipeCommit(word: "কাল", alternatives: [], readings: readings, contextBefore: "", insertsSpaces: true)
        XCTAssertEqual(first.lookBack(contextBefore: "কাল ")?.contexts, ["কাল ", "কাজ ", "কাক "])
    }

    func testTheNextSwipeChangesThePreviousWordOnlyWhenItIsClearlyBetter() throws {
        let decoder = SwipeDecoder(lexicon: try Self.lexicon.get())
        let state = SwipeLookBackState(
            readings: [candidate("কাল", 0), candidate("কাজ", -0.5)],
            contexts: ["আমি কাল ", "আমি কাজ "])
        let pool = decoder.decode(straight("kori"), geometry: geometry, limit: 32)
        let word = try XCTUnwrap(pool.first?.text)
        // The model has seen the swiped word only after the other reading.
        func scores(strength: Float) -> SwipeLookBack.ContextScores {
            { words, before in
                words.map { candidate in
                    before.hasSuffix("কাজ ") && candidate == word
                        ? SwipeContextScore(logProbability: -0.5)
                        : SwipeContextScore(logProbability: -0.5 - strength)
                }
            }
        }
        let strong = SwipeLookBack.read(
            pool, limit: 3, before: "আমি কাল ", previous: state,
            scores: scores(strength: 20))
        XCTAssertEqual(strong.revisedPrevious, "কাজ")
        XCTAssertEqual(strong.candidates.first?.text, word)
        let weak = SwipeLookBack.read(
            pool, limit: 3, before: "আমি কাল ", previous: state,
            scores: scores(strength: 1))
        XCTAssertNil(weak.revisedPrevious)
        // Without a previous swipe nothing is reconsidered.
        let alone = SwipeLookBack.read(
            pool, limit: 3, before: "আমি কাল ", previous: nil,
            scores: scores(strength: 20))
        XCTAssertNil(alone.revisedPrevious)
    }

    // MARK: Preparing contexts

    func testPreparationCoversExactlyTheContextsAReadAsksAboutWithTheSwipesOwnLast() {
        let pool = (0..<40).map { candidate("শব্দ\($0)", -Float($0)) }
        let readings = [candidate("কাল", 0), candidate("কাজ", -0.5), candidate("কাচ", -1), candidate("কাক", -2)]
        func state(_ readings: [SwipeCandidate], _ contexts: [String]) -> SwipeLookBackState {
            SwipeLookBackState(readings: readings, contexts: contexts)
        }
        let cases: [(before: String, previous: SwipeLookBackState?)] = [
            ("", nil),
            ("   ", nil),
            ("আমি ", nil),
            ("আমি কাল ", state(readings, readings.map { "আমি \($0.text) " })),
            ("আমি কাল ", state(Array(readings.prefix(1)), ["আমি কাল "])),
            ("আমি কাল ", state(readings, ["আমি কাল "])),
            ("আমি কাল ", state(Array(readings.prefix(2)), ["আমি কাল ", " "])),
            ("", state(Array(readings.prefix(2)), ["কাল ", "কাজ "])),
        ]
        for (before, previous) in cases {
            var asked: [String] = []
            _ = SwipeLookBack.read(pool, limit: 3, before: before, previous: previous) { words, text in
                asked.append(text)
                return words.map { _ in SwipeContextScore(logProbability: -5) }
            }
            XCTAssertEqual(SwipeLookBack.askedContexts(before: before, previous: previous), asked, before)
            let order = SwipeLookBack.preparationOrder(before: before, previous: previous)
            XCTAssertEqual(order.sorted(), asked.sorted(), before)
            if SwipeContextRescorer.hasContext(before) {
                XCTAssertEqual(order.last, before)
            }
        }
    }

    func testEveryContextAFingerUpAsksAboutFitsWhatTheEngineKeeps() {
        // The engine keeps the context it holds and the last four it left
        // (obadh_engine 1.0.1, KEPT_CONTEXTS). At finger-up the swipe's own
        // context is held and joins the kept ones when the first look-back
        // context is asked, so the look-back contexts and it must fit in four.
        XCTAssertLessThanOrEqual(SwipeContextWeights.lookBackAlternatives, 4)
    }
}
