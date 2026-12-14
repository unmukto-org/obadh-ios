import Foundation
import ObadhKeyboardCore
import SwipeEvaluation

/// The sentence-level benchmark: every word of real sentences that the swipe
/// vocabulary holds is swiped (a generated path) and decoded with the words
/// before it as context. Words outside the vocabulary are taken as tapped:
/// they are never decoded and stand in the context as written.
///
/// Four readers decode the same paths:
///
/// - `none`: the decoder alone.
/// - `bonus`: the fixed bonus swipe typing first shipped with, given to
///   obadh-lm's eight best next words.
/// - `context`: every candidate scored by obadh-lm, except in an empty field.
/// - `lookback`: `context`, and the previous swiped word may change once the
///   next swipe is known.
///
/// With `--context own` (the default) each reader's context is its own
/// output, mistakes included, as for a person who never corrects. With
/// `--context gold` the context is the true text, as for one who always does.
///
/// Each reader has an engine session of its own, so its model state follows
/// its own text as a keyboard's follows the field, and its timings are the
/// keyboard's.
///
/// With `--prepare contexts`, before `context` and `lookback` read a swipe,
/// their session prepares each text the read asks about, untimed, as the
/// keyboard does while the finger is down (`SwipeTypingSession.prepare`):
/// one score of a word from every obadh-lm tail band after each, in
/// `SwipeLookBack.preparationOrder`. The answers are the same; the timings
/// are what is left for the finger-up.
func runSentences(_ options: Options) throws {
    let lexicon = try SwipeLexicon(contentsOf: URL(fileURLWithPath: options.positional[1]))
    guard let library = options.values["engine"], let models = options.values["models"] else {
        fatalError("sentences needs --engine <libobadh_ios_bridge.dylib> and --models <Resources/ObadhEngine>")
    }
    let engine = try EngineLibrary(library: library, models: models)
    let bonusSession = try engine.session(), contextSession = try engine.session()
    let lookbackSession = try engine.session(), featureSession = try engine.session()
    var parameters = SwipeDecoder.Parameters()
    var rescorer = SwipeContextRescorer()
    var margin = SwipeContextWeights.lookBackMargin
    var alternatives = SwipeContextWeights.lookBackAlternatives
    var decoderSets: [(String, Float)] = []
    for (name, value) in options.sets {
        switch name {
        case "poolSize": rescorer.poolSize = Int(value)
        case "lookBackMargin": margin = value
        case "lookBackAlternatives": alternatives = Int(value)
        default:
            if name.hasPrefix("context."), let index = Int(name.dropFirst(8)) {
                rescorer.weights[index] = value
            } else {
                decoderSets.append((name, value))
            }
        }
    }
    apply(decoderSets, to: &parameters)
    let decoder = SwipeDecoder(lexicon: lexicon, parameters: parameters)
    var style = SwipeTraceSynthesizer.Style()
    style.sloppiness = options.float("sloppiness", 1)
    let synthesizer = SwipeTraceSynthesizer(style: style)
    var random = SwipeRandom(seed: UInt64(options.int("seed", 1)))
    let geometry = SwipeKeyboardGeometry.qwerty(width: options.float("width", 393), rowHeight: options.float("row", 54))
    let goldContext = options.values["context"] == "gold"
    // `--empty-field context` reads the first word of every sentence as the
    // start of a sentence. The keyboard does not (see
    // `SwipeContextRescorer.hasContext`), and neither does this by default.
    let readsEmptyField = options.values["empty-field"] == "context"
    let split = options.values["split"]
    let source = options.values["source"]
    let maximum = options.int("max-sentences", .max)
    let preparationWords: [String]? = options.values["prepare"] == "contexts"
        ? LanguageModelBands(contentsOf: URL(fileURLWithPath: models).appendingPathComponent(LanguageModelBands.fileName))?
            .representatives ?? []
        : nil

    var spellings: [String: [String]] = [:]
    for entry in lexicon.entries() { spellings[entry.text, default: []].append(entry.keys) }

    var results = "split\tsource\tsentence\tposition\tword\tpool\tnone\tbonus\tcontext\tlookback\tlookbackFinal\trevised\tdecodeMs\tcontextMs\tlookbackMs\n"
    var features = [Float32]()
    let dumpFeatures = options.values["features"] != nil
    var group: Float32 = 0
    var sentenceCount = 0, wordCount = 0, outside = 0, tapped = 0

    /// The swipe a reader may still change: its readings, best first, and the
    /// context it was read in.
    struct Open {
        var readings: [SwipeCandidate]
        var before: [String]
        var row: Int
        var target: String
    }
    struct Row {
        var prefix: String
        var pool = -1, none = -1, bonus = -1, context = -1, lookback = -1
        var lookbackFinal = false, revised = 0
        var decode = 0.0, contextTime = 0.0, lookbackTime = 0.0
    }
    var rows: [Row] = []

    /// The text before the cursor after `words`, as a keyboard that adds a
    /// space after each word leaves it.
    func field(_ words: [String]) -> String { words.isEmpty ? "" : words.joined(separator: " ") + " " }

    func rank(_ candidates: [SwipeCandidate], _ word: String) -> Int {
        candidates.firstIndex { $0.text == word } ?? -1
    }

    let text = try String(contentsOfFile: options.positional[2], encoding: .utf8)
    for line in text.split(separator: "\n") {
        let fields = line.split(separator: "\t", omittingEmptySubsequences: false)
        guard fields.count == 4, split == nil || split! == fields[0],
              source == nil || source! == fields[1] else { continue }
        guard sentenceCount < maximum else { break }
        sentenceCount += 1
        let words = fields[3].split(separator: " ").map(String.init)
        // What each reader believes the sentence is so far.
        var bonusText: [String] = [], contextText: [String] = [], lookbackText: [String] = []
        var open: Open?
        for (position, word) in words.enumerated() {
            wordCount += 1
            let gold = Array(words[..<position])
            func tap() {
                bonusText.append(word)
                contextText.append(word)
                lookbackText.append(word)
                open = nil
            }
            guard let paths = spellings[word] else {
                outside += 1
                tap()
                continue
            }
            let keys = paths[Int(random.next() % UInt64(paths.count))]
            let trace = synthesizer.trace(for: keys, geometry: geometry, random: &random)
            // A path that never leaves the first key's neighbourhood is a tap
            // or a slide on the keyboard, not a swipe.
            let reach = trace.map { hypotf($0.x - trace[0].x, $0.y - trace[0].y) }.max() ?? 0
            guard trace.count >= 2,
                  reach >= SwipeGestureTracker.startDistanceInKeyPitches * geometry.keyPitch else {
                tapped += 1
                tap()
                continue
            }
            var row = Row(prefix: "\(fields[0])\t\(fields[1])\t\(fields[2])\t\(position)\t\(word)")

            var started = now()
            let pool = decoder.decode(trace, geometry: geometry, limit: .max)
            row.decode = now() - started
            row.pool = rank(pool, word)
            row.none = row.pool

            // The fixed bonus, exactly as SwipeTypingSession applied it.
            var boost: [String: Float] = [:]
            for (index, suggestion) in bonusSession.suggestions(after: field(goldContext ? gold : bonusText), limit: 8).enumerated()
            where boost[suggestion] == nil {
                boost[suggestion] = max(0, 1.6 - 0.15 * Float(index))
            }
            var lifted: [(index: Int, score: Float)] = []
            for (index, candidate) in pool.enumerated() {
                lifted.append((index, candidate.score + (boost[candidate.text] ?? 0)))
            }
            lifted.sort { $0.score != $1.score ? $0.score > $1.score : $0.index < $1.index }
            let boosted = lifted.map { pool[$0.index] }
            row.bonus = rank(boosted, word)
            bonusText.append(boosted.first?.text ?? word)

            let asked = Array(pool.prefix(rescorer.poolSize))
            let askedWords = asked.map(\.text)
            // The readers below are the keyboard's own (`SwipeLookBack.read`).
            func read(
                after before: [String], previous: SwipeLookBackState?, in session: EngineLibrary.Session
            ) -> SwipeReading {
                if before.isEmpty, readsEmptyField, let answer = session.scores(for: askedWords, after: "") {
                    let ranked = rescorer.rescore(asked, scores: answer)
                    return SwipeReading(candidates: ranked, readings: Array(ranked.prefix(alternatives)))
                }
                return SwipeLookBack.read(
                    pool, limit: .max, before: field(before), previous: previous, rescorer: rescorer,
                    margin: margin, alternatives: alternatives,
                    scores: { words, before in session.scores(for: words, after: before) })
            }

            /// What the keyboard does while the finger is down (`--prepare`).
            func prepare(after before: [String], previous: SwipeLookBackState?, in session: EngineLibrary.Session) {
                guard let preparationWords else { return }
                for context in SwipeLookBack.preparationOrder(
                    before: field(before), previous: previous, alternatives: alternatives) {
                    _ = session.scores(for: preparationWords, after: context)
                }
            }

            let contextBefore = goldContext ? gold : contextText
            prepare(after: contextBefore, previous: nil, in: contextSession)
            started = now()
            let rescored = read(after: contextBefore, previous: nil, in: contextSession).candidates
            row.contextTime = now() - started
            row.context = rank(rescored, word)
            contextText.append(rescored.first?.text ?? word)

            if dumpFeatures, row.pool >= 0, row.pool < asked.count, readsEmptyField || !gold.isEmpty,
               let scores = featureSession.scores(for: askedWords, after: field(gold)) {
                for (candidate, score) in zip(asked, scores) {
                    features.append(group)
                    features.append(candidate.text == word ? 1 : 0)
                    features.append(candidate.score)
                    features.append(contentsOf: SwipeContextRescorer.features(logFrequency: candidate.logFrequency, score: score))
                }
                group += 1
            }

            // Look-back: the same reading, after asking whether the previous
            // swipe reads better with this one known. Own context only: with
            // the true text as context there is nothing to reconsider.
            var lookbackBefore = goldContext ? gold : lookbackText
            var state: SwipeLookBackState?
            if let previous = open, !goldContext {
                state = SwipeLookBackState(
                    readings: previous.readings,
                    contexts: previous.readings.map { field(previous.before + [$0.text]) })
            }
            prepare(after: lookbackBefore, previous: state, in: lookbackSession)
            started = now()
            let reading = read(after: lookbackBefore, previous: state, in: lookbackSession)
            if let chosen = reading.revisedPrevious, let previous = open {
                let was = previous.readings[0].text
                // 1: a wrong word made right, 2: a right word made wrong,
                // 3: one wrong word for another.
                rows[previous.row].revised = chosen == previous.target ? 1 : (was == previous.target ? 2 : 3)
                rows[previous.row].lookbackFinal = chosen == previous.target
                lookbackText[lookbackText.count - 1] = chosen
                lookbackBefore = previous.before + [chosen]
            }
            row.lookbackTime = now() - started
            row.lookback = rank(reading.candidates, word)
            row.lookbackFinal = row.lookback == 0
            open = reading.readings.isEmpty ? nil
                : Open(readings: reading.readings, before: lookbackBefore, row: rows.count, target: word)
            lookbackText.append(reading.candidates.first?.text ?? word)
            rows.append(row)
        }
    }

    for row in rows {
        results += "\(row.prefix)\t\(row.pool)\t\(row.none)\t\(row.bonus)\t\(row.context)\t\(row.lookback)\t"
            + "\(row.lookbackFinal ? 1 : 0)\t\(row.revised)\t"
            + String(format: "%.3f\t%.3f\t%.3f\n", row.decode * 1000, row.contextTime * 1000, row.lookbackTime * 1000)
    }
    if let path = options.values["results"] {
        try results.write(toFile: path, atomically: true, encoding: .utf8)
    }
    if let path = options.values["features"] {
        try features.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: URL(fileURLWithPath: path))
    }

    let swiped = rows.count
    func percent(_ count: Int, of total: Int) -> String { String(format: "%.1f%%", 100 * Double(count) / Double(max(1, total))) }
    print("\(sentenceCount) sentences, \(wordCount) words: \(swiped) swiped (\(percent(swiped, of: wordCount))), "
        + "\(outside) outside the vocabulary (\(percent(outside, of: wordCount))), \(tapped) too short to swipe")
    func line(_ title: String, _ value: (Row) -> Int) {
        let first = rows.filter { value($0) == 0 }.count
        let three = rows.filter { value($0) >= 0 && value($0) < 3 }.count
        print("  \(title): first \(percent(first, of: swiped)) top3 \(percent(three, of: swiped))")
    }
    line("none    ", \.none)
    line("bonus   ", \.bonus)
    line("context ", \.context)
    line("lookback", \.lookback)
    let final = rows.filter(\.lookbackFinal).count
    print("  lookback after revisions: first \(percent(final, of: swiped)); revisions: "
        + "\(rows.filter { $0.revised == 1 }.count) fixed, \(rows.filter { $0.revised == 2 }.count) broken, "
        + "\(rows.filter { $0.revised == 3 }.count) wrong to wrong")
    for size in [1, 3, 5, 8, 12, 16, 24, 32, 48, 64, 96] {
        let within = rows.filter { $0.pool >= 0 && $0.pool < size }.count
        print("  word within the decoder's top \(size): \(percent(within, of: swiped))")
    }
    func ms(_ values: [Double], _ fraction: Double) -> String {
        let sorted = values.sorted()
        return String(format: "%.2f", 1000 * sorted[min(sorted.count - 1, Int(Double(sorted.count) * fraction))])
    }
    for (title, values) in [("decode", rows.map(\.decode)), ("context", rows.map(\.contextTime)), ("lookback", rows.map(\.lookbackTime))] {
        guard !values.isEmpty else { continue }
        print("  \(title) ms: mean \(String(format: "%.3f", 1000 * values.reduce(0, +) / Double(values.count))) "
            + "p50 \(ms(values, 0.5)) p99 \(ms(values, 0.99)) max \(ms(values, 1))")
    }
}
