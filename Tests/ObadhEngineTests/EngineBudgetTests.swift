import Foundation
import QuartzCore
import Testing

/// The engine's share of the keyboard's per-key budgets, measured with the
/// calls the keyboard makes, in its order, on sentences typed key by key:
///
/// - a letter: the literal, the smiley probe and the word emoji on the main
///   thread, then the ranking, the literal's frequency and the protection
///   checks on the engine queue (letter p99 at most 8 ms);
/// - a space: learning the word and the next words after it (p99 at most
///   16 ms);
/// - opening the model files on a fresh client (at most 150 ms);
/// - a swipe: the decode, then obadh-lm's scores for the decoder's best
///   readings after the text before the cursor and, for the look-back, after
///   each other reading of the swipe before it, as `SwipeTypingSession` runs
///   them on the engine queue.
///
/// The budgets hold on the oldest supported device, so the suite measures and
/// prints `OBADH-BUDGET` lines rather than failing on whatever runs it. It
/// runs only when asked, in Release to measure what ships:
///
///     TEST_RUNNER_OBADH_BUDGETS=1 xcodebuild test -project Obadh.xcodeproj \
///       -scheme Obadh -configuration Release -destination <device> \
///       -only-testing:ObadhEngineTests/EngineBudgetTests
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["OBADH_BUDGETS"] != nil))
struct EngineBudgetTests {
    /// Bangladeshi Bangla, typed the way people type it.
    static let sentences = [
        "ami ajke office e jabo na", "tumi kemon acho", "amar bari dhakay", "bhat kheye ghumabo",
        "kalke onek brishti hoyeche", "ei boi ta onek valo", "amra sobai mile khelbo", "ma amake dakche",
        "rastay onek jam", "shuvo jonmodin bondhu", "cha khabe naki kofi", "shondhay dekha hobe",
        "ami tomake pore phone dibo", "ajke amar mon valo nei", "kal theke porikkha shuru",
        "tara bazare gese", "amader desh bangladesh", "khub khushi holam", "eta kono kotha holo",
        "porer bar theke shabdhane thakbe",
    ]

