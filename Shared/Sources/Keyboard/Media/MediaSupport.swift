import ImageIO
import UIKit

/// Delivery to the system pasteboard: one item, this device only, gone after a
/// few minutes. Needs Full Access; without it the write is refused.
struct SystemMediaPasteboard: MediaPasteboard {
    func write(_ data: Data, type: String, expiresAfter: TimeInterval) async -> Bool {
        await MainActor.run {
            let pasteboard = UIPasteboard.general
            let before = pasteboard.changeCount
            pasteboard.setItems([[type: data]], options: [
                .localOnly: true,
                .expirationDate: Date().addingTimeInterval(expiresAfter)
            ])
            // Without Full Access the write is silently dropped; the count tells.
            return pasteboard.changeCount != before
        }
    }
}

/// KLIPY's official "Powered by KLIPY" marks, unmodified files, scaled for
/// display. The originals are 4867 pixels wide, so they are never decoded at
/// full size: that alone would cost about 16 MB.
@MainActor
enum KlipyMark {
    static let aspectRatio: CGFloat = 4867.0 / 828.0
    private static var cache: [String: UIImage] = [:]

    static func image(dark: Bool, height: CGFloat, scale: CGFloat, bundle: Bundle) -> UIImage? {
        let name = dark ? "klipy_powered_white" : "klipy_powered_black"
        let pixels = Int((height * aspectRatio * scale).rounded(.up))
        let key = "\(name)@\(pixels)"
        if let cached = cache[key] { return cached }
        guard let url = bundle.url(forResource: name, withExtension: "png"),
              let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: pixels,
                  kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        let result = UIImage(cgImage: image, scale: scale, orientation: .up)
        cache[key] = result
        return result
    }

    static func purge() { cache.removeAll() }
}

/// Everything the picker needs from outside, so tests and DEBUG fixtures can
/// swap the network, the pasteboard and the stored preferences.
@MainActor
struct MediaEnvironment {
    /// A KLIPY key was built in. Without one the feature does not appear at all.
    var isConfigured: Bool
    var hasFullAccess: () -> Bool
    var isEnabled: () -> Bool
    var enable: () -> Void
    /// A client for the current identifier, or nil when unavailable.
    var makeClient: () -> KlipyClient?
    var pasteboard: MediaPasteboard
    var recents: MediaRecentStore
    var reduceMotion: () -> Bool = {
        UIAccessibility.isReduceMotionEnabled || !UIAccessibility.isVideoAutoplayEnabled
    }

    static let unavailable = MediaEnvironment(
        isConfigured: false, hasFullAccess: { false }, isEnabled: { false }, enable: {},
        makeClient: { nil }, pasteboard: SystemMediaPasteboard(), recents: MediaRecentStore())
}
