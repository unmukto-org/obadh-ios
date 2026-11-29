import Foundation
import XCTest
@testable import ObadhKeyboardCore

private final class FakePasteboard: MediaPasteboard, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [(type: String, bytes: Int, lifetime: TimeInterval)] = []
    var accepts = true
    var onWrite: @Sendable () -> Void = {}

    var writes: [(type: String, bytes: Int, lifetime: TimeInterval)] { lock.withLock { stored } }

    func write(_ data: Data, type: String, expiresAfter: TimeInterval) async -> Bool {
        onWrite()
        guard accepts else { return false }
        lock.withLock { stored.append((type, data.count, expiresAfter)) }
        return true
    }
}

private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String] = []
    func add(_ entry: String) { lock.withLock { entries.append(entry) } }
    var all: [String] { lock.withLock { entries } }
}

final class MediaPipelineTests: XCTestCase {
    private let gif = MediaTestSupport.gif(width: 320, height: 240, frames: 4)

    private func item() -> MediaItem {
        let small = MediaTestSupport.file("s", width: 120, height: 90, bytes: 500)
        let large = MediaTestSupport.file("l", width: 320, height: 240, bytes: gif.count)
        return MediaItem(slug: "wave-1", title: "Wave", attribution: "", preview: small, files: [small, large], blurPreview: nil)
    }

    private func client(_ transport: RecordingTransport) -> KlipyClient {
        KlipyClient(appKey: "KEY", customerID: "customer", version: "1.1", transport: transport)
    }

    func testCopyDownloadsThenWritesThenRemembersThenShares() async throws {
        let log = Log(), transport = RecordingTransport(), pasteboard = FakePasteboard()
        let gif = gif
        transport.handler = { request in
            log.add(request.httpMethod == "POST" ? "share" : "download")
            return (request.httpMethod == "POST" ? Data(#"{"result":true}"#.utf8) : gif, 200)
        }
        pasteboard.onWrite = { log.add("pasteboard") }
        let pipeline = MediaCopyPipeline(client: client(transport), pasteboard: pasteboard) { _, _ in log.add("recent") }

        await try pipeline.copy(item(), kind: .gifs, query: "wave").value

        XCTAssertEqual(log.all, ["download", "pasteboard", "recent", "share"])
        XCTAssertEqual(pasteboard.writes.first?.type, "com.compuserve.gif")
        XCTAssertEqual(pasteboard.writes.first?.bytes, gif.count)
        XCTAssertEqual(pasteboard.writes.first?.lifetime, 600)
        let download = transport.requests[0], share = transport.requests[1]
        XCTAssertEqual(download.url?.absoluteString, "https://static.klipy.com/ii/test/l.gif", "the URL exactly as returned")
        XCTAssertEqual(share.url?.path, "/api/v1/KEY/gifs/share/wave-1")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(share.httpBody)) as? [String: String])
        XCTAssertEqual(body, ["customer_id": "customer", "q": "wave"])
    }

    func testNothingIsSharedOrRememberedWhenTheCopyFails() async {
        let cases: [(String, @Sendable (URLRequest) throws -> (Data, Int), Bool, MediaFailure)] = [
            ("offline", { _ in throw MediaFailure.offline }, true, .offline),
            ("rate limit", { _ in (Data(), 429) }, true, .rateLimited),
            ("truncated", { [gif] _ in (gif.dropLast(3), 200) }, true, .invalid),
            ("not a gif", { _ in (Data("<html>".utf8), 200) }, true, .invalid),
            ("pasteboard refused", { [gif] _ in (gif, 200) }, false, .unauthorized)
        ]
        for (name, handler, accepts, expected) in cases {
            let log = Log(), transport = RecordingTransport(), pasteboard = FakePasteboard()
            transport.handler = handler
            pasteboard.accepts = accepts
            let pipeline = MediaCopyPipeline(client: client(transport), pasteboard: pasteboard) { _, _ in log.add("recent") }
            do {
                try await pipeline.copy(item(), kind: .gifs, query: "")
                XCTFail("\(name) should fail")
            } catch {
                XCTAssertEqual(error as? MediaFailure, expected, name)
            }
            XCTAssertEqual(log.all, [], name)
            XCTAssertEqual(transport.requests.filter { $0.httpMethod == "POST" }.count, 0, name)
            XCTAssertEqual(pasteboard.writes.count, 0, name)
        }
    }

    func testLowMemoryCopiesTheSmallerRenditionOrRefuses() async throws {
        let transport = RecordingTransport(), pasteboard = FakePasteboard()
        let small = MediaTestSupport.gif(width: 120, height: 90, frames: 2)
        transport.handler = { _ in (small, 200) }
        let files = [MediaTestSupport.file("s", width: 120, height: 90, bytes: small.count),
                     MediaTestSupport.file("l", width: 320, height: 240, bytes: 3_000_000)]
        let item = MediaItem(slug: "a", title: "", attribution: "", preview: files[0], files: files, blurPreview: nil)
        var pipeline = MediaCopyPipeline(client: client(transport), pasteboard: pasteboard) { _, _ in }
        pipeline.availableMemory = { 12 * 1024 * 1024 }
        await try pipeline.copy(item, kind: .gifs, query: "").value
        XCTAssertEqual(transport.requests.first?.url?.lastPathComponent, "s.gif")

        pipeline.availableMemory = { 6 * 1024 * 1024 }
        do { try await pipeline.copy(item, kind: .gifs, query: ""); XCTFail() } catch {
            XCTAssertEqual(error as? MediaFailure, .tooLarge)
        }
        XCTAssertEqual(pasteboard.writes.count, 1)
    }

