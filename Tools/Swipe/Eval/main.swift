import Foundation
import ObadhKeyboardCore
import SwipeEvaluation

// Offline evaluation of the swipe decoder. See docs/swipe-typing.md.
//
//   swipe-eval human <lexicon.bin> <traces.jsonl> [--sample N] [--skip N] [--set name=value ...]
//   swipe-eval synthetic <lexicon.bin> [--words N] [--top N] [--seed S] [--set name=value ...]

struct Options {
    var positional: [String] = []
    var values: [String: String] = [:]
    var sets: [(String, Float)] = []

    init(_ arguments: [String]) {
        var index = 0
        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--set", index + 1 < arguments.count {
                let parts = arguments[index + 1].split(separator: "=")
                sets.append((String(parts[0]), Float(parts[1])!))
                index += 2
            } else if argument.hasPrefix("--"), index + 1 < arguments.count {
                values[String(argument.dropFirst(2))] = arguments[index + 1]
                index += 2
            } else {
                positional.append(argument)
                index += 1
            }
        }
    }

    func int(_ name: String, _ fallback: Int) -> Int { values[name].flatMap(Int.init) ?? fallback }
    func float(_ name: String, _ fallback: Float) -> Float { values[name].flatMap(Float.init) ?? fallback }
}

func apply(_ sets: [(String, Float)], to parameters: inout SwipeDecoder.Parameters) {
    for (name, value) in sets {
        switch name {
        case "sampleCount": parameters.sampleCount = Int(value)
        case "endRadius": parameters.endRadius = value
        case "minimumLengthRatio": parameters.minimumLengthRatio = value
        case "maximumLengthRatio": parameters.maximumLengthRatio = value
        case "lengthSlack": parameters.lengthSlack = value
        case "refineCount": parameters.refineCount = Int(value)
        case "coarseSigma": parameters.coarseSigma = value
        case "visitSigma": parameters.visitSigma = value
        case "pathSigma": parameters.pathSigma = value
        case "endSigma": parameters.endSigma = value
        case "frequencyWeight": parameters.frequencyWeight = value
        default: fatalError("unknown parameter \(name)")
        }
    }
}

struct Tally {
    var total = 0
    var hits = [Int](repeating: 0, count: 5)
    var noCandidates = 0
    var anywhere = 0
    var seconds: [Double] = []

    mutating func record(rank: Int?, empty: Bool, seconds elapsed: Double) {
        total += 1
        if empty { noCandidates += 1 }
        if let rank {
            anywhere += 1
            if rank < 5 { for k in rank..<5 { hits[k] += 1 } }
        }
        seconds.append(elapsed)
    }

    func report(_ title: String) {
        guard total > 0 else { print("\(title): no traces"); return }
        let sorted = seconds.sorted()
        func percent(_ count: Int) -> String { String(format: "%.1f%%", 100 * Double(count) / Double(total)) }
        func ms(_ fraction: Double) -> String {
            String(format: "%.2f", 1000 * sorted[min(sorted.count - 1, Int(Double(sorted.count) * fraction))])
        }
        let mean = String(format: "%.2f", 1000 * seconds.reduce(0, +) / Double(total))
        print("\(title): n=\(total) top1=\(percent(hits[0])) top2=\(percent(hits[1])) top3=\(percent(hits[2])) "
            + "top5=\(percent(hits[4])) any=\(percent(anywhere)) none=\(percent(noCandidates)) | ms mean=\(mean) p50=\(ms(0.5)) p95=\(ms(0.95)) "
            + "p99=\(ms(0.99)) max=\(ms(1))")
    }
}

func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

struct HumanTrace {
    let word: String
    let geometry: SwipeKeyboardGeometry
    let trace: [SwipePoint]

    init?(_ line: Substring) {
        guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let word = (object["word"] as? String)?.lowercased(),
              word.count > 1, word.allSatisfy({ $0.isASCII && $0.isLetter }),
              let width = (object["w"] as? NSNumber)?.doubleValue,
              let rowHeight = (object["rh"] as? NSNumber)?.doubleValue,
              let top = (object["top"] as? NSNumber)?.doubleValue,
              let points = object["pts"] as? [[Double]] else { return nil }
        self.word = word
        geometry = SwipeKeyboardGeometry.qwerty(width: Float(width), rowHeight: Float(rowHeight), top: Float(top))
        trace = points.map { SwipePoint(x: Float($0[0]), y: Float($0[1]), time: Float($0[2] / 1000)) }
    }
}

