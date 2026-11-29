import Foundation

public struct SwipeCandidate: Sendable, Equatable {
    /// What a commit inserts.
    public let text: String
    /// The key path that matched, as lower-case letters.
    public let keys: String
    /// Log score. Only differences between candidates of one decode mean
    /// anything.
    public let score: Float
    /// Natural log of the word's count in the vocabulary.
    public let logFrequency: Float

    public init(text: String, keys: String, score: Float, logFrequency: Float = 0) {
        self.text = text
        self.keys = keys
        self.score = score
        self.logFrequency = logFrequency
    }
}

/// Turns a finger path into ranked words.
///
/// The starting point is the template matching of SHARK2 (Kristensson and
/// Zhai, 2004): every word has an ideal path through the centres of its keys,
/// and a gesture is read as the word whose ideal path it most resembles,
/// weighted by how common the word is. Three passes keep it fast on a large
/// vocabulary and make it sharper than plain template matching:
///
/// 1. Only words whose first and last keys lie near the ends of the gesture,
///    and whose ideal path is about as long as the gesture, are looked at.
/// 2. Those are ranked by the distance between the gesture and the ideal path,
///    both resampled to the same number of evenly spaced points.
/// 3. The best few are aligned key by key: each key of the word is matched to
///    one point of the gesture, in order, so a finger that cut a corner or
///    overshot a key still lines up. The alignment yields measurements (how
///    far each key was missed, where the finger slowed, which turns of the
///    gesture no key explains) that a small linear model, fitted to recordings
///    of people swiping, turns into the final score.
public struct SwipeDecoder: Sendable {
    public struct Parameters: Sendable {
        /// Points each path is resampled to.
        public var sampleCount = 48
        /// How far, in key pitches, the gesture may start or end from a word's
        /// first or last key.
        public var endRadius: Float = 1.45
        /// A word is considered when its ideal path is within these multiples
        /// of the gesture's length, give or take `lengthSlack` key pitches.
        public var minimumLengthRatio: Float = 0.62
        public var maximumLengthRatio: Float = 1.55
        public var lengthSlack: Float = 1.2
        /// Candidates carried into the alignment.
        public var refineCount = 96
        /// Spread of a finger around the ideal path in the second pass, and of
        /// the first and last touch around their keys.
        public var coarseSigma: Float = 0.55
        public var endSigma: Float = 0.62
        /// Weight of the word's log frequency in the second pass.
        public var frequencyWeight: Float = 0.55
        /// Spread around a key passed on the way, and around the straight line
        /// between two keys, when choosing the alignment.
        public var visitSigma: Float = 0.9
        public var pathSigma: Float = 0.35
        /// Paths shorter than this many key pitches are not swipes.
        public var minimumLength: Float = 0.7
        /// One weight per `SwipeDecoder.Feature`.
        public var weights: [Float] = SwipeDecoderWeights.standard

        public init() {}
    }

    /// What the alignment measures about one candidate. Distances are in key
    /// pitches; the order is the order of `Parameters.weights`.
    public enum Feature: Int, CaseIterable, Sendable {
        /// Natural log of the word's frequency.
        case logFrequency
        /// Mean squared distance between evenly spaced points (pass 2).
        case coarse
        /// Mean squared distance of the gesture from the line between the two
        /// keys each of its points is aligned between.
        case path
        /// Squared miss of the keys between the first and the last: mean,
        /// total and worst.
        case visitMean, visitTotal, visitWorst
        /// Where the gesture starts relative to the first key: along the
        /// direction of travel (signed, and squared) and across it (squared).
        case startAlong, startAlongSquared, startAcrossSquared
        /// The same for where it ends, relative to the last key.
        case endAlong, endAlongSquared, endAcrossSquared
        /// Log of gesture length over ideal length, and its square.
        case lengthRatio, lengthRatioSquared
        /// Keys on the path.
        case keyCount
        /// How far inside the corner, on average, the finger turned at keys
        /// where the ideal path turns.
        case cornerCut
        /// Finger speed at the keys between the ends, relative to its mean
        /// speed. A finger slows at the keys it means.
        case keySpeed
        /// Turns of the gesture that no key of the word explains.
        case unexplainedTurns
        /// Keys where the ideal path turns sharply but the gesture does not.
        case missingTurns
        /// `path` and `coarse` scaled by the gesture's length, so long
        /// gestures can count for more than short ones.
        case pathTotal, coarseTotal
        /// Keys on the path that sit on the straight line between their
        /// neighbours, which a gesture cannot show having visited.
        case passedThroughKeys
        /// The fastest the finger crossed any key between the ends.
        case keySpeedWorst
        /// Square roots of the squared distances above. A squared distance
        /// alone lets one wild sample outvote everything else; with its root
        /// beside it the model can grow more slowly for large misses.
        case coarseRoot, pathRoot, visitMeanRoot, visitTotalRoot, visitWorstRoot
        case startAlongAbsolute, startAcrossAbsolute, endAlongAbsolute, endAcrossAbsolute
        case lengthRatioAbsolute, pathTotalRoot, coarseTotalRoot
    }

