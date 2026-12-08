import Foundation

/// How likely the engine's next-word model finds one candidate after the text
/// before it: one record of `obadh_autosuggest_score_candidates`.
public struct SwipeContextScore: Sendable, Equatable {
    /// `-ln P(word | context)` times `costScale` when `order` is 1 to 4. When
    /// `order` is 0 the model lists the word nowhere, and this is only the
    /// price of backing off from the context rows that matched.
    public var cost: UInt32
    /// The word's cost with no context, when the model's unigram list has it.
    public var unigramCost: UInt32?
    /// The longest n-gram listing the word after the context; 0 for none.
    public var order: UInt8
    public var inVocabulary: Bool
    /// On the engine's suggestion safety list, alone or after the last word.
    public var suppressed: Bool

    public static let costScale: Float = 2048
    static let recordSize = 10

    public init(cost: UInt32, unigramCost: UInt32? = nil, order: UInt8, inVocabulary: Bool = true, suppressed: Bool = false) {
        self.cost = cost
        self.unigramCost = unigramCost
        self.order = order
        self.inVocabulary = inVocabulary
        self.suppressed = suppressed
    }

    /// The engine's packed string list: a count, then each string with its
    /// byte length before it, little endian.
    public static func pack(_ words: [String]) -> [UInt8] {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(4 + words.count * 24)
        func append(_ value: Int) {
            let value = UInt32(value)
            bytes.append(UInt8(truncatingIfNeeded: value))
            bytes.append(UInt8(truncatingIfNeeded: value >> 8))
            bytes.append(UInt8(truncatingIfNeeded: value >> 16))
            bytes.append(UInt8(truncatingIfNeeded: value >> 24))
        }
        append(words.count)
        for word in words {
            append(word.utf8.count)
            bytes.append(contentsOf: word.utf8)
        }
        return bytes
    }

    /// The engine's answer for `count` candidates, or nil when it is not one.
    public static func parse(_ bytes: [UInt8], count: Int) -> [SwipeContextScore]? {
        func word(_ offset: Int) -> UInt32 {
            UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
                | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
        }
        guard bytes.count == 4 + count * recordSize, Int(word(0)) == count else { return nil }
        return (0..<count).map { index in
            let offset = 4 + index * recordSize
            let unigram = word(offset + 4)
            return SwipeContextScore(
                cost: word(offset), unigramCost: unigram == .max ? nil : unigram,
                order: bytes[offset + 8],
                inVocabulary: bytes[offset + 9] & 1 != 0, suppressed: bytes[offset + 9] & 2 != 0)
        }
    }
}

/// Re-ranks a swipe's candidates by how well each fits the sentence so far.
///
/// The decoder scores a path against words one at a time. This adds what the
/// engine's next-word model says about each of the decoder's best candidates
/// after the text before the cursor. The combination is linear and its weights
/// are fitted on swiped sentences (`Tools/Swipe/fit_context.py`); the decoder's
/// own score keeps a weight of one, so a decode without context is unchanged.
public struct SwipeContextRescorer: Sendable {
    public enum Feature: Int, CaseIterable {
        /// `ln P(word | context)` for a word the model lists.
        case listedLogProbability
        /// 1 for a word the model lists nowhere after this context.
        case unlisted
        /// What backing off to no context cost, for an unlisted word.
        case unlistedBackoff
        /// An unlisted word's log frequency in the swipe vocabulary, which
        /// stands in for the unigram probability the model does not keep.
        case unlistedLogFrequency
        /// The word's log frequency, which the decoder has already counted
        /// once; with context known it deserves a different weight.
        case logFrequency
        /// The model saw the word after the last word, the last two, the
        /// last three.
        case afterLastWord, afterLastTwoWords, afterLastThreeWords
        /// The word is not in the model's vocabulary at all.
        case outOfVocabulary
    }

    public var weights: [Float]
    /// How many of the decoder's candidates are asked about.
    public var poolSize: Int
    /// Taken from a candidate the engine's safety list forbids after the last
    /// word. It stays available in the bar, last.
    public var suppressedPenalty: Float = 12