func runHuman(_ options: Options) throws {
    let lexicon = try SwipeLexicon(contentsOf: URL(fileURLWithPath: options.positional[1]))
    var parameters = SwipeDecoder.Parameters()
    apply(options.sets, to: &parameters)
    let decoder = SwipeDecoder(lexicon: lexicon, parameters: parameters)
    let known = Set(lexicon.entries().map { $0.text.lowercased() })
    let text = try String(contentsOfFile: options.positional[2], encoding: .utf8)
    let skip = options.int("skip", 0), sample = options.int("sample", .max)
    let stride = max(1, options.int("stride", 1))
    let showMisses = options.int("misses", 0)
    var tally = Tally(), byLength: [Int: Tally] = [:]
    var seen = 0, outOfVocabulary = 0, shown = 0
    for (lineIndex, line) in text.split(separator: "\n").enumerated() where lineIndex % stride == skip % stride {
        guard tally.total < sample, let human = HumanTrace(line) else { continue }
        let word = human.word, trace = human.trace, geometry = human.geometry
        seen += 1
        guard known.contains(word) else { outOfVocabulary += 1; continue }
        let started = now()
        let candidates = decoder.decode(trace, geometry: geometry, limit: options.int("limit", 5))
        let elapsed = now() - started
        let rank = candidates.firstIndex { $0.text.lowercased() == word }
        tally.record(rank: rank, empty: candidates.isEmpty, seconds: elapsed)
        byLength[min(word.count, 10), default: Tally()].record(rank: rank, empty: candidates.isEmpty, seconds: elapsed)
        if rank != 0, shown < showMisses {
            shown += 1
            print("miss \(word): \(candidates.prefix(5).map { "\($0.text) \(String(format: "%.1f", $0.score))" })")
        }
    }
    print("in vocabulary: \(seen - outOfVocabulary) of \(seen) valid traces")
    tally.report("human")
    if options.values["lengths"] != nil {
        for length in byLength.keys.sorted() { byLength[length]!.report("  letters \(length)") }
    }
}

