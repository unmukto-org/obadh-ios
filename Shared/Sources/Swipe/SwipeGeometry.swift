import Foundation

/// One sample of a finger path, in the keyboard's own points.
public struct SwipePoint: Sendable, Equatable {
    public var x: Float
    public var y: Float
    /// Seconds since the touch began.
    public var time: Float

    public init(x: Float, y: Float, time: Float) {
        self.x = x
        self.y = y
        self.time = time
    }
}

/// Where the 26 letter keys sit. The decoder knows nothing else about the
/// keyboard, so any layout that can report its letter centres can be decoded.
public struct SwipeKeyboardGeometry: Sendable, Equatable {
    /// Centres of `a` through `z`, in the same space as the trace.
    public var centers: [SIMD2<Float>]
    /// Horizontal distance between neighbouring letters in a row. Every
    /// distance in the decoder is measured in this unit, which is what keeps one
    /// set of parameters valid from a small phone to a large tablet.
    public var keyPitch: Float

    public init(centers: [SIMD2<Float>], keyPitch: Float) {
        precondition(centers.count == 26 && keyPitch > 0)
        self.centers = centers
        self.keyPitch = keyPitch
    }

    /// The ordinary QWERTY rows in a `width` by `height` rectangle: ten, nine
    /// and seven letters over equal rows, the second row inset by half a key
    /// and the third by a key and a half.
    public static func qwerty(width: Float, rowHeight: Float, top: Float = 0) -> SwipeKeyboardGeometry {
        let rows = ["qwertyuiop", "asdfghjkl", "zxcvbnm"]
        let pitch = width / 10
        var centers = [SIMD2<Float>](repeating: .zero, count: 26)
        for (rowIndex, row) in rows.enumerated() {
            let inset = [0.5, 1.0, 2.0][rowIndex] as Float
            for (column, letter) in row.utf8.enumerated() {
                centers[Int(letter - 97)] = SIMD2(
                    (inset + Float(column)) * pitch,
                    top + (Float(rowIndex) + 0.5) * rowHeight
                )
            }
        }
        return SwipeKeyboardGeometry(centers: centers, keyPitch: pitch)
    }
}

enum SwipePath {
    /// Total length of a polyline.
    static func length(_ xs: UnsafeBufferPointer<Float>, _ ys: UnsafeBufferPointer<Float>) -> Float {
        var total: Float = 0
        var index = 1
        while index < xs.count {
            let dx = xs[index] - xs[index - 1], dy = ys[index] - ys[index - 1]
            total += (dx * dx + dy * dy).squareRoot()
            index += 1
        }
        return total
    }

    /// Writes `count` points spaced evenly along the polyline into `outX` and
    /// `outY`. A polyline of no length repeats its first point.
    static func resample(
        _ xs: UnsafeBufferPointer<Float>,
        _ ys: UnsafeBufferPointer<Float>,
        length: Float,
        count: Int,
        outX: UnsafeMutablePointer<Float>,
        outY: UnsafeMutablePointer<Float>
    ) {
        let n = xs.count
        guard n > 1, length > 0 else {
            for index in 0..<count {
                outX[index] = n > 0 ? xs[0] : 0
                outY[index] = n > 0 ? ys[0] : 0
            }
            return
        }
        let step = length / Float(count - 1)
        var segment = 1
        var segmentStart: Float = 0
        var dx = xs[1] - xs[0], dy = ys[1] - ys[0]
        var segmentLength = (dx * dx + dy * dy).squareRoot()
        for index in 0..<count {
            let target = min(step * Float(index), length)
            while segment < n - 1, segmentStart + segmentLength < target {
                segmentStart += segmentLength
                segment += 1
                dx = xs[segment] - xs[segment - 1]
                dy = ys[segment] - ys[segment - 1]
                segmentLength = (dx * dx + dy * dy).squareRoot()
            }
            let fraction = segmentLength > 0 ? min(1, max(0, (target - segmentStart) / segmentLength)) : 0
            outX[index] = xs[segment - 1] + dx * fraction
            outY[index] = ys[segment - 1] + dy * fraction
        }
    }
}