    public init(weights: [Float] = SwipeContextWeights.fitted, poolSize: Int = SwipeContextWeights.poolSize) {
        precondition(weights.count == Feature.allCases.count)
        self.weights = weights
        self.poolSize = poolSize
    }

    /// Whether the text before the cursor is context at all. In an empty field
    /// a swipe is read by the decoder alone, exactly as it was before context
    /// scoring: a lone word is not reliably the first word of a sentence, and
    /// reading it as one costs accuracy on words drawn by frequency.
    public static func hasContext(_ before: String) -> Bool {
        before.contains { !$0.isWhitespace }
    }

    public static func features(logFrequency: Float, score: SwipeContextScore) -> [Float] {
        var features = [Float](repeating: 0, count: Feature.allCases.count)
        let logProbability = -Float(score.cost) / SwipeContextScore.costScale
        if score.order > 0 {
            features[Feature.listedLogProbability.rawValue] = logProbability
        } else {
            features[Feature.unlisted.rawValue] = 1
            features[Feature.unlistedBackoff.rawValue] = logProbability
            features[Feature.unlistedLogFrequency.rawValue] = logFrequency
        }
        features[Feature.logFrequency.rawValue] = logFrequency
        if score.order >= 2 { features[Feature.afterLastWord.rawValue] = 1 }
        if score.order >= 3 { features[Feature.afterLastTwoWords.rawValue] = 1 }
        if score.order >= 4 { features[Feature.afterLastThreeWords.rawValue] = 1 }
        if !score.inVocabulary { features[Feature.outOfVocabulary.rawValue] = 1 }
        return features
    }

    /// What context adds to one candidate's score.
    public func adjustment(logFrequency: Float, score: SwipeContextScore) -> Float {
        let features = Self.features(logFrequency: logFrequency, score: score)
        var total: Float = score.suppressed ? -suppressedPenalty : 0
        for index in 0..<weights.count { total += weights[index] * features[index] }
        return total
    }

    /// `candidates` (the decoder's, best first) with context counted in, best
    /// first. `scores` holds the model's answer for the first `scores.count`
    /// of them; the rest are dropped, having been too far down to ask about.
    public func rescore(_ candidates: [SwipeCandidate], scores: [SwipeContextScore]) -> [SwipeCandidate] {
        var output: [SwipeCandidate] = []
        output.reserveCapacity(scores.count)
        for (candidate, score) in zip(candidates, scores) {
            output.append(SwipeCandidate(
                text: candidate.text, keys: candidate.keys,
                score: candidate.score + adjustment(logFrequency: candidate.logFrequency, score: score),
                logFrequency: candidate.logFrequency))
        }
        // Stable, so equal scores keep the decoder's order.
        return output.enumerated().sorted {
            $0.element.score != $1.element.score ? $0.element.score > $1.element.score : $0.offset < $1.offset
        }.map(\.element)
    }
}

/// The previous swipe as the next one may reconsider it. See `SwipeLookBack`.
public struct SwipeLookBackState: Sendable, Equatable {
    /// The previous swipe's readings; the first is the word in the document.
    public let readings: [SwipeCandidate]
    /// The text before the cursor with each reading in the word's place.
    public let contexts: [String]

    public init(readings: [SwipeCandidate], contexts: [String]) {
        self.readings = readings
        self.contexts = contexts
    }
}

/// What one swipe decoded to.
public struct SwipeReading: Sendable, Equatable {
    /// The words the swipe may be, best first.
    public var candidates: [SwipeCandidate] = []
    /// The best few of them, kept for the next swipe's look-back.
    public var readings: [SwipeCandidate] = []
    /// When this swipe made another reading of the previous one clearly more
    /// likely, that reading. `candidates` are then read after it.
    public var revisedPrevious: String?

