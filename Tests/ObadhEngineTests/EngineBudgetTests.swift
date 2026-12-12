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
/// - opening the model files on a fresh client (at most 150 ms).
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
}