    public let lexicon: SwipeLexicon
    public var parameters: Parameters

    public init(lexicon: SwipeLexicon, parameters: Parameters = Parameters()) {
        self.lexicon = lexicon
        self.parameters = parameters
    }

    /// Ranked words for `trace`, best first, at most `limit`. The decoder
    /// reads the path alone; what the sentence adds is `SwipeContextRescorer`'s.
    public func decode(
        _ trace: [SwipePoint],
        geometry: SwipeKeyboardGeometry,
        limit: Int = 4
    ) -> [SwipeCandidate] {
        let weights = parameters.weights
        precondition(weights.count == Feature.allCases.count)
        var scored: [(text: String, keys: String, score: Float, logFrequency: Float)] = []
        measure(trace, geometry: geometry) { text, keys, features in
            var score: Float = 0
            for index in 0..<weights.count { score += weights[index] * features[index] }
            scored.append((text(), keys(), score, features[Feature.logFrequency.rawValue]))
        }
        scored.sort { $0.score > $1.score }
        var seen = Set<String>()
        var output: [SwipeCandidate] = []
        for candidate in scored where seen.insert(candidate.text).inserted {
            output.append(SwipeCandidate(
                text: candidate.text, keys: candidate.keys, score: candidate.score,
                logFrequency: candidate.logFrequency))
            if output.count == limit { break }
        }
        return output
    }

    /// The measurements behind `decode`, for fitting the weights offline.
    public func candidateFeatures(
        _ trace: [SwipePoint],
        geometry: SwipeKeyboardGeometry
    ) -> [(text: String, keys: String, features: [Float])] {
        var output: [(text: String, keys: String, features: [Float])] = []
        measure(trace, geometry: geometry) { text, keys, features in
            output.append((text(), keys(), Array(features)))
        }
        return output
    }

    // MARK: Passes

    private struct Survivor {
        var index: Int
        var score: Float
        var coarse: Float
    }