    static func percentile(_ values: [Double], _ p: Double) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        return sorted[min(sorted.count - 1, Int((Double(sorted.count) * p).rounded(.up)) - 1)]
    }

    static func line(_ name: String, _ values: [Double]) -> String {
        String(format: "OBADH-BUDGET %@ n=%d p50=%.3f p95=%.3f p99=%.3f max=%.3f ms", name, values.count,
               percentile(values, 0.5), percentile(values, 0.95), percentile(values, 0.99), values.max() ?? 0)
    }

    @Test func coldOpen() {
        var opens: [Double] = []
        for _ in 0..<5 {
            let client = ObadhEngineClient()
            let start = CACurrentMediaTime()
            let parts = client.openModel(in: EngineTestBundle.bundle)
            opens.append((CACurrentMediaTime() - start) * 1000)
            #expect(parts.languageModel && parts.ranker)
        }
        print(Self.line("open_model", opens))
        // The first open in the process is the cold one; the files are in the
        // page cache after it.
        print(String(format: "OBADH-BUDGET open_model_first=%.3f ms", opens[0]))
    }

    @Test func lettersAndSpaces() {
        let client = ObadhEngineClient()
        client.openModel(in: EngineTestBundle.bundle)
        var mainThread: [Double] = []
        var letters: [Double] = []
        var spaces: [Double] = []
        var ranks: [Double] = []
        var firstLetters: [Double] = []
        var byLength: [Int: [Double]] = [:]
        for _ in 0..<3 {
            var text = ""
            for sentence in Self.sentences {
                for word in sentence.split(separator: " ") {
                    let before = text
                    var keys = ""
                    var literal = ""
                    for key in word {
                        keys.append(key)
                        let start = CACurrentMediaTime()
                        literal = client.literal(forKeys: keys)
                        _ = client.smiley(keys)
                        _ = client.wordEmoji(endingWith: before + literal)
                        let shown = CACurrentMediaTime()
                        let ranking = client.rank(committed: before, keys: keys, gateLimit: 4)
                        ranks.append((CACurrentMediaTime() - shown) * 1000)
                        byLength[keys.count, default: []].append(ranks[ranks.count - 1])
                        _ = client.frequency(of: literal)
                        _ = client.isProtected(literal)
                        if let top = ranking.gate.first(where: { $0.text != literal }) {
                            _ = client.isProtected(top.text)
                        }
                        let ranked = CACurrentMediaTime()
                        mainThread.append((shown - start) * 1000)
                        letters.append((ranked - start) * 1000)
                        if keys.count == 1 { firstLetters.append((ranked - start) * 1000) }
                    }
                    let start = CACurrentMediaTime()
                    _ = client.learn(committed: before, word: literal, event: .typed)
                    text = before + literal + " "
                    _ = client.nextWords(committed: text, limit: 3)
                    spaces.append((CACurrentMediaTime() - start) * 1000)
                }
                text = String(text.dropLast()) + "। "
            }
        }
        print(Self.line("letter_main", mainThread))
        print(Self.line("letter_total", letters))
        print(Self.line("letter_rank", ranks))
        for (length, values) in byLength.sorted(by: { $0.key < $1.key }) {
            print(Self.line("letter_rank_keys_\(length)", values))
        }
        print(Self.line("letter_first_of_word", firstLetters))
        print(Self.line("space", spaces))
        #expect(letters.count > 1000 && spaces.count > 200)
    }

    /// The same sentences in Bangla, for swiping.
    static let banglaSentences = [
        "আমি আজকে অফিসে যাব না", "তুমি কেমন আছ", "আমার বাড়ি ঢাকায়", "ভাত খেয়ে ঘুমাব",
        "কালকে অনেক বৃষ্টি হয়েছে", "এই বইটা অনেক ভালো", "আমরা সবাই মিলে খেলব", "মা আমাকে ডাকছে",
        "রাস্তায় অনেক জ্যাম", "শুভ জন্মদিন বন্ধু", "চা খাবে নাকি কফি", "সন্ধ্যায় দেখা হবে",
        "আমি তোমাকে পরে ফোন দিব", "আজকে আমার মন ভালো নেই", "কাল থেকে পরীক্ষা শুরু",
        "তারা বাজারে গেছে", "আমাদের দেশ বাংলাদেশ", "খুব খুশি হলাম", "এটা কোনো কথা হলো",
        "পরের বার থেকে সাবধানে থাকবে",
    ]

    @MainActor @Test func swipes() throws {
        let client = ObadhEngineClient()
        #expect(client.openModel(in: EngineTestBundle.bundle).languageModel)
        let url = try #require(EngineTestBundle.bundle.url(
            forResource: "bn-swipe", withExtension: "bin", subdirectory: "ObadhModels/swipe"))
        var keys: [String: String] = [:]
        for entry in try SwipeLexicon(contentsOf: url).entries() where keys[entry.text] == nil {
            keys[entry.text] = entry.keys
        }
        let geometry = SwipeKeyboardGeometry.qwerty(width: 393, rowHeight: 54)
        // A path through the key centres, bent a little, with a point every
        // sixtieth of a second.
        func path(_ letters: String) -> [SwipePoint] {
            let centers = letters.utf8.map { geometry.centers[Int($0 - 97)] }
            var points = [SwipePoint(x: centers[0].x, y: centers[0].y, time: 0)]
            for index in 1..<centers.count {
                for step in 1...8 {
                    let t = Float(step) / 8
                    let at = centers[index - 1] + (centers[index] - centers[index - 1]) * t
                    let bend = sinf(Float.pi * t) * geometry.keyPitch * 0.15
                    points.append(SwipePoint(x: at.x + bend, y: at.y - bend, time: Float(points.count) / 60))
                }
            }
            return points
        }
        let session = SwipeTypingSession(lexiconURL: url, queue: DispatchQueue(label: "budget-swipe"))
        for prepared in [false, true] {
            try measureSwipes(client: client, session: session, keys: keys, geometry: geometry,
                              path: path, prepared: prepared)
        }
    }

    /// The swipe budget's loop. `prepared`: the contexts a swipe's scores ask
    /// about are prepared first, as the keyboard does while the finger is
    /// down (`SwipeTypingSession.prepare`), and only what follows is timed.
    @MainActor private func measureSwipes(
        client: ObadhEngineClient, session: SwipeTypingSession, keys: [String: String],
        geometry: SwipeKeyboardGeometry, path: (String) -> [SwipePoint], prepared: Bool
    ) throws {
        let suffix = prepared ? "_prepared" : ""
        let timings = ScoreTimings()
        let scores: SwipeTypingSession.ContextScores = { words, before in
            let start = CACurrentMediaTime()
            let answer = client.score(committed: before, words: words)
            timings.append(words: words.count, milliseconds: (CACurrentMediaTime() - start) * 1000)
            guard answer.count == words.count else { return nil }
            return answer.map {
                SwipeContextScore(logProbability: $0.logProbability, known: $0.known, suppressed: $0.hiddenAfterContext)
            }
        }
        var totals: [Double] = []
        var calls: [Double] = []
        var revised = 0
        for _ in 0..<3 {
            var text = ""
            var previous: SwipeCommit?
            for sentence in Self.banglaSentences {
                for word in sentence.split(separator: " ").map(String.init) {
                    guard let letters = keys[word], letters.count >= 2 else {
                        text += word + " "
                        previous = nil
                        continue
                    }
                    var reading = SwipeReading()
                    let lookBack = previous?.lookBack(contextBefore: text)
                    if prepared {
                        for context in SwipeLookBack.preparationOrder(before: text, previous: lookBack) {
                            client.prepareContext(committed: context)
                        }
                    }
                    let before = timings.count
                    session.decode(
                        path(letters), geometry: geometry, limit: 4, before: text,
                        previous: lookBack, scores: scores
                    ) { reading = $0 }
                    session.finishPending()
                    totals.append(session.lastDecodeSeconds * 1000)
                    calls.append(Double(timings.count - before))
                    if let changed = reading.revisedPrevious, let commit = previous {
                        text = commit.textBefore + commit.replacing(with: changed).inserted
                        revised += 1
                    }
                    let best = reading.candidates.first?.text ?? word
                    let commit = SwipeCommit(
                        word: best, alternatives: [], readings: reading.readings,
                        contextBefore: text, insertsSpaces: true)
                    text += commit.inserted
                    previous = commit
                }
                text = String(text.dropLast()) + "। "
                previous = nil
            }
        }
        print(Self.line("swipe_total" + suffix, totals))
        print(Self.line("swipe_score_call" + suffix, timings.milliseconds))
        print(String(format: "OBADH-BUDGET swipe_score_calls%@ mean=%.2f per swipe, %d look-back changes, %d words max",
                     suffix, calls.reduce(0, +) / Double(max(1, calls.count)), revised, timings.largest))
        #expect(totals.count > 100)
    }
}

/// What the score calls of the swipe budget took, from the decode's queue.
private final class ScoreTimings: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Double] = []
    private var widest = 0

    func append(words: Int, milliseconds: Double) {
        lock.withLock {
            values.append(milliseconds)
            widest = max(widest, words)
        }
    }

    var milliseconds: [Double] { lock.withLock { values } }
    var count: Int { lock.withLock { values.count } }
    var largest: Int { lock.withLock { widest } }
}
