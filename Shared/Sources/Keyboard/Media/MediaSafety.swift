import Foundation

/// Bounds and container checks applied before anything is decoded, cached or
/// copied. No decoder and no UIKit: every rule here is unit-tested off-device.
enum MediaSafety {
    static let maxMediaBytes = 5 * 1024 * 1024
    /// A copy this small is preferred even over a sharper one. The pasteboard
    /// keeps the bytes in the keyboard's own process until they are replaced
    /// (measured live: about one times the file, and the previous copy lingers
    /// for a while as well).
    static let preferredCopyBytes = 3 * 1024 * 1024
    static let maxThumbnailBytes = 512 * 1024
    static let maxJSONBytes = 1024 * 1024
    static let maxDimension = 1024
    // Tiles decode one frame at a time, scaled to the tile, so neither the
    // source's pixel size nor its length costs memory. These are sanity bounds:
    // live results include 300-frame loops, and a 220-pixel-wide rendition is
    // often taller than 256, so the tile bound is 320.
    static let maxThumbnailDimension = 320
    static let maxFrames = 2000
    static let maxThumbnailFrames = 2000
    static let mediaHost = "static.klipy.com"
    static let apiHost = "api.klipy.com"

    /// How large a copy may be, given the memory the process has left. A copy
    /// briefly exists twice (the download and the pasteboard's own copy), so it
    /// may use a third of what remains after a safety margin. `nil` means the
    /// system did not say (the simulator), and the fixed limit applies.
    static func copyByteBudget(availableMemory: Int?) -> Int {
        guard let availableMemory, availableMemory > 0 else { return maxMediaBytes }
        return min(maxMediaBytes, max(0, (availableMemory - 8 * 1024 * 1024) / 3))
    }

    /// Below this much headroom the grid shows stills instead of animating.
    static let animationHeadroomBytes = 10 * 1024 * 1024

    static func isSlug(_ value: String) -> Bool {
        guard (1...200).contains(value.utf8.count) else { return false }
        return value.utf8.allSatisfy { byte in
            (byte >= 0x30 && byte <= 0x39) || (byte >= 0x41 && byte <= 0x5A)
                || (byte >= 0x61 && byte <= 0x7A) || byte == 0x5F || byte == 0x2D
        }
    }