    private func measure(
        _ trace: [SwipePoint],
        geometry: SwipeKeyboardGeometry,
        emit: (_ text: () -> String, _ keys: () -> String, _ features: UnsafeBufferPointer<Float>) -> Void
    ) {
        let p = parameters
        let n = p.sampleCount
        let scale = 1 / geometry.keyPitch
        // Everything below is in key pitches.
        var xs = [Float](), ys = [Float](), ts = [Float]()
        xs.reserveCapacity(trace.count)
        ys.reserveCapacity(trace.count)
        ts.reserveCapacity(trace.count)
        for point in trace {
            let x = point.x * scale, y = point.y * scale
            if let lastX = xs.last, let lastY = ys.last, lastX == x, lastY == y {
                continue
            }
            xs.append(x)
            ys.append(y)
            ts.append(point.time)
        }
        guard xs.count >= 2 else { return }
        var gx = [Float](repeating: 0, count: n), gy = [Float](repeating: 0, count: n)
        var speed = [Float](repeating: 1, count: n)
        let gestureLength = Self.resample(xs, ys, ts, count: n, outX: &gx, outY: &gy, outSpeed: &speed)
        guard gestureLength >= p.minimumLength else { return }
        let turn = Self.turns(gx, gy)

        var cx = [Float](repeating: 0, count: 26), cy = [Float](repeating: 0, count: 26)
        for key in 0..<26 {
            cx[key] = geometry.centers[key].x * scale
            cy[key] = geometry.centers[key].y * scale
        }
        var keyDistance = [Float](repeating: 0, count: 26 * 26)
        for a in 0..<26 {
            for b in 0..<26 {
                let dx = cx[a] - cx[b], dy = cy[a] - cy[b]
                keyDistance[a * 26 + b] = (dx * dx + dy * dy).squareRoot()
            }
        }

        // Keys near enough to each end, with the squared distance to them.
        var starts: [(key: Int, squared: Float)] = [], ends: [(key: Int, squared: Float)] = []
        let radiusSquared = p.endRadius * p.endRadius
        for key in 0..<26 {
            let sx = cx[key] - gx[0], sy = cy[key] - gy[0]
            let ex = cx[key] - gx[n - 1], ey = cy[key] - gy[n - 1]
            let s = sx * sx + sy * sy, e = ex * ex + ey * ey
            if s <= radiusSquared { starts.append((key, s)) }
            if e <= radiusSquared { ends.append((key, e)) }
        }
        guard !starts.isEmpty, !ends.isEmpty else { return }

        let minimumIdeal = gestureLength * p.minimumLengthRatio - p.lengthSlack
        let maximumIdeal = gestureLength * p.maximumLengthRatio + p.lengthSlack
        let coarseScale = 1 / (2 * p.coarseSigma * p.coarseSigma)
        let endScale = 1 / (2 * p.endSigma * p.endSigma)
        let frequencyScale = p.frequencyWeight / 16

        var best: [Survivor] = []
        best.reserveCapacity(p.refineCount + 1)
        var worstKept = -Float.infinity

        var px = [Float](repeating: 0, count: 32), py = [Float](repeating: 0, count: 32)
        var tx = [Float](repeating: 0, count: n), ty = [Float](repeating: 0, count: n)

        lexicon.data.withUnsafeBytes { raw in
            let entries = lexicon.entriesOffset, blob = lexicon.blobOffset
            for start in starts {
                for end in ends {
                    let bucket = start.key * 26 + end.key
                    let from = Int(UInt32(littleEndian: raw.loadUnaligned(
                        fromByteOffset: SwipeLexicon.headerSize + bucket * 4, as: UInt32.self)))
                    let to = Int(UInt32(littleEndian: raw.loadUnaligned(
                        fromByteOffset: SwipeLexicon.headerSize + (bucket + 1) * 4, as: UInt32.self)))
                    guard from < to else { continue }
                    let endCost = (start.squared + end.squared) * endScale
                    for index in from..<to {
                        let offset = entries + index * SwipeLexicon.entrySize
                        let keyStart = blob + Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
                        let keyCount = Int(raw[offset + 4])
                        guard keyCount <= 32 else { continue }
                        var ideal: Float = 0
                        var previous = Int(raw[keyStart])
                        for k in 1..<keyCount {
                            let key = Int(raw[keyStart + k])
                            ideal += keyDistance[previous * 26 + key]
                            previous = key
                        }
                        guard ideal >= minimumIdeal, ideal <= maximumIdeal else { continue }
                        let prior = Float(raw[offset + 6]) * frequencyScale
                        // The best this word could still score: skip the
                        // resampling when even a perfect path would not place.
                        guard best.count < p.refineCount || prior - endCost > worstKept else { continue }
                        for k in 0..<keyCount {
                            let key = Int(raw[keyStart + k])
                            px[k] = cx[key]
                            py[k] = cy[key]
                        }
                        px.withUnsafeBufferPointer { x in
                            py.withUnsafeBufferPointer { y in
                                SwipePath.resample(
                                    UnsafeBufferPointer(rebasing: x[0..<keyCount]),
                                    UnsafeBufferPointer(rebasing: y[0..<keyCount]),
                                    length: ideal, count: n, outX: &tx, outY: &ty)
                            }
                        }
                        var sum: Float = 0
                        for i in 0..<n {
                            let dx = gx[i] - tx[i], dy = gy[i] - ty[i]
                            sum += dx * dx + dy * dy
                        }
                        let coarse = sum / Float(n)
                        let score = prior - endCost - coarse * coarseScale
                        if best.count < p.refineCount {
                            best.append(Survivor(index: index, score: score, coarse: coarse))
                            if best.count == p.refineCount { worstKept = best.map(\.score).min()! }
                        } else if score > worstKept {
                            var worst = 0
                            for i in 1..<best.count where best[i].score < best[worst].score { worst = i }
                            best[worst] = Survivor(index: index, score: score, coarse: coarse)
                            worstKept = best.map(\.score).min()!
                        }
                    }
                }
            }

            let visitScale = 1 / (2 * p.visitSigma * p.visitSigma)
            let pathScale = 1 / (Float(n) * 2 * p.pathSigma * p.pathSigma)
            var cost = [Float](repeating: .infinity, count: 32 * n)
            var from = [UInt8](repeating: 0, count: 32 * n)
            var prefix = [Float](repeating: 0, count: 32 * n)
            var matched = [Int](repeating: 0, count: 32)
            var features = [Float](repeating: 0, count: Feature.allCases.count)

            for candidate in best {
                let offset = entries + candidate.index * SwipeLexicon.entrySize
                let keyStart = blob + Int(UInt32(littleEndian: raw.loadUnaligned(fromByteOffset: offset, as: UInt32.self)))
                let m = Int(raw[offset + 4])
                var ideal: Float = 0
                for k in 0..<m {
                    let key = Int(raw[keyStart + k])
                    px[k] = cx[key]
                    py[k] = cy[key]
                    if k > 0 { ideal += keyDistance[Int(raw[keyStart + k - 1]) * 26 + key] }
                }

                // Alignment. cost[k][t] is the cheapest way for key k to be
                // matched to sample t; the first key is sample 0 and the last
                // is the final sample. prefix[k][t] sums the squared distance
                // of samples 0...t from the line between keys k - 1 and k.
                for t in 0..<n { cost[t] = .infinity }
                cost[0] = 0
                for k in 1..<m {
                    let ax = px[k - 1], ay = py[k - 1], bx = px[k], by = py[k]
                    let sx = bx - ax, sy = by - ay
                    let inverse = 1 / max(sx * sx + sy * sy, 1e-6)
                    let last = k == m - 1
                    let row = k * n, above = row - n
                    var total: Float = 0
                    // `running` is the cheapest way to have left the previous
                    // key at or before this sample.
                    var running = Float.infinity
                    var runningAt = 0
                    for t in 0..<n {
                        let leaving = cost[above + t] - total * pathScale
                        if leaving < running {
                            running = leaving
                            runningAt = t
                        }
                        let qx = gx[t] - ax, qy = gy[t] - ay
                        let along = min(1, max(0, (qx * sx + qy * sy) * inverse))
                        let ox = qx - along * sx, oy = qy - along * sy
                        total += ox * ox + oy * oy
                        prefix[row + t] = total
                        let vx = gx[t] - bx, vy = gy[t] - by
                        let visit = last ? 0 : (vx * vx + vy * vy) * visitScale
                        cost[row + t] = running + total * pathScale + visit
                        from[row + t] = UInt8(runningAt)
                    }
                }
                matched[m - 1] = n - 1
                for k in stride(from: m - 1, to: 0, by: -1) {
                    matched[k - 1] = Int(from[k * n + matched[k]])
                }

                // Measurements along the alignment.
                var pathSum: Float = 0
                for k in 1..<m {
                    let a = matched[k - 1], b = matched[k]
                    let before = a > 0 ? prefix[k * n + a - 1] : 0
                    pathSum += prefix[k * n + b] - before
                }
                var visitSum: Float = 0, visitWorst: Float = 0, cornerCut: Float = 0
                var keySpeed: Float = 0, missingTurns: Float = 0, passedThrough: Float = 0
                var keySpeedWorst: Float = 0
                var corners: Float = 0
                if m > 2 {
                    for k in 1..<(m - 1) {
                        let t = matched[k]
                        let vx = gx[t] - px[k], vy = gy[t] - py[k]
                        let squared = vx * vx + vy * vy
                        visitSum += squared
                        visitWorst = max(visitWorst, squared)
                        keySpeed += min(speed[t], 2)
                        keySpeedWorst = max(keySpeedWorst, min(speed[t], 2))
                        // The turn of the ideal path at this key.
                        let inX = px[k] - px[k - 1], inY = py[k] - py[k - 1]
                        let outX = px[k + 1] - px[k], outY = py[k + 1] - py[k]
                        let inLength = (inX * inX + inY * inY).squareRoot()
                        let outLength = (outX * outX + outY * outY).squareRoot()
                        let cosine = (inX * outX + inY * outY) / max(inLength * outLength, 1e-6)
                        if cosine > 0.94 {
                            passedThrough += 1
                        } else {
                            // Towards the inside of the corner.
                            var bisX = outX / max(outLength, 1e-6) - inX / max(inLength, 1e-6)
                            var bisY = outY / max(outLength, 1e-6) - inY / max(inLength, 1e-6)
                            let bisLength = (bisX * bisX + bisY * bisY).squareRoot()
                            if bisLength > 1e-4 {
                                bisX /= bisLength
                                bisY /= bisLength
                                cornerCut += vx * bisX + vy * bisY
                                corners += 1
                            }
                            if cosine < 0.2 {
                                var sharpest: Float = 0
                                for near in max(0, t - 3)...min(n - 1, t + 3) { sharpest = max(sharpest, turn[near]) }
                                if sharpest < 0.6 { missingTurns += 1 }
                            }
                        }
                    }
                }
                var unexplained: Float = 0
                for t in 3..<(n - 3) where turn[t] > 1.0 && turn[t] >= turn[t - 1] && turn[t] > turn[t + 1] {
                    var explained = false
                    for k in 0..<m where abs(matched[k] - t) <= 3 { explained = true }
                    if !explained { unexplained += 1 }
                }

                func relative(_ x: Float, _ y: Float, from key: Int, toward other: Int) -> (along: Float, across: Float) {
                    var dx = px[other] - px[key], dy = py[other] - py[key]
                    let length = (dx * dx + dy * dy).squareRoot()
                    dx /= max(length, 1e-6)
                    dy /= max(length, 1e-6)
                    let ox = x - px[key], oy = y - py[key]
                    return (ox * dx + oy * dy, oy * dx - ox * dy)
                }
                // Positive `startAlong` is towards the second key. Positive
                // `endAlong` is past the last key, away from the one before.
                let startOffset = relative(gx[0], gy[0], from: 0, toward: 1)
                let endOffset = relative(gx[n - 1], gy[n - 1], from: m - 1, toward: m - 2)
                let ratio = Float(log(Double(max(gestureLength, 0.05) / max(ideal, 0.05))))
                let interior = Float(max(1, m - 2))

                features[Feature.logFrequency.rawValue] = Float(raw[offset + 6]) / 16
                features[Feature.coarse.rawValue] = candidate.coarse
                features[Feature.path.rawValue] = pathSum / Float(n)
                features[Feature.visitMean.rawValue] = visitSum / interior
                features[Feature.visitTotal.rawValue] = visitSum
                features[Feature.visitWorst.rawValue] = visitWorst
                features[Feature.startAlong.rawValue] = startOffset.along
                features[Feature.startAlongSquared.rawValue] = startOffset.along * startOffset.along
                features[Feature.startAcrossSquared.rawValue] = startOffset.across * startOffset.across
                features[Feature.endAlong.rawValue] = -endOffset.along
                features[Feature.endAlongSquared.rawValue] = endOffset.along * endOffset.along
                features[Feature.endAcrossSquared.rawValue] = endOffset.across * endOffset.across
                features[Feature.lengthRatio.rawValue] = ratio
                features[Feature.lengthRatioSquared.rawValue] = ratio * ratio
                features[Feature.keyCount.rawValue] = Float(m)
                features[Feature.cornerCut.rawValue] = corners > 0 ? cornerCut / corners : 0
                features[Feature.keySpeed.rawValue] = m > 2 ? keySpeed / interior : 1
                features[Feature.unexplainedTurns.rawValue] = unexplained
                features[Feature.missingTurns.rawValue] = missingTurns
                features[Feature.pathTotal.rawValue] = pathSum / Float(n) * gestureLength
                features[Feature.coarseTotal.rawValue] = candidate.coarse * gestureLength
                features[Feature.passedThroughKeys.rawValue] = passedThrough
                features[Feature.keySpeedWorst.rawValue] = m > 2 ? keySpeedWorst : 1
                let roots: [(Feature, Feature)] = [
                    (.coarse, .coarseRoot), (.path, .pathRoot), (.visitMean, .visitMeanRoot),
                    (.visitTotal, .visitTotalRoot), (.visitWorst, .visitWorstRoot),
                    (.startAlongSquared, .startAlongAbsolute), (.startAcrossSquared, .startAcrossAbsolute),
                    (.endAlongSquared, .endAlongAbsolute), (.endAcrossSquared, .endAcrossAbsolute),
                    (.lengthRatioSquared, .lengthRatioAbsolute), (.pathTotal, .pathTotalRoot),
                    (.coarseTotal, .coarseTotalRoot)
                ]
                for (squared, root) in roots {
                    features[root.rawValue] = features[squared.rawValue].squareRoot()
                }

                let index = candidate.index
                features.withUnsafeBufferPointer { buffer in
                    emit({ lexicon.text(at: index, in: raw) }, { lexicon.keys(at: index, in: raw) }, buffer)
                }
            }
        }
    }