/// Decodes generated swipes. Words are drawn from the vocabulary in proportion
/// to their frequency (`--draw tokens`, what a person types) or evenly from
/// the `--top` most frequent (`--draw types`). With `--like <traces.jsonl>` the
/// words and keyboard sizes are those of a recorded set instead, which is how
/// the generator is checked against people.
func runSynthetic(_ options: Options) throws {
    let lexicon = try SwipeLexicon(contentsOf: URL(fileURLWithPath: options.positional[1]))
    var parameters = SwipeDecoder.Parameters()
    apply(options.sets, to: &parameters)
    let decoder = SwipeDecoder(lexicon: lexicon, parameters: parameters)
    var style = SwipeTraceSynthesizer.Style()
    style.sloppiness = options.float("sloppiness", 1)
    style.sloppinessVariation = options.float("sloppinessVariation", style.sloppinessVariation)
    style.startSpread = options.float("startSpread", style.startSpread)
    style.endSpread = options.float("endSpread", style.endSpread)
    style.keySpread = options.float("keySpread", style.keySpread)
    style.cornerCut = options.float("cornerCut", style.cornerCut)
    style.wobble = options.float("wobble", style.wobble)
    style.smoothing = options.float("smoothing", style.smoothing)
    style.handOffset = options.float("handOffset", style.handOffset)
    let synthesizer = SwipeTraceSynthesizer(style: style)
    var random = SwipeRandom(seed: UInt64(options.int("seed", 1)))
    let count = options.int("words", 5000)
    let showMisses = options.int("misses", 0)
    // iPhone-sized letter rows by default: 393 pt wide, 54 pt row pitch.
    let geometry = SwipeKeyboardGeometry.qwerty(width: options.float("width", 393), rowHeight: options.float("row", 54))

    var samples: [(keys: String, text: String, geometry: SwipeKeyboardGeometry)] = []
    if let like = options.values["like"] {
        let entries = lexicon.entries()
        var byText: [String: SwipeLexicon.Entry] = [:]
        for entry in entries where byText[entry.text.lowercased()] == nil { byText[entry.text.lowercased()] = entry }
        let stride = max(1, options.int("stride", 1))
        for (index, line) in try String(contentsOfFile: like, encoding: .utf8).split(separator: "\n").enumerated()
        where index % stride == 0 {
            guard let human = HumanTrace(line), let entry = byText[human.word] else { continue }
            samples.append((entry.keys, entry.text, human.geometry))
        }
    } else {
        var entries = lexicon.entries().sorted { $0.logFrequency > $1.logFrequency }
        if let top = options.values["top"].flatMap(Int.init) { entries = Array(entries.prefix(top)) }
        if options.values["draw"] == "types" {
            for _ in 0..<count {
                let entry = entries[Int(random.next() % UInt64(entries.count))]
                samples.append((entry.keys, entry.text, geometry))
            }
        } else {
            var cumulative: [Double] = []
            var total = 0.0
            for entry in entries {
                total += exp(Double(entry.logFrequency) / 16)
                cumulative.append(total)
            }
            for _ in 0..<count {
                let target = Double(random.uniform()) * total
                var low = 0, high = cumulative.count - 1
                while low < high {
                    let middle = (low + high) / 2
                    if cumulative[middle] < target { low = middle + 1 } else { high = middle }
                }
                samples.append((entries[low].keys, entries[low].text, geometry))
            }
        }
    }

    var tally = Tally()
    var shown = 0
    var output = [Float32]()
    for (number, sample) in samples.enumerated() {
        let trace = synthesizer.trace(for: sample.keys, geometry: sample.geometry, random: &random)
        guard trace.count >= 2 else { continue }
        if options.values["features"] != nil {
            for candidate in decoder.candidateFeatures(trace, geometry: sample.geometry) {
                output.append(Float32(number))
                output.append(candidate.text == sample.text ? 1 : 0)
                output.append(contentsOf: candidate.features)
            }
            continue
        }
        let started = now()
        let candidates = decoder.decode(trace, geometry: sample.geometry, limit: 5)
        let elapsed = now() - started
        // A word that shares its key path with a more common one cannot be
        // told apart by any swipe; it counts as a miss all the same.
        let rank = candidates.firstIndex { $0.text == sample.text }
        tally.record(rank: rank, empty: candidates.isEmpty, seconds: elapsed)
        if rank != 0, shown < showMisses {
            shown += 1
            print("miss \(sample.keys) \(sample.text): \(candidates.prefix(4).map { "\($0.keys) \($0.text)" })")
        }
    }
    if let path = options.values["features"] {
        try output.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: URL(fileURLWithPath: path))
    } else {
        tally.report("synthetic")
    }
}

/// Writes, for each trace whose word reaches the last pass, one row of
/// little-endian Float32 per candidate: the trace's number, 1 if the candidate
/// is the intended word, then the features.
func runFeatures(_ options: Options) throws {
    let lexicon = try SwipeLexicon(contentsOf: URL(fileURLWithPath: options.positional[1]))
    var parameters = SwipeDecoder.Parameters()
    apply(options.sets, to: &parameters)
    let decoder = SwipeDecoder(lexicon: lexicon, parameters: parameters)
    let text = try String(contentsOfFile: options.positional[2], encoding: .utf8)
    let stride = max(1, options.int("stride", 1)), skip = options.int("skip", 0)
    var output = [Float32]()
    var traces = 0, reached = 0
    for (lineIndex, line) in text.split(separator: "\n").enumerated() where lineIndex % stride == skip % stride {
        guard let sample = HumanTrace(line) else { continue }
        traces += 1
        let candidates = decoder.candidateFeatures(sample.trace, geometry: sample.geometry)
        guard candidates.contains(where: { $0.text.lowercased() == sample.word }) else { continue }
        reached += 1
        for candidate in candidates {
            output.append(Float32(traces))
            output.append(candidate.text.lowercased() == sample.word ? 1 : 0)
            output.append(contentsOf: candidate.features)
        }
    }
    try output.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: URL(fileURLWithPath: options.positional[3]))
    print("\(reached) of \(traces) traces reach the last pass")
}

let options = Options(Array(CommandLine.arguments.dropFirst()))
switch options.positional.first {
case "human": try runHuman(options)
case "features": try runFeatures(options)
case "synthetic": try runSynthetic(options)
default:
    print("usage: swipe-eval human <lexicon.bin> <traces.jsonl> [--sample N] [--stride N] [--skip N] [--set name=value]")
    exit(2)
}
