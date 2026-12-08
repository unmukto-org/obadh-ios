import Foundation

/// The last few items the user copied, per catalog, newest first. References
/// only: slug, title, credit and the returned file descriptions. No media.
/// (`UserDefaults` is thread-safe, hence the unchecked conformance.)
struct MediaRecentStore: @unchecked Sendable {
    static let limit = 20
    private static func key(_ kind: MediaKind) -> String { "media.recents.\(kind.rawValue)" }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = KeyboardPreferences.sharedDefaults) {
        self.defaults = defaults
    }

    func load(_ kind: MediaKind) -> [MediaItem] {
        guard let data = defaults.data(forKey: Self.key(kind)), data.count <= 256 * 1024,
              let stored = try? JSONDecoder().decode([Stored].self, from: data) else { return [] }
        var seen = Set<String>()
        return stored.prefix(Self.limit).compactMap { entry in
            let files = entry.files.filter { MediaSafety.isPlausible($0, thumbnail: false) }
            guard MediaSafety.isSlug(entry.slug), seen.insert(entry.slug).inserted,
                  let preview = MediaSafety.preview(from: files) else { return nil }
            return MediaItem(slug: entry.slug, title: entry.title, attribution: entry.attribution,
                             preview: preview, files: files, blurPreview: nil)
        }
    }

    func record(_ item: MediaItem, kind: MediaKind) {
        var entries = load(kind).filter { $0.slug != item.slug }
        entries.insert(item, at: 0)
        let stored = entries.prefix(Self.limit).map {
            Stored(slug: $0.slug, title: $0.title, attribution: $0.attribution, files: Array($0.files.prefix(8)))
        }
        guard let data = try? JSONEncoder().encode(stored) else { return }
        defaults.set(data, forKey: Self.key(kind))
    }

    func clear() { MediaPreferences.clearRecents(in: defaults) }

    private struct Stored: Codable {
        let slug: String
        let title: String
        let attribution: String
        let files: [MediaFile]
    }
}
