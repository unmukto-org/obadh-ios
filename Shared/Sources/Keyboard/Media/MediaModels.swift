import Foundation

/// The two KLIPY catalogs the picker shows. They are never mixed in one grid.
enum MediaKind: String, Codable, CaseIterable, Sendable {
    case gifs
    case stickers

    /// Path component in `api/v1/{key}/{path}/...`.
    var path: String { rawValue }
    var title: String { self == .gifs ? "GIFs" : "Stickers" }
    var singular: String { self == .gifs ? "GIF" : "sticker" }
}

enum MediaFormat: String, Codable, Sendable {
    case gif
    case webp
    case png

    /// Uniform type identifier written to the pasteboard for this format.
    var pasteboardType: String {
        switch self {
        case .gif: return "com.compuserve.gif"
        case .webp: return "org.webmproject.webp"
        case .png: return "public.png"
        }
    }
}

/// One rendition of an item, exactly as KLIPY returned it.
struct MediaFile: Codable, Hashable, Sendable {
    let url: URL
    let format: MediaFormat
    let width: Int
    let height: Int
    let bytes: Int
}

struct MediaItem: Hashable, Sendable {
    let slug: String
    let title: String
    /// Creator and source when the response supplies them, already joined.
    let attribution: String
    /// The small rendition shown in the grid.
    let preview: MediaFile
    /// Every usable rendition, smallest size class first.
    let files: [MediaFile]
    /// KLIPY's tiny blurred placeholder (a JPEG), shown until the preview loads.
    let blurPreview: Data?

    var aspectRatio: Double {
        guard preview.height > 0 else { return 1 }
        return min(2.4, max(0.5, Double(preview.width) / Double(preview.height)))
    }

    static func == (lhs: MediaItem, rhs: MediaItem) -> Bool { lhs.slug == rhs.slug }
    func hash(into hasher: inout Hasher) { hasher.combine(slug) }
}

struct MediaPage: Sendable {
    let items: [MediaItem]
    let hasNext: Bool
}

/// A reference to something the user copied before. It holds no media: the
/// animation is fetched again from KLIPY every time it is used.
struct RecentMedia: Codable, Hashable, Sendable {
    let slug: String
    let title: String
    let attribution: String
    let preview: MediaFile
}

enum MediaFailure: Error, Equatable, Sendable {
    case offline
    case rateLimited
    case unauthorized
    case server
    case invalid
    case tooLarge
    case cancelled

    /// Short, user-facing wording. Never includes a URL: request URLs carry the app key.
    var message: String {
        switch self {
        case .offline: return "No connection. Check your internet and try again."
        case .rateLimited: return "KLIPY's request limit was reached. Try again in a little while."
        case .unauthorized: return "GIFs and stickers are unavailable right now."
        case .server: return "KLIPY is not responding. Try again."
        case .invalid: return "This one can't be used. Try another."
        case .tooLarge: return "This one is too large to copy. Try another."
        case .cancelled: return ""
        }
    }

    /// A retry cannot help when the key is refused.
    var canRetry: Bool { self != .unauthorized && self != .cancelled }
}