    /// Media is loaded only from KLIPY's own host, over HTTPS, exactly as returned.
    static func isMediaURL(_ url: URL) -> Bool {
        guard url.absoluteString.utf8.count <= 1600,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return false }
        return parts.scheme == "https" && parts.host == mediaHost && parts.user == nil
            && parts.password == nil && (parts.port == nil || parts.port == 443) && parts.fragment == nil
    }

    static func isPlausible(_ file: MediaFile, thumbnail: Bool) -> Bool {
        let limit = thumbnail ? maxThumbnailBytes : maxMediaBytes
        let side = thumbnail ? maxThumbnailDimension : maxDimension
        return isMediaURL(file.url) && (1...limit).contains(file.bytes)
            && (1...side).contains(file.width) && (1...side).contains(file.height)
    }

    /// Grid renditions, best first: sharp enough for a tile before anything
    /// else (the 90-pixel size is a last resort), then GIF before WebP, then
    /// the fewest bytes. The first is shown; the next is the fallback when the
    /// first turns out to be unusable.
    static func previewCandidates(from files: [MediaFile]) -> [MediaFile] {
        files.filter { $0.format != .png && isPlausible($0, thumbnail: true) }
            .sorted { lhs, rhs in previewRank(lhs) < previewRank(rhs) }
    }

    static func preview(from files: [MediaFile]) -> MediaFile? { previewCandidates(from: files).first }

    private static func previewRank(_ file: MediaFile) -> (Int, Int, Int) {
        (max(file.width, file.height) >= 200 ? 0 : 1, file.format == .gif ? 0 : 1, file.bytes)
    }

    /// The rendition copied to the pasteboard. Only GIF: it is the one animated
    /// type host apps accept from a paste. Never a still in place of an animation.
    /// `byteBudget` lowers the size limit when memory is short, so a smaller
    /// rendition is chosen instead of risking the extension's allowance.
    static func copyRendition(from files: [MediaFile], byteBudget: Int = maxMediaBytes) -> MediaFile? {
        files.filter { $0.format == .gif && isPlausible($0, thumbnail: false) && $0.bytes <= byteBudget }
            .min { lhs, rhs in copyRank(lhs) < copyRank(rhs) }
    }

    /// Sharp and light first, then smaller but light, then whatever fits.
    private static func copyRank(_ file: MediaFile) -> (Int, Int) {
        let side = max(file.width, file.height)
        let light = file.bytes <= preferredCopyBytes
        return (light && side >= 300 ? 0 : light && side >= 200 ? 1 : 2, file.bytes)
    }

    /// Whether `data` is a complete, well-formed container of the declared format
    /// and canvas, with a bounded frame count.
    static func isValid(_ data: Data, as file: MediaFile, thumbnail: Bool) -> Bool {
        guard isPlausible(file, thumbnail: thumbnail),
              (1...(thumbnail ? maxThumbnailBytes : maxMediaBytes)).contains(data.count) else { return false }
        let bytes = [UInt8](data)
        let frames = thumbnail ? maxThumbnailFrames : maxFrames
        switch file.format {
        case .gif: return validGIF(bytes, width: file.width, height: file.height, maxFrames: frames)
        case .webp: return validWebP(bytes, width: file.width, height: file.height, maxFrames: frames)
        case .png: return false
        }
    }

    private static func le(_ b: [UInt8], _ at: Int, _ count: Int) -> Int {
        guard at >= 0, at + count <= b.count else { return -1 }
        var value = 0
        for index in 0..<count { value |= Int(b[at + index]) << (index * 8) }
        return value
    }

    private static func tag(_ b: [UInt8], _ at: Int) -> String {
        guard at >= 0, at + 4 <= b.count else { return "" }
        return String(decoding: b[at..<at + 4], as: UTF8.self)
    }

    private static func validGIF(_ b: [UInt8], width: Int, height: Int, maxFrames: Int) -> Bool {
        guard b.count >= 14 else { return false }
        let signature = String(decoding: b[0..<6], as: UTF8.self)
        guard signature == "GIF87a" || signature == "GIF89a" else { return false }
        let w = le(b, 6, 2), h = le(b, 8, 2)
        guard w == width, h == height else { return false }
        var p = 13
        let packed = Int(b[10])
        if packed & 0x80 != 0 { p += 3 * (1 << ((packed & 7) + 1)) }
        var frames = 0
        func skipBlocks() -> Bool {
            while p < b.count {
                let n = Int(b[p]); p += 1
                if n == 0 { return true }
                p += n
                if p > b.count { return false }
            }
            return false
        }
        while p < b.count {
            let marker = b[p]; p += 1
            switch marker {
            case 0x3B:
                return frames > 0 && p == b.count
            case 0x21:
                guard p < b.count else { return false }
                p += 1
                guard skipBlocks() else { return false }
            case 0x2C:
                guard p + 9 <= b.count else { return false }
                let x = le(b, p, 2), y = le(b, p + 2, 2), fw = le(b, p + 4, 2), fh = le(b, p + 6, 2)
                guard fw >= 1, fh >= 1, x + fw <= w, y + fh <= h else { return false }
                let flags = Int(b[p + 8]); p += 9
                if flags & 0x80 != 0 { p += 3 * (1 << ((flags & 7) + 1)) }
                guard p < b.count, (2...8).contains(Int(b[p])) else { return false }
                p += 1
                guard skipBlocks() else { return false }
                frames += 1
                if frames > maxFrames { return false }
            default:
                return false
            }
        }
        return false
    }

    /// Every frame's canvas and compressed-image header is checked. This is a
    /// bounded container check, not a replacement for the system decoder.
    private static func validWebP(_ b: [UInt8], width: Int, height: Int, maxFrames: Int) -> Bool {
        guard b.count >= 26, tag(b, 0) == "RIFF", tag(b, 8) == "WEBP", le(b, 4, 4) == b.count - 8 else { return false }
        func image(_ kind: String, _ at: Int, _ n: Int, _ w: Int, _ h: Int) -> Bool {
            switch kind {
            case "VP8 ":
                return n >= 10 && Int(b[at]) & 1 == 0 && le(b, at + 3, 3) == 0x2A019D
                    && (le(b, at + 6, 2) & 0x3FFF) == w && (le(b, at + 8, 2) & 0x3FFF) == h
            case "VP8L":
                guard n >= 5, b[at] == 0x2F else { return false }
                let bits = le(b, at + 1, 4)
                return (bits & 0x3FFF) + 1 == w && ((bits >> 14) & 0x3FFF) + 1 == h && (bits >> 29) == 0
            default:
                return false
            }
        }
        func frame(_ from: Int, _ end: Int, _ w: Int, _ h: Int) -> Bool {
            var p = from, images = 0
            while p + 8 <= end {
                let kind = tag(b, p), n = le(b, p + 4, 4)
                guard n >= 0, n <= end - p - 8, p + 8 + n + (n & 1) <= end else { return false }
                if kind == "VP8 " || kind == "VP8L" {
                    images += 1
                    guard images == 1, image(kind, p + 8, n, w, h) else { return false }
                }
                p += 8 + n + (n & 1)
            }
            return p == end && images == 1
        }
        var p = 12, extended = false, animation = false, header = false, frames = 0, still = false
        while p + 8 <= b.count {
            let kind = tag(b, p), n = le(b, p + 4, 4)
            // The final chunk may omit its pad byte only when the file ends exactly there.
            guard n >= 0, n <= b.count - p - 8, p + 8 + n + (n & 1) <= b.count else { return false }
            let at = p + 8
            switch kind {
            case "VP8X":
                guard p == 12, n == 10, le(b, at + 4, 3) + 1 == width, le(b, at + 7, 3) + 1 == height else { return false }
                extended = true
                animation = Int(b[at]) & 2 != 0
            case "ANIM":
                guard extended, animation, !header, frames == 0, n == 6 else { return false }
                header = true
            case "ANMF":
                frames += 1
                guard header, n >= 24, frames <= maxFrames else { return false }
                let x = le(b, at, 3) * 2, y = le(b, at + 3, 3) * 2
                let w = le(b, at + 6, 3) + 1, h = le(b, at + 9, 3) + 1
                guard x + w <= width, y + h <= height, frame(at + 16, at + n, w, h) else { return false }
            case "VP8 ", "VP8L":
                guard !animation, !still, image(kind, at, n, width, height) else { return false }
                still = true
            default:
                break
            }
            p += 8 + n + (n & 1)
        }
        return p == b.count && (animation ? header && frames > 0 : still)
    }
}
