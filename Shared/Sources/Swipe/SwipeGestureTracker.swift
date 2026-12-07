import CoreGraphics

/// Decides whether a finger that landed on a letter is tapping or swiping, and
/// keeps the path while it decides.
///
/// A touch is a tap until it has travelled a clear distance from where it
/// landed. Until then nothing about tap typing changes: the key highlights,
/// a small roll of the fingertip keeps its key, and a short slide onto a
/// neighbour types the neighbour. The distance is measured as the crow flies
/// from the landing point, never along the path, so a finger that trembles in
/// place for a long press cannot add its way to a swipe.
public struct SwipeGestureTracker: Sendable {
    /// How far the finger must get from where it landed, in key pitches. The
    /// next letter in a row is 1.0 away, so sliding onto a neighbour and
    /// lifting stays a slide; reaching the key after it is a swipe.
    public static let startDistanceInKeyPitches: Float = 1.15
    /// Paths are capped here. At 120 samples a second this is over half a
    /// minute of swiping; past it, new samples replace the last one.
    static let maximumPointCount = 4096

    public let startDistance: Float
    public private(set) var points: [SwipePoint]
    public private(set) var isSwiping = false

    public init(origin: SwipePoint, startDistance: Float) {
        self.startDistance = startDistance
        points = [origin]
    }

    /// Adds a sample. Returns true for the one sample that turns the touch
    /// into a swipe.
    public mutating func add(_ point: SwipePoint) -> Bool {
        if points.count < Self.maximumPointCount {
            points.append(point)
        } else {
            points[points.count - 1] = point
        }
        guard !isSwiping else { return false }
        let dx = point.x - points[0].x, dy = point.y - points[0].y
        guard dx * dx + dy * dy >= startDistance * startDistance else { return false }
        isSwiping = true
        return true
    }
}

extension SwipeKeyboardGeometry {
    /// The letter centres of a laid-out keyboard, or nil when it is not
    /// showing all 26 letters (a number or symbol page).
    init?(rows: [[KeyboardTouchKeyRegion]]) {
        var centers = [SIMD2<Float>](repeating: .zero, count: 26)
        var found = [Bool](repeating: false, count: 26)
        for row in rows {
            for region in row {
                guard case let .character(value) = region.key,
                      let letter = value.lowercased().utf8.first, value.utf8.count == 1,
                      letter >= 97, letter <= 122 else { continue }
                centers[Int(letter - 97)] = SIMD2(Float(region.visualFrame.midX), Float(region.visualFrame.midY))
                found[Int(letter - 97)] = true
            }
        }
        guard !found.contains(false) else { return nil }
        // q and w are neighbours on every layout Obadh draws.
        let pitch = abs(centers[22].x - centers[16].x)
        guard pitch > 1 else { return nil }
        self.init(centers: centers, keyPitch: pitch)
    }
}