    public init(candidates: [SwipeCandidate] = [], readings: [SwipeCandidate] = [], revisedPrevious: String? = nil) {
        self.candidates = candidates
        self.readings = readings
        self.revisedPrevious = revisedPrevious
    }
}

/// Decides whether the word a swipe just wrote should change now that the next
/// swipe is known.
///
/// A swipe is read with only the words before it. The word after it is
/// evidence too: of two readings of the first gesture, the one that makes the
/// second gesture's reading likely is the better one. The previous word is
/// changed only when another reading wins the pair by a clear margin.
public enum SwipeLookBack {
    /// Asks the engine's next-word model how well each word fits after a
    /// text. Nil when the model cannot say.
    public typealias ContextScores = (_ words: [String], _ before: String) -> [SwipeContextScore]?

    /// How much of the text before the cursor the next-word model is given.
    /// It reads three words back; this is room for them and for the sentence
    /// boundary before them.
    public static let contextLength = 256

    /// One swipe read in its sentence. `pool` is what the decoder made of the
    /// path, best first. It is re-ranked by how well each word follows
    /// `before`, after asking whether `previous`, the swipe before this one,
    /// reads better now that this one is known.
    ///
    /// In an empty field, or when `scores` has no answer, the decoder's own
    /// order stands.
    public static func read(
        _ pool: [SwipeCandidate], limit: Int, before: String, previous: SwipeLookBackState?,
        rescorer: SwipeContextRescorer = SwipeContextRescorer(),
        margin: Float = SwipeContextWeights.lookBackMargin,
        alternatives: Int = SwipeContextWeights.lookBackAlternatives,
        scores: ContextScores
    ) -> SwipeReading {
        guard !pool.isEmpty else { return SwipeReading() }
        let asked = Array(pool.prefix(rescorer.poolSize))
        let words = asked.map(\.text)
        func ranked(after text: String) -> [SwipeCandidate] {
            guard SwipeContextRescorer.hasContext(text),
                  let answer = scores(words, String(text.suffix(contextLength))),
                  answer.count == asked.count else { return pool }
            return rescorer.rescore(asked, scores: answer)
        }
        var candidates = ranked(after: before)
        var revised: String?
        if let previous, alternatives > 1, previous.readings.count > 1,
           previous.contexts.count == previous.readings.count {
            var following = [candidates]
            for context in previous.contexts.prefix(alternatives).dropFirst() {
                following.append(ranked(after: context))
            }
            if let index = revision(previous: previous.readings, following: following, margin: margin) {
                revised = previous.readings[index].text
                candidates = following[index]
            }
        }
        return SwipeReading(
            candidates: Array(candidates.prefix(limit)),
            readings: Array(candidates.prefix(alternatives)),
            revisedPrevious: revised)
    }

    /// - Parameters:
    ///   - previous: the earlier swipe's readings with context counted in. The
    ///     first is the one in the document.
    ///   - following: for each of the first `following.count` readings of
    ///     `previous`, the new swipe's candidates scored as if that reading
    ///     were the word before it.
    ///   - margin: how much better, in the decoder's log units, the pair must
    ///     be with another reading.
    /// - Returns: the index in `previous` of the reading to change to, or nil
    ///   to leave the document alone.
    public static func revision(previous: [SwipeCandidate], following: [[SwipeCandidate]], margin: Float) -> Int? {
        guard following.count >= 2, previous.count >= following.count else { return nil }
        func evidence(_ candidates: [SwipeCandidate]) -> Float {
            guard let best = candidates.map(\.score).max() else { return -.infinity }
            var sum: Float = 0
            for candidate in candidates { sum += expf(candidate.score - best) }
            return best + logf(sum)
        }
        let kept = previous[0].score + evidence(following[0])
        var bestIndex = 0
        var bestScore = kept
        for index in 1..<following.count {
            let joint = previous[index].score + evidence(following[index])
            if joint > bestScore {
                bestScore = joint
                bestIndex = index
            }
        }
        guard bestIndex != 0, bestScore - kept > margin else { return nil }
        return bestIndex
    }
}
