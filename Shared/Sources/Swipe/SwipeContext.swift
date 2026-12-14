import Foundation

/// What obadh-lm says about one candidate after the text before it: one record
/// of `obadh_session_score`.
public struct SwipeContextScore: Sendable, Equatable {
    /// `ln P(word | the sentence so far)`. For a word the model does not know,
    /// the probability of any word it does not know.
    public var logProbability: Float
    /// The word is in obadh-lm's vocabulary.
    public var known: Bool
    /// The engine's safety list hides the word, alone or after the last word.
    public var suppressed: Bool

    public init(logProbability: Float, known: Bool = true, suppressed: Bool = false) {
        self.logProbability = logProbability
        self.known = known
        self.suppressed = suppressed
    }
}

/// Re-ranks a swipe's candidates by how well each fits the sentence so far.
///
/// The decoder scores a path against words one at a time. This adds what
/// obadh-lm says about each of the decoder's best candidates after the text
/// before the cursor. The combination is linear and its weights are fitted on
/// swiped sentences (`Tools/Swipe/fit_context.py`); the decoder's own score
/// keeps a weight of one, so a decode without context is unchanged.
public struct SwipeContextRescorer: Sendable {
    public enum Feature: Int, CaseIterable {
        /// `ln P(word | context)` for a word obadh-lm knows.
        case knownLogProbability
        /// 1 for a word obadh-lm does not know.
        case unknown
        /// For a word obadh-lm does not know, the log probability of any such
        /// word after the context: how open the context is to one.
        case unknownLogProbability
        /// For a word obadh-lm does not know, its log frequency in the swipe
        /// vocabulary, which tells it from the other unknown words.
        case unknownLogFrequency
        /// The word's log frequency, which the decoder has already counted
        /// once; with context known it deserves a different weight.
        case logFrequency
    }

    public var weights: [Float]
    /// How many of the decoder's candidates are asked about.
    public var poolSize: Int
    /// Taken from a candidate the engine's safety list hides after the last
    /// word. It stays available in the bar, last.
    public var suppressedPenalty: Float = 12

    public init(weights: [Float] = SwipeContextWeights.fitted, poolSize: Int = SwipeContextWeights.poolSize) {
        precondition(weights.count == Feature.allCases.count)
        self.weights = weights
        self.poolSize = poolSize
    }

    /// Whether the text before the cursor is context at all. In an empty field
    /// a swipe is read by the decoder alone: a lone word is not reliably the
    /// first word of a sentence, and reading it as one costs accuracy on words
    /// drawn by frequency.
    public static func hasContext(_ before: String) -> Bool {
        before.contains { !$0.isWhitespace }
    }

    public static func features(logFrequency: Float, score: SwipeContextScore) -> [Float] {
        var features = [Float](repeating: 0, count: Feature.allCases.count)
        if score.known {
            features[Feature.knownLogProbability.rawValue] = score.logProbability
        } else {
            features[Feature.unknown.rawValue] = 1
            features[Feature.unknownLogProbability.rawValue] = score.logProbability
            features[Feature.unknownLogFrequency.rawValue] = logFrequency
        }
        features[Feature.logFrequency.rawValue] = logFrequency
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

/// Decides whether the word a swipe just wrote should change now that the next
/// swipe is known.
///
/// A swipe is read with only the words before it. The word after it is
/// evidence too: of two readings of the first gesture, the one that makes the
/// second gesture's reading likely is the better one. The previous word is
/// changed only when another reading wins the pair by a clear margin.
public enum SwipeLookBack {
    /// Asks obadh-lm how well each word fits after a text. Nil when the model
    /// cannot say.
    public typealias ContextScores = (_ words: [String], _ before: String) -> [SwipeContextScore]?

    /// One swipe read in its sentence. `pool` is what the decoder made of the
    /// path, best first. It is re-ranked by how well each word follows
    /// `before`, after asking whether `previous`, the swipe before this one,
    /// reads better now that this one is known. `before` is the whole text
    /// before the cursor: the engine reads its own window of it, the one the
    /// session is kept in step with.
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
                  let answer = scores(words, text),
                  answer.count == asked.count else { return pool }
            return rescorer.rescore(asked, scores: answer)
        }
        var candidates = ranked(after: before)
        var revised: String?
        let others = otherContexts(previous: previous, alternatives: alternatives)
        if let previous, !others.isEmpty {
            var following = [candidates]
            for context in others {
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

    /// The contexts of the previous swipe's other readings that look-back
    /// weighs, in `read`'s order; empty when there is no look-back.
    static func otherContexts(previous: SwipeLookBackState?, alternatives: Int) -> [String] {
        guard let previous, alternatives > 1, previous.readings.count > 1,
              previous.contexts.count == previous.readings.count else { return [] }
        return Array(previous.contexts.prefix(alternatives).dropFirst())
    }

    /// Every text `read` asks `scores` about for a swipe with `before` and
    /// `previous`, in its order: `before`, then each look-back context. A
    /// text without context is never asked.
    public static func askedContexts(
        before: String, previous: SwipeLookBackState?,
        alternatives: Int = SwipeContextWeights.lookBackAlternatives
    ) -> [String] {
        ([before] + otherContexts(previous: previous, alternatives: alternatives))
            .filter(SwipeContextRescorer.hasContext)
    }

    /// `askedContexts` in the order to prepare them while the finger is still
    /// down: the look-back contexts first and `before` last. The engine keeps
    /// the context it holds and the last four it left, with each one's model
    /// step and band normalisers, so after these the finger-up asks find
    /// `before` held and every look-back context kept. Leaving `before` for
    /// the first look-back context keeps `before` too, so all of them fit
    /// only while `lookBackAlternatives` is four or fewer.
    public static func preparationOrder(
        before: String, previous: SwipeLookBackState?,
        alternatives: Int = SwipeContextWeights.lookBackAlternatives
    ) -> [String] {
        let others = otherContexts(previous: previous, alternatives: alternatives)
            .filter(SwipeContextRescorer.hasContext)
        return SwipeContextRescorer.hasContext(before) ? others + [before] : others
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
