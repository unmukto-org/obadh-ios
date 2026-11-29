import Foundation
import ObadhKeyboardCore

/// A small deterministic generator, so a failing synthetic trace can be
/// reproduced from its seed.
public struct SwipeRandom: Sendable {
    private var state: UInt64

    public init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }

    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in 0..<1.
    public mutating func uniform() -> Float { Float(next() >> 40) / Float(1 << 24) }

    /// Standard normal.
    public mutating func normal() -> Float {
        let u = max(uniform(), 1e-7), v = uniform()
        return (-2 * logf(u)).squareRoot() * cosf(2 * .pi * v)
    }
}

/// Draws the path a person might swipe for a word.
///
/// The model is deliberately simple and every number in it is in key pitches,
/// taken from recordings of people (see docs/swipe-typing.md): the finger aims
/// at each key with some scatter, lands short of the first key's far side and
/// overshoots the last, turns inside sharp corners, drifts sideways between
/// keys, slows at the keys it means, and is sampled at the touch rate.
public struct SwipeTraceSynthesizer: Sendable {
    public struct Style: Sendable {
        /// Multiplies every spread below. 1 is fitted to recorded swipes.
        public var sloppiness: Float = 1
        /// How much carefulness varies from swipe to swipe (log scale).
        /// People are mostly precise and now and then wild; a single spread
        /// cannot be both.
        public var sloppinessVariation: Float = 0.6
        /// Scatter of the aim at the first key, the last key and the keys
        /// between, per axis.
        public var startSpread: Float = 0.21
        public var endSpread: Float = 0.28
        public var keySpread: Float = 0.17
        /// How far past the last key the finger carries on.
        public var endOvershoot: Float = 0.11
        /// How far inside a full reversal the finger turns; less for gentler
        /// corners.
        public var cornerCut: Float = 0.10
        /// Sideways drift between keys.
        public var wobble: Float = 0.36
        /// The whole hand sitting off the keys, per swipe.
        public var handOffset: Float = 0.10
        /// Length, in key pitches, over which the path is smoothed. This is
        /// what rounds the corners.
        public var smoothing: Float = 0.30
        /// Mean speed in key pitches per second, and how much it varies from
        /// swipe to swipe (log scale).
        public var speed: Float = 9
        public var speedVariation: Float = 0.35
        /// How much the finger slows at a key: 0 is constant speed, 1 stops.
        public var dwell: Float = 0.55
        /// Touch samples per second.
        public var sampleRate: Float = 60

        public init() {}
    }

    public var style: Style

    public init(style: Style = Style()) { self.style = style }

    /// A trace for `keys` (lower-case letters; a doubled letter is one key) on
    /// `geometry`, in the geometry's own points.
    public func trace(for keys: String, geometry: SwipeKeyboardGeometry, random: inout SwipeRandom) -> [SwipePoint] {
        var path: [Int] = []
        for byte in keys.utf8 where byte >= 97 && byte <= 122 {
            let key = Int(byte - 97)
            if path.last != key { path.append(key) }
        }
        guard path.count >= 2 else { return [] }
        let s = style
        let pitch = geometry.keyPitch
        let scatter = s.sloppiness * expf(random.normal() * s.sloppinessVariation)
        let centers = path.map { geometry.centers[$0] / pitch }
        let hand = SIMD2<Float>(random.normal(), random.normal()) * s.handOffset * scatter

        // Where the finger actually aims.
        var targets: [SIMD2<Float>] = []
        for (index, center) in centers.enumerated() {
            var target = center + hand
            if index == 0 {
                target += SIMD2(random.normal(), random.normal()) * s.startSpread * scatter
            } else if index == centers.count - 1 {
                let direction = Self.unit(center - centers[index - 1])
                target += direction * (s.endOvershoot + random.normal() * 0.12 * scatter)
                target += SIMD2(random.normal(), random.normal()) * s.endSpread * scatter
            } else {
                let incoming = Self.unit(center - centers[index - 1])
                let outgoing = Self.unit(centers[index + 1] - center)
                // 0 for a straight pass, 1 for a full reversal.
                let sharpness = (1 - (incoming * outgoing).sum()) / 2
                let inside = Self.unit(outgoing - incoming)
                target += inside * s.cornerCut * sharpness * max(0, 1 + random.normal() * 0.5)
                target += SIMD2(random.normal(), random.normal()) * s.keySpread * scatter
            }
            targets.append(target)
        }

        // A dense polyline through the targets, with sideways drift, then
        // smoothed so corners round off.
        let spacing: Float = 0.05
        var dense: [SIMD2<Float>] = []
        var anchor: [Int] = []
        for index in 1..<targets.count {
            let a = targets[index - 1], b = targets[index]
            let length = Self.length(b - a)
            let steps = max(1, Int((length / spacing).rounded(.up)))
            let normal = Self.unit(SIMD2(-(b.y - a.y), b.x - a.x))
            let bow = random.normal() * s.wobble * scatter * min(1, length / 2)
            if index == 1 { anchor.append(0) }
            for step in (index == 1 ? 0 : 1)...steps {
                let fraction = Float(step) / Float(steps)
                dense.append(a + (b - a) * fraction + normal * bow * sinf(.pi * fraction))
            }
            anchor.append(dense.count - 1)
        }
        let window = max(1, Int(s.smoothing / spacing / 2))
        var smooth = dense
        if dense.count > 2 {
            for index in dense.indices {
                // The window shrinks towards the ends so they stay put.
                let reach = min(window, index, dense.count - 1 - index)
                var sum = SIMD2<Float>.zero
                for other in (index - reach)...(index + reach) { sum += dense[other] }
                smooth[index] = sum / Float(2 * reach + 1)
            }
        }

        // Walk the path at a speed that dips at each key.
        let pace = s.speed * expf(random.normal() * s.speedVariation)
        var trace: [SwipePoint] = []
        var time: Float = 0
        var nextSample: Float = 0
        let interval = 1 / s.sampleRate
        var anchorIndex = 0
        for index in smooth.indices {
            if index > 0 {
                while anchorIndex < anchor.count - 1, anchor[anchorIndex + 1] <= index { anchorIndex += 1 }
                // Distance, in samples of the dense path, to the nearest key.
                let before = index - anchor[anchorIndex]
                let after = anchorIndex + 1 < anchor.count ? anchor[anchorIndex + 1] - index : Int.max
                let near = Float(min(before, after)) * spacing
                let slow = 1 - s.dwell * expf(-near * near / 0.18)
                time += Self.length(smooth[index] - smooth[index - 1]) / (pace * max(0.15, slow))
            }
            if time >= nextSample || index == smooth.count - 1 {
                let jitter = SIMD2<Float>(random.normal(), random.normal()) * 0.008
                let point = (smooth[index] + jitter) * pitch
                trace.append(SwipePoint(x: point.x, y: point.y, time: time))
                nextSample = time + interval
            }
        }
        return trace
    }

    private static func length(_ v: SIMD2<Float>) -> Float { (v * v).sum().squareRoot() }

    private static func unit(_ v: SIMD2<Float>) -> SIMD2<Float> {
        let l = length(v)
        return l > 1e-6 ? v / l : .zero
    }
}
