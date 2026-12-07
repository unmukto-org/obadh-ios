import Foundation

/// A byte-bounded, least-recently-used store for search-result thumbnails.
///
/// Memory only. Nothing is written to disk, and everything is dropped when the
/// picker closes or the system asks for memory, so the cache can never outgrow
/// the keyboard extension's small allowance or outlive a session.
final class MediaMemoryCache: @unchecked Sendable {
    let byteLimit: Int
    let countLimit: Int
    private let lock = NSLock()
    private var entries: [URL: Data] = [:]
    private var order: [URL] = []
    private var bytes = 0

    init(byteLimit: Int = 4 * 1024 * 1024, countLimit: Int = 40) {
        self.byteLimit = byteLimit
        self.countLimit = countLimit
    }

    var totalBytes: Int { lock.withLock { bytes } }
    var count: Int { lock.withLock { entries.count } }

    func data(for url: URL) -> Data? {
        lock.withLock {
            guard let data = entries[url] else { return nil }
            touch(url)
            return data
        }
    }

    func insert(_ data: Data, for url: URL) {
        guard data.count <= byteLimit else { return }
        lock.withLock {
            if let old = entries[url] {
                bytes -= old.count
                order.removeAll { $0 == url }
            }
            entries[url] = data
            order.append(url)
            bytes += data.count
            while bytes > byteLimit || entries.count > countLimit, let oldest = order.first {
                order.removeFirst()
                if let removed = entries.removeValue(forKey: oldest) { bytes -= removed.count }
            }
        }
    }

    func removeAll() {
        lock.withLock {
            entries.removeAll()
            order.removeAll()
            bytes = 0
        }
    }

    private func touch(_ url: URL) {
        guard order.last != url, let index = order.firstIndex(of: url) else { return }
        order.remove(at: index)
        order.append(url)
    }
}
