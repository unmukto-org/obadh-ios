import ImageIO
import UIKit

/// Decodes one animation a frame at a time.
///
/// The usual shortcut, `UIImage.animatedImage`, decodes every frame up front: a
/// 220px, 40-frame GIF becomes about 8 MB, and a screenful of them is more than
/// a keyboard extension is allowed to use. Here a cell holds its compressed
/// bytes and exactly one decoded frame, already scaled to the cell.
final class MediaFrameSource: @unchecked Sendable {
    private let source: CGImageSource
    private let maxPixelSize: Int
    let frameCount: Int
    let delays: [Double]
    // ImageIO sources are not safe to decode from two threads at once.
    private let lock = NSLock()

    init?(data: Data, maxPixelSize: Int) {
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options) else { return nil }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { return nil }
        self.source = source
        self.maxPixelSize = max(16, maxPixelSize)
        frameCount = count
        delays = count == 1 ? [0] : (0..<count).map { Self.delay(source, $0) }
    }

    /// The frame, composited and no larger than the cell needs. Runs off the main thread.
    func frame(at index: Int) -> CGImage? {
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: false
        ] as CFDictionary
        return lock.withLock { CGImageSourceCreateThumbnailAtIndex(source, index, options) }
    }

    private static func delay(_ source: CGImageSource, _ index: Int) -> Double {
        let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
        var value: Double?
        if let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any] {
            value = (gif[kCGImagePropertyGIFUnclampedDelayTime] as? Double) ?? (gif[kCGImagePropertyGIFDelayTime] as? Double)
        } else if let webp = properties?[kCGImagePropertyWebPDictionary] as? [CFString: Any] {
            value = (webp[kCGImagePropertyWebPUnclampedDelayTime] as? Double) ?? (webp[kCGImagePropertyWebPDelayTime] as? Double)
        }
        // Browsers treat very short delays as 100 ms; so does every GIF author.
        guard let value, value >= 0.02 else { return 0.1 }
        return min(value, 2)
    }
}

/// Shows a `MediaFrameSource` in a layer. Animation is driven by one shared
/// display link for the whole grid, and only while this player is active.
@MainActor
final class MediaFramePlayer {
    private static let decodeQueue = DispatchQueue(label: "org.unmukto.obadh.media.decode", qos: .userInitiated,
                                                   attributes: .concurrent)

    private let source: MediaFrameSource
    private weak var layer: CALayer?
    private var index = 0
    private var nextFrameTime: CFTimeInterval = 0
    private var decoding = false
    private var generation = 0
    private(set) var isAnimating = false

    init(source: MediaFrameSource, layer: CALayer) {
        self.source = source
        self.layer = layer
    }

    var canAnimate: Bool { source.frameCount > 1 }

    /// Draws the first frame, once.
    func showFirstFrame() {
        guard layer?.contents == nil else { return }
        decode(0) { _ in }
    }

    func start() {
        guard canAnimate, !isAnimating else { return }
        isAnimating = true
        nextFrameTime = 0
        MediaAnimationClock.shared.add(self)
    }

    func stop() {
        guard isAnimating else { return }
        isAnimating = false
        MediaAnimationClock.shared.remove(self)
    }

    /// Ends all work for a cell that is being reused or has left the screen.
    func invalidate() {
        stop()
        generation += 1
        layer = nil
    }

    fileprivate func tick(_ now: CFTimeInterval) {
        guard isAnimating, !decoding, now >= nextFrameTime else { return }
        let next = (index + 1) % source.frameCount
        decode(next) { [weak self] shown in
            guard let self, shown else { return }
            self.index = next
            // A late frame is not chased: the next one is timed from now.
            self.nextFrameTime = CACurrentMediaTime() + self.source.delays[next]
        }
    }

    private func decode(_ frame: Int, completion: @escaping @MainActor (Bool) -> Void) {
        decoding = true
        let generation = generation, source = source
        Self.decodeQueue.async { [weak self] in
            let image = source.frame(at: frame)
            DispatchQueue.main.async {
                guard let self else { return }
                self.decoding = false
                guard generation == self.generation, let image, let layer = self.layer else {
                    completion(false)
                    return
                }
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                layer.contents = image
                CATransaction.commit()
                completion(true)
            }
        }
    }
}

/// One display link for every animating cell. It runs only while something is
/// animating and stops itself the moment nothing is.
@MainActor
final class MediaAnimationClock {
    static let shared = MediaAnimationClock()
    private var link: CADisplayLink?
    private var players: [ObjectIdentifier: MediaFramePlayer] = [:]

    var activeCount: Int { players.count }

    func add(_ player: MediaFramePlayer) {
        players[ObjectIdentifier(player)] = player
        guard link == nil else { return }
        let link = CADisplayLink(target: Proxy(self), selector: #selector(Proxy.step(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30, preferred: 30)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func remove(_ player: MediaFramePlayer) {
        players[ObjectIdentifier(player)] = nil
        if players.isEmpty { stop() }
    }

    func stop() {
        link?.invalidate()
        link = nil
        players.removeAll()
    }

    fileprivate func step(_ now: CFTimeInterval) {
        for player in players.values { player.tick(now) }
    }

    /// The display link retains its target; this keeps it from retaining the clock.
    private final class Proxy: NSObject {
        weak var clock: MediaAnimationClock?
        init(_ clock: MediaAnimationClock) { self.clock = clock }
        @MainActor @objc func step(_ link: CADisplayLink) { clock?.step(link.targetTimestamp) }
    }
}
