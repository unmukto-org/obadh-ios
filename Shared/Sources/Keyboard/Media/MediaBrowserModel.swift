import Foundation

/// What the picker is showing, and the rules for getting there: debounce typed
/// searches, drop stale responses, page on demand, stop at a fixed item count.
/// No UIKit and no network of its own, so the whole state machine is unit-tested.
@MainActor
final class MediaBrowserModel {
    enum Source: Equatable {
        case trending
        case search(String)
        case recents
    }

    enum Phase: Equatable {
        case idle
        case loading
        case loaded
        case empty
        case failed(MediaFailure)
    }

    static let maxItems = 120
    static let searchDebounce: Duration = .milliseconds(600)

    private(set) var kind: MediaKind = .gifs
    private(set) var source: Source = .trending
    private(set) var phase: Phase = .idle
    private(set) var items: [MediaItem] = []
    private(set) var isLoadingMore = false
    /// Set when a later page fails; the items already shown stay.
    private(set) var pagingFailure: MediaFailure?

    enum Change: Equatable {
        /// A different set of results, or a different phase: redraw everything.
        case replaced
        /// Paging added these items after the ones already shown.
        case appended(Range<Int>)
        /// Only the paging indicator changed.
        case status
    }

    /// Called on the main actor after every visible change.
    var onChange: ((Change) -> Void)?

    private let browse: @Sendable (MediaKind, String, Int) async throws -> MediaPage
    private let recents: (MediaKind) -> [MediaItem]
    private let debounce: Duration
    private var page = 0
    private var hasNext = false
    private var generation = 0
    private var task: Task<Void, Never>?

    init(browse: @escaping @Sendable (MediaKind, String, Int) async throws -> MediaPage,
         recents: @escaping (MediaKind) -> [MediaItem],
         debounce: Duration = MediaBrowserModel.searchDebounce) {
        self.browse = browse
        self.recents = recents
        self.debounce = debounce
    }

    /// The search text that found the current items, for the share report.
    var activeQuery: String {
        if case let .search(query) = source { return query }
        return ""
    }

    var canLoadMore: Bool {
        source != .recents && phase == .loaded && hasNext && !isLoadingMore
            && items.count < Self.maxItems && page < KlipyAPI.maxPage
    }

    /// Opens on recents when there are any, which costs no request.
    func open(kind: MediaKind) {
        self.kind = kind
        show(recents(kind).isEmpty ? .trending : .recents, immediately: true)
    }

    func select(kind: MediaKind) {
        guard kind != self.kind else { return }
        self.kind = kind
        show(source == .recents && recents(kind).isEmpty ? .trending : source, immediately: true)
    }

    func showTrending() { show(.trending, immediately: true) }
    func showRecents() { show(.recents, immediately: true) }

    /// A typed query. Blank text goes back to trending. Requests wait for a pause
    /// in typing so that one search is sent per word, not one per letter.
    func setQuery(_ text: String) {
        let trimmed = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(KlipyAPI.maxQueryLength))
        let next: Source = trimmed.isEmpty ? .trending : .search(trimmed)
        guard next != source || phase == .idle else { return }
        show(next, immediately: trimmed.isEmpty)
    }

    func retry() {
        if pagingFailure != nil, phase == .loaded {
            pagingFailure = nil
            if canLoadMore { loadMore() } else { onChange?(.status) }
        } else {
            show(source, immediately: true)
        }
    }

    func loadMore() {
        guard canLoadMore, pagingFailure == nil else { return }
        isLoadingMore = true
        onChange?(.status)
        let generation = generation, kind = kind, query = activeQuery, next = page + 1
        task = Task { [weak self, browse] in
            let result = await Self.result { try await browse(kind, query, next) }
            guard let self, generation == self.generation else { return }
            self.isLoadingMore = false
            switch result {
            case let .success(page):
                let known = Set(self.items.map(\.slug))
                let fresh = page.items.filter { !known.contains($0.slug) }
                    .prefix(Self.maxItems - self.items.count)
                let start = self.items.count
                self.items.append(contentsOf: fresh)
                self.page = next
                self.hasNext = page.hasNext
                self.onChange?(.appended(start..<self.items.count))
            case let .failure(failure):
                if failure != .cancelled { self.pagingFailure = failure }
                self.onChange?(.status)
            }
        }
    }

    /// Stops everything in flight and forgets the results. Called when the
    /// picker closes, so no request outlives the panel.
    func reset() {
        generation += 1
        task?.cancel()
        task = nil
        items = []
        page = 0
        hasNext = false
        isLoadingMore = false
        pagingFailure = nil
        phase = .idle
        source = .trending
    }

    /// Recents changed underneath (the user copied something).
    func recentsDidChange() {
        guard source == .recents else { return }
        items = recents(kind)
        phase = items.isEmpty ? .empty : .loaded
        onChange?(.replaced)
    }

    private func show(_ next: Source, immediately: Bool) {
        generation += 1
        task?.cancel()
        task = nil
        source = next
        page = 0
        hasNext = false
        isLoadingMore = false
        pagingFailure = nil
        if next == .recents {
            items = recents(kind)
            phase = items.isEmpty ? .empty : .loaded
            onChange?(.replaced)
            return
        }
        items = []
        phase = .loading
        onChange?(.replaced)
        let generation = generation, kind = kind, query = activeQuery, debounce = debounce
        task = Task { [weak self, browse] in
            if !immediately {
                try? await Task.sleep(for: debounce)
                if Task.isCancelled { return }
            }
            let result = await Self.result { try await browse(kind, query, 1) }
            guard let self, generation == self.generation else { return }
            switch result {
            case let .success(page):
                self.items = Array(page.items.prefix(Self.maxItems))
                self.page = 1
                self.hasNext = page.hasNext
                self.phase = self.items.isEmpty ? .empty : .loaded
            case let .failure(failure):
                guard failure != .cancelled else { return }
                self.phase = .failed(failure)
            }
            self.onChange?(.replaced)
        }
    }

    private nonisolated static func result(_ work: @Sendable () async throws -> MediaPage) async -> Result<MediaPage, MediaFailure> {
        do {
            return .success(try await work())
        } catch let failure as MediaFailure {
            return .failure(failure)
        } catch {
            return .failure(Task.isCancelled ? .cancelled : .offline)
        }
    }
}
