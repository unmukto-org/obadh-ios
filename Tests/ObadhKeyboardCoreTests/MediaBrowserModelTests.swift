import Foundation
import XCTest
@testable import ObadhKeyboardCore

@MainActor
final class MediaBrowserModelTests: XCTestCase {
    private final class Calls: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [String] = []
        func add(_ call: String) { lock.withLock { list.append(call) } }
        var all: [String] { lock.withLock { list } }
    }

    private var recents: [MediaItem] = []

    private func model(_ calls: Calls, pageSize: Int = 24, pages: Int = 20, failOn: String? = nil,
                       debounce: Duration = .milliseconds(30)) -> MediaBrowserModel {
        MediaBrowserModel(browse: { kind, query, page in
            calls.add("\(kind.rawValue)|\(query)|\(page)")
            if failOn == "\(query)|\(page)" { throw MediaFailure.offline }
            let items = (0..<pageSize).map { MediaTestSupport.item("\(kind.rawValue)-\(query)-\(page)-\($0)") }
            return MediaPage(items: items, hasNext: page < pages)
        }, recents: { [unowned self] _ in self.recents }, debounce: debounce)
    }

    private func settle(_ model: MediaBrowserModel, until done: @escaping @MainActor () -> Bool) async {
        for _ in 0..<400 where !done() { try? await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(done(), "phase \(model.phase), items \(model.items.count)")
    }

    func testOpensOnTrendingWhenThereAreNoRecents() async {
        let calls = Calls(), model = model(calls)
        model.open(kind: .gifs)
        XCTAssertEqual(model.phase, .loading)
        await settle(model) { model.phase == .loaded }
        XCTAssertEqual(calls.all, ["gifs||1"])
        XCTAssertEqual(model.items.count, 24)
    }

    func testOpensOnRecentsWithoutAnyRequest() async {
        let calls = Calls(), model = model(calls)
        recents = [MediaTestSupport.item("r1")]
        model.open(kind: .gifs)
        XCTAssertEqual(model.source, .recents)
        XCTAssertEqual(model.phase, .loaded)
        try? await Task.sleep(for: .milliseconds(60))
        XCTAssertTrue(calls.all.isEmpty)
        XCTAssertFalse(model.canLoadMore)
    }

    func testTypingSendsOneSearchForTheFinalText() async {
        let calls = Calls(), model = model(calls)
        model.showTrending()
        await settle(model) { model.phase == .loaded }
        for text in ["h", "he", "hel", "hello"] {
            model.setQuery(text)
            try? await Task.sleep(for: .milliseconds(5))
        }
        await settle(model) { model.phase == .loaded && model.activeQuery == "hello" }
        XCTAssertEqual(calls.all, ["gifs||1", "gifs|hello|1"])
        XCTAssertTrue(model.items.allSatisfy { $0.slug.contains("hello") })
    }

    func testClearingTheQueryReturnsToTrendingAtOnce() async {
        let calls = Calls(), model = model(calls, debounce: .seconds(30))
        model.setQuery("cat")
        model.setQuery("  ")
        await settle(model) { model.phase == .loaded }
        XCTAssertEqual(model.source, .trending)
        XCTAssertEqual(calls.all, ["gifs||1"], "the abandoned search was never sent")
    }

    func testPagingAppendsInOrderAndStopsAtTheItemCap() async {
        let calls = Calls(), model = model(calls, pageSize: 50)
        var appended: [Range<Int>] = []
        model.onChange = { if case let .appended(range) = $0 { appended.append(range) } }
        model.showTrending()
        await settle(model) { model.phase == .loaded }
        model.loadMore()
        model.loadMore() // ignored while one is in flight
        await settle(model) { model.items.count == 100 }
        model.loadMore()
        await settle(model) { model.items.count == 120 }
        XCTAssertFalse(model.canLoadMore)
        model.loadMore()
        try? await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(calls.all, ["gifs||1", "gifs||2", "gifs||3"])
        XCTAssertEqual(appended, [50..<100, 100..<120])
        XCTAssertEqual(Set(model.items.map(\.slug)).count, 120)
    }

    func testFailedPageKeepsItemsAndRetryResumes() async {
        let calls = Calls(), model = model(calls, failOn: "|2")
        model.showTrending()
        await settle(model) { model.phase == .loaded }
        model.loadMore()
        await settle(model) { model.pagingFailure == .offline }
        XCTAssertEqual(model.items.count, 24)
        XCTAssertEqual(model.phase, .loaded)
        model.loadMore()
        XCTAssertFalse(model.isLoadingMore, "no silent retry storm while scrolling")
    }

    func testFirstPageFailureThenRetry() async {
        let calls = Calls(), model = model(calls, failOn: "|1")
        model.showTrending()
        await settle(model) { model.phase == .failed(.offline) }
        XCTAssertTrue(model.items.isEmpty)
        model.retry()
        XCTAssertEqual(model.phase, .loading)
        await settle(model) { model.phase == .failed(.offline) }
        XCTAssertEqual(calls.all.count, 2)
    }

    func testSwitchingKindKeepsTheQueryAndDropsStaleResults() async {
        let calls = Calls(), model = model(calls)
        model.setQuery("hello")
        model.select(kind: .stickers)
        await settle(model) { model.phase == .loaded }
        XCTAssertEqual(model.kind, .stickers)
        XCTAssertTrue(model.items.allSatisfy { $0.slug.hasPrefix("stickers-hello") })
        XCTAssertEqual(calls.all, ["stickers|hello|1"])
    }

    func testResetCancelsWorkInFlight() async {
        let calls = Calls(), model = model(calls)
        var changes = 0
        model.setQuery("cat")
        model.onChange = { _ in changes += 1 }
        model.reset()
        try? await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(model.phase, .idle)
        XCTAssertTrue(model.items.isEmpty)
        XCTAssertTrue(calls.all.isEmpty)
        XCTAssertEqual(changes, 0)
    }

    func testEmptyResults() async {
        let calls = Calls(), model = model(calls, pageSize: 0)
        model.showTrending()
        await settle(model) { model.phase == .empty }
        XCTAssertFalse(model.canLoadMore)
    }
}
