import CoreGraphics
import CryptoKit
import SwipeEvaluation
import XCTest
@testable import ObadhKeyboardCore

/// The swipe decoder against the vocabulary the keyboard ships, with generated
/// finger paths. The generator is fitted to recordings of people; what it can
/// and cannot stand in for is set out in docs/swipe-typing.md.
final class SwipeDecoderTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private static let lexiconURL = root.appendingPathComponent("Resources/ObadhModels/swipe/bn-swipe.bin")
    private static let lexicon = Result { try SwipeLexicon(contentsOf: lexiconURL) }

    /// An iPhone-sized letter block: 393 pt wide, rows 54 pt apart.
    private let geometry = SwipeKeyboardGeometry.qwerty(width: 393, rowHeight: 54)

    private func decoder() throws -> SwipeDecoder { SwipeDecoder(lexicon: try Self.lexicon.get()) }

    /// A finger drawn straight from key centre to key centre.
    private func straight(_ keys: String, geometry: SwipeKeyboardGeometry) -> [SwipePoint] {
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

    func testTheShippedVocabularyMatchesItsRecordedChecksumAndEnginePin() throws {
        let data = try Data(contentsOf: Self.lexiconURL)
        let metadataURL = Self.lexiconURL.deletingPathExtension().appendingPathExtension("json")
        let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: metadataURL)) as? [String: Any])
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        XCTAssertEqual(metadata["sha256"] as? String, digest, "Rebuild the metadata with the vocabulary")
        XCTAssertEqual(metadata["bytes"] as? Int, data.count)
        XCTAssertEqual(metadata["engine"] as? String, "1.0.1", "Regenerate the swipe vocabulary for a new engine")
        // The vocabulary is derived from the engine's lexicon; a new lexicon
        // without a new vocabulary would swipe words the engine no longer has.
        // models.lock pins the bn.fst the keyboard ships.
        let lock = try String(contentsOf: Self.root.appendingPathComponent("models.lock"), encoding: .utf8)
        let pinned = try XCTUnwrap(lock.split(separator: "\n")
            .map { $0.split(whereSeparator: \.isWhitespace) }
            .first { $0.first == "bn.fst" }?[2])
        XCTAssertEqual(metadata["source_fst_sha256"] as? String, String(pinned),
                       "bn.fst changed; regenerate the swipe vocabulary")
        let lexicon = try Self.lexicon.get()
        XCTAssertEqual(metadata["entries"] as? Int, lexicon.entryCount)
        XCTAssertGreaterThan(lexicon.entryCount, 60_000)
    }

    func testEveryEntryIsALowerCaseRomanPathToBengaliText() throws {
        for entry in try Self.lexicon.get().entries() {
            XCTAssertGreaterThanOrEqual(entry.keys.count, 2)
            XCTAssertTrue(entry.keys.utf8.allSatisfy { $0 >= 97 && $0 <= 122 })
            XCTAssertTrue(entry.text.unicodeScalars.allSatisfy { (0x0980...0x09FF).contains($0.value) }, entry.text)
            XCTAssertGreaterThan(entry.logFrequency, 0)
        }
    }

    func testDamagedVocabulariesAreRejectedInsteadOfRead() throws {
        let data = try Data(contentsOf: Self.lexiconURL)
        XCTAssertThrowsError(try SwipeLexicon(data: Data()))
        XCTAssertThrowsError(try SwipeLexicon(data: data.prefix(4000)))
        XCTAssertThrowsError(try SwipeLexicon(data: data.dropLast(1)))
        var wrongMagic = data
        wrongMagic[0] = 0
        XCTAssertThrowsError(try SwipeLexicon(data: wrongMagic))
        // A bucket table that points past the entries.
        var wild = data
        wild.replaceSubrange(16..<20, with: [0xFF, 0xFF, 0xFF, 0x7F])
        XCTAssertThrowsError(try SwipeLexicon(data: wild))
    }

    func testCleanPathsOfCommonWordsDecodeToThoseWords() throws {
        let decoder = try decoder()
        let words = [
            ("ami", "আমি"), ("tumi", "তুমি"), ("bhalo", "ভালো"), ("valo", "ভালো"), ("kore", "করে"),
            ("theke", "থেকে"), ("bangladesh", "বাংলাদেশ"), ("kintu", "কিন্তু"), ("somoy", "সময়"),
            ("manush", "মানুষ"), ("ekoti", "একটি"), ("prothom", "প্রথম"), ("hoyeche", "হয়েছে")
        ]
        for (keys, expected) in words {
            let candidates = decoder.decode(straight(keys, geometry: geometry), geometry: geometry)
            XCTAssertEqual(candidates.first?.text, expected, "\(keys) → \(candidates.map(\.text))")
        }
    }

    func testTheSameSwipeDecodesTheSameOnASmallAndALargeKeyboard() throws {
        let decoder = try decoder()
        for geometry in [SwipeKeyboardGeometry.qwerty(width: 320, rowHeight: 54),
                         .qwerty(width: 440, rowHeight: 56), .qwerty(width: 1024, rowHeight: 80, top: 40)] {
            XCTAssertEqual(decoder.decode(straight("bangladesh", geometry: geometry), geometry: geometry).first?.text,
                           "বাংলাদেশ")
        }
    }

    func testATouchThatBarelyMovesDecodesToNothing() throws {
        let decoder = try decoder()
        let a = geometry.centers[0]
        let nudge = (0..<12).map { SwipePoint(x: a.x + Float($0), y: a.y, time: Float($0) / 60) }
        XCTAssertTrue(decoder.decode(nudge, geometry: geometry).isEmpty)
        XCTAssertTrue(decoder.decode([], geometry: geometry).isEmpty)
        XCTAssertTrue(decoder.decode([SwipePoint(x: 1, y: 1, time: 0)], geometry: geometry).isEmpty)
    }

    func testCandidatesAreDistinctAndBestFirst() throws {
        let candidates = try decoder().decode(straight("kore", geometry: geometry), geometry: geometry, limit: 6)
        XCTAssertEqual(Set(candidates.map(\.text)).count, candidates.count)
        XCTAssertEqual(candidates.map(\.score), candidates.map(\.score).sorted(by: >))
        XCTAssertGreaterThan(candidates.count, 1)
    }

    /// The headline regression gate: words drawn as often as people use them,
    /// swiped by the generator. The floors sit a few points under the measured
    /// 86% and 93% so that noise in a small sample cannot fail the test, while
    /// a real loss of accuracy does.
    func testGeneratedSwipesOfEverydayWordsMostlyDecodeToTheWord() throws {
        let lexicon = try Self.lexicon.get()
        let decoder = SwipeDecoder(lexicon: lexicon)
        let entries = lexicon.entries()
        var cumulative: [Double] = []
        var total = 0.0
        for entry in entries {
            total += exp(Double(entry.logFrequency) / 16)
            cumulative.append(total)
        }
        var random = SwipeRandom(seed: 7)
        let synthesizer = SwipeTraceSynthesizer()
        var first = 0, firstThree = 0
        let count = 600
        for _ in 0..<count {
            let target = Double(random.uniform()) * total
            let entry = entries[cumulative.firstIndex { $0 >= target } ?? entries.count - 1]
            let trace = synthesizer.trace(for: entry.keys, geometry: geometry, random: &random)
            let candidates = decoder.decode(trace, geometry: geometry, limit: 3).map(\.text)
            if candidates.first == entry.text { first += 1 }
            if candidates.contains(entry.text) { firstThree += 1 }
        }
        XCTAssertGreaterThanOrEqual(Double(first) / Double(count), 0.80, "top-1 \(first)/\(count)")
        XCTAssertGreaterThanOrEqual(Double(firstThree) / Double(count), 0.89, "top-3 \(firstThree)/\(count)")
    }

    func testGeneratedTracesAreReproducibleFromTheirSeed() {
        var a = SwipeRandom(seed: 3), b = SwipeRandom(seed: 3)
        let synthesizer = SwipeTraceSynthesizer()
        XCTAssertEqual(synthesizer.trace(for: "bhalo", geometry: geometry, random: &a),
                       synthesizer.trace(for: "bhalo", geometry: geometry, random: &b))
        XCTAssertTrue(synthesizer.trace(for: "a", geometry: geometry, random: &a).isEmpty)
    }

    // MARK: Tap or swipe

    func testATapARollAndASlideToTheNextKeyAreNotSwipes() {
        let pitch: Float = 39.3
        let distance = pitch * SwipeGestureTracker.startDistanceInKeyPitches
        // A fingertip rolling a few points.
        var roll = SwipeGestureTracker(origin: SwipePoint(x: 100, y: 100, time: 0), startDistance: distance)
        for step in 1...6 { XCTAssertFalse(roll.add(SwipePoint(x: 100 + Float(step), y: 101, time: Float(step) / 60))) }
        XCTAssertFalse(roll.isSwiping)
        // A slide onto the neighbouring key, one pitch away.
        var slide = SwipeGestureTracker(origin: SwipePoint(x: 100, y: 100, time: 0), startDistance: distance)
        for step in 1...10 {
            XCTAssertFalse(slide.add(SwipePoint(x: 100 + pitch * Float(step) / 10, y: 100, time: Float(step) / 60)))
        }
        XCTAssertFalse(slide.isSwiping)
        XCTAssertEqual(slide.points.count, 11)
    }

    func testAFingerThatTremblesInPlaceNeverBecomesASwipe() {
        var hold = SwipeGestureTracker(origin: SwipePoint(x: 100, y: 100, time: 0), startDistance: 45)
        // Ten seconds of a held finger wandering a few points: over a thousand
        // points of path, none of them far from where it landed.
        for step in 1...1200 {
            let angle = Float(step) * 0.7
            XCTAssertFalse(hold.add(SwipePoint(x: 100 + 4 * cosf(angle), y: 100 + 4 * sinf(angle), time: Float(step) / 120)))
        }
        XCTAssertFalse(hold.isSwiping)
    }

    func testTravelPastTheNextKeyStartsASwipeExactlyOnce() {
        var tracker = SwipeGestureTracker(origin: SwipePoint(x: 100, y: 100, time: 0), startDistance: 45)
        var starts = 0
        for step in 1...40 where tracker.add(SwipePoint(x: 100 + Float(step) * 3, y: 100, time: Float(step) / 60)) {
            starts += 1
            XCTAssertEqual(step, 15, "45 pt from the landing point")
        }
        XCTAssertEqual(starts, 1)
        XCTAssertTrue(tracker.isSwiping)
        XCTAssertEqual(tracker.points.count, 41)
    }

    func testAnEndlessSwipeKeepsABoundedPath() {
        var tracker = SwipeGestureTracker(origin: SwipePoint(x: 0, y: 0, time: 0), startDistance: 45)
        for step in 1...6000 { _ = tracker.add(SwipePoint(x: Float(step % 300), y: 0, time: Float(step) / 120)) }
        XCTAssertEqual(tracker.points.count, SwipeGestureTracker.maximumPointCount)
        XCTAssertEqual(tracker.points.last?.x, Float(6000 % 300))
    }

    // MARK: Layout

    private func regions(for geometry: SwipeKeyboardGeometry, dropping: Character? = nil) -> [[KeyboardTouchKeyRegion]] {
        ["qwertyuiop", "asdfghjkl", "zxcvbnm"].map { row in
            row.filter { $0 != dropping }.map { letter in
                let center = geometry.centers[Int(letter.asciiValue! - 97)]
                return KeyboardTouchKeyRegion(
                    key: .character(String(letter)),
                    visualFrame: CGRect(x: CGFloat(center.x) - 17, y: CGFloat(center.y) - 21, width: 34, height: 42))
            } + (row.hasPrefix("z") ? [KeyboardTouchKeyRegion(key: .backspace, visualFrame: CGRect(x: 350, y: 110, width: 43, height: 42))] : [])
        }
    }

    func testLetterCentresAreReadFromTheLaidOutKeys() throws {
        let read = try XCTUnwrap(SwipeKeyboardGeometry(rows: regions(for: geometry)))
        XCTAssertEqual(read.keyPitch, geometry.keyPitch, accuracy: 0.01)
        for key in 0..<26 {
            XCTAssertEqual(read.centers[key].x, geometry.centers[key].x, accuracy: 0.01)
            XCTAssertEqual(read.centers[key].y, geometry.centers[key].y, accuracy: 0.01)
        }
    }

    func testAPageWithoutAllTheLettersHasNoSwipeGeometry() {
        XCTAssertNil(SwipeKeyboardGeometry(rows: regions(for: geometry, dropping: "q")))
        XCTAssertNil(SwipeKeyboardGeometry(rows: []))
        XCTAssertNil(SwipeKeyboardGeometry(rows: [[.init(key: .space, visualFrame: CGRect(x: 0, y: 0, width: 200, height: 40))]]))
    }

    // MARK: What a swipe leaves in the document

    func testASwipedWordIsSetOffFromTheTextAroundIt() {
        XCTAssertEqual(SwipeCommit.insertion(for: "আমি", contextBefore: "", insertsSpaces: true), "আমি ")
        XCTAssertEqual(SwipeCommit.insertion(for: "আমি", contextBefore: nil, insertsSpaces: true), "আমি ")
        XCTAssertEqual(SwipeCommit.insertion(for: "ভালো", contextBefore: "আমি ", insertsSpaces: true), "ভালো ")
        XCTAssertEqual(SwipeCommit.insertion(for: "ভালো", contextBefore: "আমি\n", insertsSpaces: true), "ভালো ")
        XCTAssertEqual(SwipeCommit.insertion(for: "ভালো", contextBefore: "আমি", insertsSpaces: true), " ভালো ")
        XCTAssertEqual(SwipeCommit.insertion(for: "ভালো", contextBefore: "আমি।", insertsSpaces: true), " ভালো ")
        XCTAssertEqual(SwipeCommit.insertion(for: "ভালো", contextBefore: "আমি", insertsSpaces: false), "ভালো")
    }

    func testACommitIsOnlyActedOnWhileTheDocumentStillEndsWithIt() {
        let commit = SwipeCommit(word: "ভালো", alternatives: ["ভাল", "বলো"], contextBefore: "আমি", insertsSpaces: true)
        XCTAssertEqual(commit.inserted, " ভালো ")
        XCTAssertTrue(commit.isIntact(contextBefore: "আমি ভালো "))
        XCTAssertFalse(commit.isIntact(contextBefore: "আমি ভালো আ"))
        XCTAssertFalse(commit.isIntact(contextBefore: "আমি ভালো"))
        XCTAssertFalse(commit.isIntact(contextBefore: "তুমি ভালো "))
        XCTAssertFalse(commit.isIntact(contextBefore: nil))
    }

    func testChoosingAnotherReadingSwapsTheWordAndKeepsTheOldOneOnOffer() {
        let commit = SwipeCommit(word: "ভালো", alternatives: ["ভাল", "বলো"], contextBefore: "আমি", insertsSpaces: true)
        let swapped = commit.replacing(with: "বলো")
        XCTAssertEqual(swapped.inserted, " বলো ")
        XCTAssertEqual(swapped.word, "বলো")
        XCTAssertEqual(swapped.alternatives, ["ভাল", "ভালো"])
        XCTAssertTrue(swapped.isIntact(contextBefore: "আমি বলো "))
        let bare = SwipeCommit(word: "ভালো", alternatives: ["ভাল"], contextBefore: "", insertsSpaces: false)
        XCTAssertEqual(bare.replacing(with: "ভাল").inserted, "ভাল")
    }

    /// A swiped word is learned after the whole text before it, with the space
    /// the swipe set before the word, as a tapped word is.
    func testTheWordIsLearnedAfterTheWholeTextBeforeItAndItsLeadingSpace() {
        let long = String(repeating: "আমি ভাত খাই ", count: 20) + "আমি"
        XCTAssertGreaterThan(long.count, SwipeCommit.tailLength)
        let commit = SwipeCommit(word: "ভালো", alternatives: ["বলো"], contextBefore: long, insertsSpaces: true)
        XCTAssertEqual(commit.textBefore, long)
        XCTAssertEqual(commit.textBeforeWord, long + " ")
        XCTAssertEqual(commit.replacing(with: "বলো").textBeforeWord, long + " ")
        let afterSpace = SwipeCommit(word: "ভালো", alternatives: [], contextBefore: "আমি ", insertsSpaces: true)
        XCTAssertEqual(afterSpace.textBeforeWord, "আমি ")
        XCTAssertEqual(SwipeCommit(word: "আমি", alternatives: [], contextBefore: nil, insertsSpaces: true).textBeforeWord, "")
    }

    /// Without smart spacing a swiped word joins the text before it, and the
    /// join can form one conjunct (ক্ + ষ = ক্ষ). The text before is kept whole
    /// and a swap trims the word by its own scalars, never a letter before it.
    func testAConjunctFormedAcrossTheJoinKeepsTheTextBeforeWhole() {
        let before = "রাক্"
        XCTAssertEqual((before + "ষ").count, 2, "ক্ষ is one character across the join")
        let commit = SwipeCommit(word: "ষ", alternatives: ["ষা"], contextBefore: before, insertsSpaces: false)
        XCTAssertEqual(commit.textBefore, before)
        XCTAssertEqual(commit.textBeforeWord, before)
        XCTAssertTrue(commit.isIntact(contextBefore: "রাক্ষ"))
        let swapped = commit.replacing(with: "ষা")
        XCTAssertEqual(swapped.textBefore, before)
        XCTAssertTrue(swapped.isIntact(contextBefore: "রাক্ষা"), swapped.contextTail)
    }

    func testOnlyClosingPunctuationTakesTheAutomaticSpace() {
        for symbol in ["।", ".", ",", "?", "!", ";", ")"] { XCTAssertTrue(SwipeCommit.attachesToPrecedingWord(symbol)) }
        for symbol in ["(", "\"", "-", ":", "৳", "1", "@"] { XCTAssertFalse(SwipeCommit.attachesToPrecedingWord(symbol)) }
        XCTAssertTrue(SwipeCommit(word: "আমি", alternatives: [], contextBefore: "", insertsSpaces: true).endsWithAutomaticSpace)
        XCTAssertFalse(SwipeCommit(word: "আমি", alternatives: [], contextBefore: "", insertsSpaces: false).endsWithAutomaticSpace)
    }

    // MARK: Decoding off the main thread

    @MainActor
    func testADecodeIsDeliveredOnceWhetherAwaitedOrForced() async throws {
        let queue = DispatchQueue(label: "swipe-test")
        let session = SwipeTypingSession(lexiconURL: Self.lexiconURL, queue: queue)
        XCTAssertTrue(session.isAvailable)
        var delivered: [[String]] = []
        // Forced: the result is in hand before the next line runs.
        session.decode(straight("ami", geometry: geometry), geometry: geometry, limit: 3) {
            delivered.append($0.candidates.map(\.text))
        }
        session.finishPending()
        XCTAssertEqual(delivered.first?.first, "আমি")
        session.finishPending()
        // Awaited: it arrives by itself, and only once.
        session.decode(straight("tumi", geometry: geometry), geometry: geometry, limit: 3) {
            delivered.append($0.candidates.map(\.text))
        }
        for _ in 0..<200 where delivered.count < 2 { try await Task.sleep(for: .milliseconds(5)) }
        try await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(delivered.count, 2)
        XCTAssertEqual(delivered.last?.first, "তুমি")
    }

    @MainActor
    func testANewDecodeDeliversTheOneBeforeItFirstAndInOrder() throws {
        let session = SwipeTypingSession(lexiconURL: Self.lexiconURL, queue: DispatchQueue(label: "swipe-test"))
        var delivered: [String] = []
        for keys in ["ami", "tumi", "kore"] {
            session.decode(straight(keys, geometry: geometry), geometry: geometry, limit: 1) {
                delivered.append($0.candidates.first?.text ?? "")
            }
        }
        session.finishPending()
        XCTAssertEqual(delivered, ["আমি", "তুমি", "করে"])
    }

    @MainActor
    func testContextReordersADecodeAndACancelledDecodeIsNeverDelivered() throws {
        let session = SwipeTypingSession(lexiconURL: Self.lexiconURL, queue: DispatchQueue(label: "swipe-test"))
        var delivered: [[String]] = []
        // আড্ডা and আদা are both spelled along a-d-a.
        let path = straight("ada", geometry: geometry)
        session.decode(path, geometry: geometry, limit: 4) { delivered.append($0.candidates.map(\.text)) }
        session.finishPending()
        // Without context the session hands over the decoder's own order.
        let decoder = SwipeDecoder(lexicon: try Self.lexicon.get())
        XCTAssertEqual(delivered[0], decoder.decode(path, geometry: geometry, limit: 4).map(\.text))
        let runnerUp = try XCTUnwrap(delivered[0].dropFirst().first)
        // The model finds only the runner-up likely after the text before.
        let scores: SwipeTypingSession.ContextScores = { words, _ in
            words.map { SwipeContextScore(logProbability: $0 == runnerUp ? -1 : -16) }
        }
        session.decode(path, geometry: geometry, limit: 4, before: "আমি ", scores: scores) {
            delivered.append($0.candidates.map(\.text))
        }
        session.finishPending()
        XCTAssertEqual(delivered[1].first, runnerUp)
        XCTAssertEqual(delivered[1].count, 4)
        session.decode(path, geometry: geometry, limit: 4) { delivered.append($0.candidates.map(\.text)) }
        session.cancelPending()
        session.finishPending()
        XCTAssertEqual(delivered.count, 2)
    }

    @MainActor
    func testAMissingVocabularyDecodesToNothingInsteadOfFailing() {
        let session = SwipeTypingSession(lexiconURL: nil, queue: DispatchQueue(label: "swipe-test"))
        XCTAssertFalse(session.isAvailable)
        var delivered: [[SwipeCandidate]] = []
        session.decode(straight("ami", geometry: geometry), geometry: geometry, limit: 3) {
            delivered.append($0.candidates)
        }
        session.finishPending()
        XCTAssertEqual(delivered, [[]])
    }

    @MainActor
    func testAPreparationIsTakenOverByItsSwipeAndDroppedForAnythingElse() throws {
        let queue = DispatchQueue(label: "swipe-test")
        let session = SwipeTypingSession(lexiconURL: Self.lexiconURL, queue: queue)
        let previous = SwipeLookBackState(
            readings: [SwipeCandidate(text: "কাল", keys: "kal", score: 0, logFrequency: 8),
                       SwipeCandidate(text: "কাজ", keys: "kaj", score: -1, logFrequency: 8)],
            contexts: ["আমি কাল ", "আমি কাজ "])
        let contexts = SwipeLookBack.preparationOrder(before: "আমি কাল ", previous: previous)
        XCTAssertEqual(contexts, ["আমি কাজ ", "আমি কাল "])
        let prepared = PreparedContexts()
        let path = straight("kori", geometry: geometry)

        // Its own swipe takes it over: every context is prepared, in order,
        // before the decode reads.
        session.prepare(contexts: contexts) { prepared.append($0) }
        session.decode(path, geometry: geometry, limit: 3, before: "আমি কাল ", previous: previous) { _ in }
        session.finishPending()
        XCTAssertEqual(prepared.all, contexts)

        // A swipe read after other text drops what has not started.
        prepared.removeAll()
        queue.suspend()
        session.prepare(contexts: contexts) { prepared.append($0) }
        session.decode(path, geometry: geometry, limit: 3, before: "তুমি ", previous: nil) { _ in }
        queue.resume()
        session.finishPending()
        XCTAssertEqual(prepared.all, [])

        // So does a key, during the swipe or after its finger-up; the decode
        // is still delivered.
        queue.suspend()
        session.prepare(contexts: contexts) { prepared.append($0) }
        session.cancelPreparation()
        queue.resume()
        queue.sync {}
        XCTAssertEqual(prepared.all, [])
        queue.suspend()
        session.prepare(contexts: contexts) { prepared.append($0) }
        var delivered = 0
        session.decode(path, geometry: geometry, limit: 3, before: "আমি কাল ", previous: previous) { _ in
            delivered += 1
        }
        session.cancelPreparation()
        queue.resume()
        session.finishPending()
        XCTAssertEqual(prepared.all, [])
        XCTAssertEqual(delivered, 1)
    }
}

/// The contexts a preparation reached, in order, from the decode queue.
private final class PreparedContexts: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func append(_ value: String) { lock.lock(); values.append(value); lock.unlock() }
    func removeAll() { lock.lock(); values.removeAll(); lock.unlock() }
    var all: [String] { lock.lock(); defer { lock.unlock() }; return values }
}
