import CoreGraphics
import Foundation

/// Space-bar cursor acceleration from UIKitCore 26.5: each movement is scaled by
/// `1 + g(v)`, where `v` is the speed in points per display frame, so slow
/// drags stay precise and quick sweeps cover more text. The curve is
/// continuous at 2 and 5 points per frame. Speed is normalised to a 120 Hz
/// frame from the touch timestamps, so coarse or coalesced touch events are
/// not mistaken for a fast sweep.
enum KeyboardCursorAcceleration {
    static let frameDuration: TimeInterval = 1.0 / 120

    static func gain(forSpeed speed: CGFloat) -> CGFloat {
        let v = abs(speed)
        if v <= 2 { return 0.04 * v * v }
        if v <= 5 { return 0.16 * v - 0.16 }
        return (0.2048 * v - 0.6144).squareRoot()
    }

    /// `delta` points moved over `interval` seconds.
    static func accelerated(_ delta: CGFloat, over interval: TimeInterval) -> CGFloat {
        let frames = max(interval / frameDuration, 0.5)
        let speed = delta / CGFloat(frames)
        return delta * (1 + gain(forSpeed: speed))
    }
}
