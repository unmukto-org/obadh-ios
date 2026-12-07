import UIKit

/// The mark a swiping finger leaves on the keys: a stroke in the theme's
/// accent that follows the finger and fades out behind it.
///
/// Only the last `lifetime` seconds of the path are drawn, in a few bands that
/// thin and fade with age, so the trail shows where the finger has just been
/// without covering the keys it passed a moment ago. The view never takes
/// touches; it sits above the touch surface and lets everything through.
final class SwipeTrailView: UIView {
    /// How long a point of the trail stays visible.
    static let lifetime: TimeInterval = 0.42

    private struct Band {
        let layer = CAShapeLayer()
        let width: CGFloat
        let alpha: Float
    }

    /// Newest first.
    private let bands = [
        Band(width: 7.5, alpha: 0.85), Band(width: 6.5, alpha: 0.62),
        Band(width: 5.5, alpha: 0.4), Band(width: 4.5, alpha: 0.2)
    ]
    private var samples: [(point: CGPoint, time: TimeInterval)] = []
    /// Offset from a sample's own clock (seconds since touch-down) to media time.
    private var clockOffset: TimeInterval = 0
    private var displayLink: CADisplayLink?
    private var isTracking = false

    var strokeColor: UIColor = .systemBlue {
        didSet { applyColor() }
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isOpaque = false
        backgroundColor = .clear
        isAccessibilityElement = false
        translatesAutoresizingMaskIntoConstraints = false
        for band in bands.reversed() {
            band.layer.fillColor = nil
            band.layer.lineWidth = band.width
            band.layer.lineCap = .round
            band.layer.lineJoin = .round
            band.layer.opacity = band.alpha
            // The path is replaced every frame; an implicit animation between
            // two paths would smear it.
            band.layer.actions = ["path": NSNull(), "strokeColor": NSNull()]
            layer.addSublayer(band.layer)
        }
        applyColor()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    /// Starts a trail with the path so far.
    func begin(with points: [SwipePoint]) {
        samples.removeAll(keepingCapacity: true)
        clockOffset = CACurrentMediaTime() - TimeInterval(points.last?.time ?? 0)
        isTracking = true
        applyColor()
        append(points)
        if displayLink == nil {
            // The tail must keep shortening while the finger rests, when no
            // touch event arrives to redraw it.
            let link = CADisplayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }
    }

    func append(_ points: [SwipePoint]) {
        guard isTracking else { return }
        for point in points {
            samples.append((CGPoint(x: CGFloat(point.x), y: CGFloat(point.y)), clockOffset + TimeInterval(point.time)))
        }
        redraw()
    }

    /// The finger lifted or the swipe was abandoned: let what is left fade.
    func end() {
        guard isTracking else { return }
        isTracking = false
    }

    /// Removes the trail at once, with no fade.
    func clear() {
        isTracking = false
        samples.removeAll()
        displayLink?.invalidate()
        displayLink = nil
        for band in bands { band.layer.path = nil }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { clear() }
    }

    @objc private func tick() {
        redraw()
        if samples.isEmpty, !isTracking {
            displayLink?.invalidate()
            displayLink = nil
        }
    }

    private func applyColor() {
        let color = strokeColor.resolvedColor(with: traitCollection).cgColor
        for band in bands { band.layer.strokeColor = color }
    }

    private func redraw() {
        let now = CACurrentMediaTime()
        let oldest = now - Self.lifetime
        if let firstVisible = samples.firstIndex(where: { $0.time >= oldest }) {
            // Keep one older sample so the tail ends on the path, not short of it.
            if firstVisible > 1 { samples.removeFirst(firstVisible - 1) }
        } else if !isTracking || samples.count > 1 {
            samples.removeAll(keepingCapacity: true)
        }
        guard samples.count > 1 else {
            for band in bands { band.layer.path = nil }
            return
        }
        let span = Self.lifetime / Double(bands.count)
        var upper = samples.count - 1
        for (index, band) in bands.enumerated() {
            let cutoff = now - span * Double(index + 1)
            var lower = upper
            while lower > 0, samples[lower].time >= cutoff { lower -= 1 }
            guard lower < upper else {
                band.layer.path = nil
                continue
            }
            band.layer.path = Self.smoothPath(samples[lower...upper].map(\.point))
            upper = lower
        }
    }

    /// A curve through the midpoints of the samples, so the stroke has no
    /// visible joints where the touch samples are far apart.
    private static func smoothPath(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        path.move(to: points[0])
        guard points.count > 2 else {
            path.addLine(to: points[points.count - 1])
            return path
        }
        for index in 1..<(points.count - 1) {
            let middle = CGPoint(x: (points[index].x + points[index + 1].x) / 2,
                                 y: (points[index].y + points[index + 1].y) / 2)
            path.addQuadCurve(to: middle, control: points[index])
        }
        path.addLine(to: points[points.count - 1])
        return path
    }
}