    // MARK: Gesture preparation

    /// Resamples the gesture to `count` points evenly spaced along its length
    /// and reports the finger's speed at each, relative to its mean speed (1
    /// everywhere when the trace carries no usable times). Returns the length.
    private static func resample(
        _ xs: [Float], _ ys: [Float], _ ts: [Float], count: Int,
        outX: inout [Float], outY: inout [Float], outSpeed: inout [Float]
    ) -> Float {
        let length = xs.withUnsafeBufferPointer { x in ys.withUnsafeBufferPointer { y in SwipePath.length(x, y) } }
        guard length > 0 else { return 0 }
        var times = [Float](repeating: 0, count: count)
        let step = length / Float(count - 1)
        var segment = 1
        var segmentStart: Float = 0
        var dx = xs[1] - xs[0], dy = ys[1] - ys[0]
        var segmentLength = (dx * dx + dy * dy).squareRoot()
        for index in 0..<count {
            let target = min(step * Float(index), length)
            while segment < xs.count - 1, segmentStart + segmentLength < target {
                segmentStart += segmentLength
                segment += 1
                dx = xs[segment] - xs[segment - 1]
                dy = ys[segment] - ys[segment - 1]
                segmentLength = (dx * dx + dy * dy).squareRoot()
            }
            let fraction = segmentLength > 0 ? min(1, max(0, (target - segmentStart) / segmentLength)) : 0
            outX[index] = xs[segment - 1] + dx * fraction
            outY[index] = ys[segment - 1] + dy * fraction
            times[index] = ts[segment - 1] + (ts[segment] - ts[segment - 1]) * fraction
        }
        let duration = times[count - 1] - times[0]
        guard duration > 0.02 else { return length }
        let mean = length / duration
        for index in 0..<count {
            let a = max(0, index - 1), b = min(count - 1, index + 1)
            let elapsed = times[b] - times[a]
            let local = elapsed > 1e-4 ? step * Float(b - a) / elapsed : mean * 4
            outSpeed[index] = min(4, local / mean)
        }
        return length
    }

    /// How sharply the gesture turns at each sample, in radians, looking two
    /// samples back and two ahead.
    private static func turns(_ gx: [Float], _ gy: [Float]) -> [Float] {
        let n = gx.count
        var turn = [Float](repeating: 0, count: n)
        guard n > 4 else { return turn }
        for t in 2..<(n - 2) {
            let ax = gx[t] - gx[t - 2], ay = gy[t] - gy[t - 2]
            let bx = gx[t + 2] - gx[t], by = gy[t + 2] - gy[t]
            turn[t] = abs(atan2f(ax * by - ay * bx, ax * bx + ay * by))
        }
        return turn
    }
}
