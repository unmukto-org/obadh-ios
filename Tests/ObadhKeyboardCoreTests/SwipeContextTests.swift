import SwipeEvaluation
import XCTest
@testable import ObadhKeyboardCore

/// Sentence context for swipe typing: the engine's candidate scores, the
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

    // MARK: The engine's wire format

    func testCandidatesArePackedAsTheEngineReadsStringLists() {
        XCTAssertEqual(SwipeContextScore.pack([]), [0, 0, 0, 0])
        XCTAssertEqual(SwipeContextScore.pack(["ab", "", "ক"]),
                       [3, 0, 0, 0, 2, 0, 0, 0, 97, 98, 0, 0, 0, 0, 3, 0, 0, 0, 0xE0, 0xA6, 0x95])
    }

    func testScoreRecordsAreReadAndAnythingElseIsRefused() {
        let bytes: [UInt8] = [
            2, 0, 0, 0,
            0x2C, 0x01, 0, 0, 0xFF, 0xFF, 0xFF, 0xFF, 3, 1,
            0x84, 0x03, 0, 0, 0x90, 0x01, 0, 0, 0, 3
        ]
        XCTAssertEqual(SwipeContextScore.parse(bytes, count: 2), [
            SwipeContextScore(cost: 300, unigramCost: nil, order: 3, inVocabulary: true, suppressed: false),
            SwipeContextScore(cost: 900, unigramCost: 400, order: 0, inVocabulary: true, suppressed: true)
        ])
        XCTAssertNil(SwipeContextScore.parse(bytes, count: 3))
        XCTAssertNil(SwipeContextScore.parse(Array(bytes.dropLast()), count: 2))
        XCTAssertNil(SwipeContextScore.parse([], count: 0))
        XCTAssertEqual(SwipeContextScore.parse([0, 0, 0, 0], count: 0), [])
    }

    // MARK: Re-ranking

    func testTheFittedWeightsMatchTheMeasurementsAndFavourLikelyWords() {
        let rescorer = SwipeContextRescorer()
        XCTAssertEqual(rescorer.weights.count, SwipeContextRescorer.Feature.allCases.count)
        XCTAssertGreaterThan(rescorer.weights[SwipeContextRescorer.Feature.listedLogProbability.rawValue], 0)
        XCTAssertGreaterThan(SwipeContextWeights.lookBackMargin, 0)
        XCTAssertGreaterThanOrEqual(SwipeContextWeights.lookBackAlternatives, 2)
        // A word the model expects gains on one it has never seen here.
        let likely = rescorer.adjustment(logFrequency: 8, score: SwipeContextScore(cost: 2048, order: 2))
        let unlikely = rescorer.adjustment(logFrequency: 8, score: SwipeContextScore(cost: 6 * 2048, order: 2))
        let unlisted = rescorer.adjustment(logFrequency: 8, score: SwipeContextScore(cost: 4096, order: 0))
        XCTAssertGreaterThan(likely, unlikely)
        XCTAssertGreaterThan(likely, unlisted)
    }

    func testRescoringReordersKeepsEveryAskedCandidateAndPutsAForbiddenPairLast() {
        let rescorer = SwipeContextRescorer()
        let pool = [candidate("ক", 0), candidate("খ", -0.5), candidate("গ", -1), candidate("ঘ", -9)]
        let scores = [
            SwipeContextScore(cost: 9 * 2048, order: 1),
            SwipeContextScore(cost: 2048, order: 3),
            SwipeContextScore(cost: 512, order: 4, suppressed: true)
        ]
        let ranked = rescorer.rescore(pool, scores: scores)
        // Only the three asked about come back.
        XCTAssertEqual(ranked.map(\.text), ["খ", "ক", "গ"])
        XCTAssertEqual(ranked.map(\.score), ranked.map(\.score).sorted(by: >))
        XCTAssertEqual(ranked.first?.logFrequency, 8)
        // With every weight at zero the decoder's order stands.
        let neutral = SwipeContextRescorer(weights: [Float](repeating: 0, count: 9), poolSize: 4)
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

    func testContextIsAskedAboutTheDecodersPoolAndOnlyTheEndOfALongText() throws {
        let decoder = SwipeDecoder(lexicon: try Self.lexicon.get())
        let long = String(repeating: "আমি ", count: 200)
        var asked: [(Int, Int)] = []
        let reading = SwipeLookBack.read(
            decoder.decode(straight("kore"), geometry: geometry, limit: 96), limit: 4, before: long, previous: nil,
            scores: { words, before in
                asked.append((words.count, before.count))
                return words.map { _ in SwipeContextScore(cost: 2048, order: 1) }
            })
        XCTAssertEqual(asked.count, 1)
        XCTAssertEqual(asked[0].0, SwipeContextWeights.poolSize)
        XCTAssertEqual(asked[0].1, SwipeLookBack.contextLength)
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
        func scores(strength: UInt32) -> SwipeLookBack.ContextScores {
            { words, before in
                words.map { candidate in
                    before.hasSuffix("কাজ ") && candidate == word
                        ? SwipeContextScore(cost: 1024, order: 3)
                        : SwipeContextScore(cost: 1024 + strength, order: 3)
                }
            }
        }
        let strong = SwipeLookBack.read(
            pool, limit: 3, before: "আমি কাল ", previous: state,
            scores: scores(strength: 20 * 2048))
        XCTAssertEqual(strong.revisedPrevious, "কাজ")
        XCTAssertEqual(strong.candidates.first?.text, word)
        let weak = SwipeLookBack.read(
            pool, limit: 3, before: "আমি কাল ", previous: state,
            scores: scores(strength: 2048))
        XCTAssertNil(weak.revisedPrevious)
        // Without a previous swipe nothing is reconsidered.
        let alone = SwipeLookBack.read(
            pool, limit: 3, before: "আমি কাল ", previous: nil,
            scores: scores(strength: 20 * 2048))
        XCTAssertNil(alone.revisedPrevious)
    }
}