    func testItemWithoutAnAnimatedGIFIsRefusedBeforeAnyRequest() async {
        let transport = RecordingTransport()
        let webp = MediaTestSupport.file("w", format: .webp, width: 320, height: 240, bytes: 10)
        let item = MediaItem(slug: "s", title: "", attribution: "", preview: webp, files: [webp], blurPreview: nil)
        let pipeline = MediaCopyPipeline(client: client(transport), pasteboard: FakePasteboard()) { _, _ in }
        do { try await pipeline.copy(item, kind: .stickers, query: ""); XCTFail() } catch {
            XCTAssertEqual(error as? MediaFailure, .invalid)
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testThumbnailsAreBoundedAndValidated() async throws {
        let transport = RecordingTransport()
        let small = MediaTestSupport.gif(width: 40, height: 30, frames: 2)
        transport.handler = { _ in (small, 200) }
        let file = MediaTestSupport.file("t", width: 40, height: 30, bytes: small.count)
        let data = try await client(transport).media(file, thumbnail: true)
        XCTAssertEqual(data, small)
        let oversize = MediaTestSupport.file("big", width: 400, height: 300, bytes: 100)
        do { _ = try await client(transport).media(oversize, thumbnail: true); XCTFail() } catch {
            XCTAssertEqual(error as? MediaFailure, .invalid)
        }
        XCTAssertEqual(transport.requests.count, 1, "an implausible thumbnail is never requested")
    }

    func testBrowseSurfacesStatusAndNeverLeaksTransportErrors() async {
        let transport = RecordingTransport()
        transport.handler = { _ in (Data(), 403) }
        do { _ = try await client(transport).browse(kind: .gifs, query: "", page: 1); XCTFail() } catch {
            XCTAssertEqual(error as? MediaFailure, .unauthorized)
        }
        struct Leaky: Error { let url = "https://api.klipy.com/api/v1/KEY/" }
        transport.handler = { _ in throw Leaky() }
        do { _ = try await client(transport).browse(kind: .gifs, query: "", page: 1); XCTFail() } catch {
            XCTAssertEqual(error as? MediaFailure, .offline)
            XCTAssertFalse(MediaFailure.offline.message.contains("KEY"))
        }
    }
}

final class MediaPreferencesTests: XCTestCase {
    private var suite: String!
    private var defaults: UserDefaults!

    override func setUp() {
        suite = "MediaPreferencesTests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func testOffByDefaultWithNoIdentifier() {
        let preferences = MediaPreferences(defaults: defaults)
        XCTAssertFalse(preferences.onlineMediaEnabled)
        XCTAssertFalse(preferences.hasCustomerID)
    }

    func testIdentifierIsRandomStableAndForgottenOnOptOut() {
        let preferences = MediaPreferences(defaults: defaults)
        preferences.onlineMediaEnabled = true
        let first = preferences.customerID
        XCTAssertNotNil(UUID(uuidString: first))
        XCTAssertEqual(preferences.customerID, first)
        MediaRecentStore(defaults: defaults).record(MediaTestSupport.item("a"), kind: .gifs)

        preferences.onlineMediaEnabled = false
        XCTAssertFalse(preferences.hasCustomerID)
        XCTAssertTrue(MediaRecentStore(defaults: defaults).load(.gifs).isEmpty)

        preferences.onlineMediaEnabled = true
        XCTAssertNotEqual(preferences.customerID, first)
    }

    func testRecentsAreBoundedDeduplicatedNewestFirstAndPerKind() {
        let store = MediaRecentStore(defaults: defaults)
        for index in 0..<30 { store.record(MediaTestSupport.item("g\(index)"), kind: .gifs) }
        store.record(MediaTestSupport.item("g10"), kind: .gifs)
        store.record(MediaTestSupport.item("s1"), kind: .stickers)
        let gifs = store.load(.gifs)
        XCTAssertEqual(gifs.count, MediaRecentStore.limit)
        XCTAssertEqual(gifs.first?.slug, "g10")
        XCTAssertEqual(gifs.filter { $0.slug == "g10" }.count, 1)
        XCTAssertEqual(store.load(.stickers).map(\.slug), ["s1"])
        XCTAssertNotNil(MediaSafety.copyRendition(from: gifs[0].files), "a recent can be copied again")
    }

    func testStoredRecentsHoldReferencesOnlyAndRejectTampering() throws {
        let store = MediaRecentStore(defaults: defaults)
        store.record(MediaTestSupport.item("a"), kind: .gifs)
        let raw = try XCTUnwrap(defaults.data(forKey: "media.recents.gifs"))
        XCTAssertLessThan(raw.count, 2000, "slugs and file descriptions, never media bytes")
        let tampered = #"[{"slug":"x","title":"","attribution":"","files":[{"url":"https://evil.example/a.gif","format":"gif","width":10,"height":10,"bytes":10}]}]"#
        defaults.set(Data(tampered.utf8), forKey: "media.recents.gifs")
        XCTAssertTrue(store.load(.gifs).isEmpty)
    }
}
