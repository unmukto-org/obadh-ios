import Foundation

/// Where a chosen item is delivered. On iOS a keyboard cannot insert media into
/// the host app, so delivery is the system pasteboard and the user pastes.
protocol MediaPasteboard: Sendable {
    /// Replaces the pasteboard contents with one item of `type`. Returns false
    /// when the write was refused (no Full Access).
    func write(_ data: Data, type: String, expiresAfter: TimeInterval) async -> Bool
}

/// Copying one item, in the only order that is allowed:
/// fetch the animation from KLIPY, check it, hand it to the pasteboard, and only
/// then remember it and report the share. A failed or cancelled copy records
/// nothing and reports nothing.
struct MediaCopyPipeline: Sendable {
    /// The copy stays on the pasteboard for at most this long, on this device only.
    static let pasteboardLifetime: TimeInterval = 10 * 60

    let client: KlipyClient
    let pasteboard: MediaPasteboard
    let remember: @Sendable (MediaItem, MediaKind) -> Void
    /// Bytes the process may still use, when the system reports it.
    var availableMemory: @Sendable () -> Int? = { nil }

    /// Returns once the item is on the pasteboard. The share report runs on in
    /// the returned task, so the user is never kept waiting for it.
    @discardableResult
    func copy(_ item: MediaItem, kind: MediaKind, query: String) async throws -> Task<Void, Never> {
        guard MediaSafety.copyRendition(from: item.files) != nil else { throw MediaFailure.invalid }
        let budget = MediaSafety.copyByteBudget(availableMemory: availableMemory())
        guard let file = MediaSafety.copyRendition(from: item.files, byteBudget: budget) else {
            throw MediaFailure.tooLarge
        }
        let data = try await client.media(file, thumbnail: false)
        try Task.checkCancellation()
        guard await pasteboard.write(data, type: file.format.pasteboardType,
                                     expiresAfter: Self.pasteboardLifetime) else {
            throw MediaFailure.unauthorized
        }
        remember(item, kind)
        return Task(priority: .utility) { [client] in
            await client.share(kind: kind, slug: item.slug, query: query)
        }
    }
}
