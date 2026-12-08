import Foundation
import XCTest
@testable import ObadhKeyboardCore

final class KlipyAPITests: XCTestCase {
    private let key = "TESTKEY123"
    private let customer = "0f0e0d0c-1111-2222-3333-444455556666"

    private func query(_ request: URLRequest) -> [String: String] {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.value ?? "") })
    }

    func testTrendingRequestCarriesOnlyTheDocumentedParameters() throws {
        let request = try XCTUnwrap(KlipyAPI.browseRequest(appKey: key, kind: .gifs, query: "  ", page: 1,
                                                           customerID: customer, version: "1.1"))
        XCTAssertEqual(request.url?.host, "api.klipy.com")
        XCTAssertEqual(request.url?.path, "/api/v1/TESTKEY123/gifs/trending")
        XCTAssertEqual(query(request), [
            "page": "1", "per_page": "24", "customer_id": customer,
            "locale": "bd", "content_filter": "high", "format_filter": "gif,webp"
        ])
        XCTAssertEqual(request.httpMethod, "GET")
        XCTAssertEqual(request.value(forHTTPHeaderField: "User-Agent"), "Obadh-iOS/1.1")
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalAndRemoteCacheData)
        XCTAssertEqual(Set(request.allHTTPHeaderFields?.keys.map { $0 } ?? []), ["User-Agent", "Accept"])
    }

    func testSearchRequestEncodesBanglaAndReservedCharacters() throws {
        let request = try XCTUnwrap(KlipyAPI.browseRequest(appKey: key, kind: .stickers, query: " ভালোবাসা & c++ ", page: 3,
                                                           customerID: customer, version: "1.1"))
        XCTAssertEqual(request.url?.path, "/api/v1/TESTKEY123/stickers/search")
        XCTAssertEqual(query(request)["q"], "ভালোবাসা & c++")
        XCTAssertEqual(query(request)["page"], "3")
        let raw = try XCTUnwrap(request.url?.query(percentEncoded: true))
        XCTAssertFalse(raw.contains("+"), "a literal plus would be read as a space")
        XCTAssertTrue(raw.contains("%26"))
    }

    func testRequestsAreRefusedOutsideTheirBounds() {
        func make(_ key: String, _ query: String, _ page: Int) -> URLRequest? {
            KlipyAPI.browseRequest(appKey: key, kind: .gifs, query: query, page: page, customerID: customer, version: "1")
        }
        XCTAssertNil(make("", "a", 1), "no key, no request")
        XCTAssertNil(make("a/b", "a", 1))
        XCTAssertNil(make("a?b", "a", 1))
        XCTAssertNil(make(key, "a", 0))
        XCTAssertNil(make(key, "a", 21))
        XCTAssertNil(make(key, String(repeating: "x", count: 121), 1))
    }

    func testShareRequestIsAJSONPostWithCustomerAndQuery() throws {
        let request = try XCTUnwrap(KlipyAPI.shareRequest(appKey: key, kind: .gifs, slug: "hello-hi-662", query: " hello ",
                                                          customerID: customer, version: "1.1"))
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.absoluteString, "https://api.klipy.com/api/v1/TESTKEY123/gifs/share/hello-hi-662")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(request.httpBody)) as? [String: String])
        XCTAssertEqual(body, ["customer_id": customer, "q": "hello"])
        XCTAssertNil(KlipyAPI.shareRequest(appKey: key, kind: .gifs, slug: "../x", query: "", customerID: customer, version: "1"))
    }

    func testMediaRequestOnlyForKlipyStaticHost() {
        let good = MediaTestSupport.file("a", width: 10, height: 10, bytes: 10)
        XCTAssertEqual(KlipyAPI.mediaRequest(for: good, version: "1")?.url, good.url)
        for text in ["http://static.klipy.com/a.gif", "https://static.klipy.com.evil.example/a.gif",
                     "https://user@static.klipy.com/a.gif", "https://static.klipy.com:8443/a.gif",
                     "https://static.klipy.com/a.gif#x", "https://cdn.example/a.gif"] {
            let file = MediaFile(url: URL(string: text)!, format: .gif, width: 10, height: 10, bytes: 10)
            XCTAssertNil(KlipyAPI.mediaRequest(for: file, version: "1"), text)
        }
    }

    func testStatusMapping() {
        XCTAssertNil(KlipyAPI.failure(forStatus: 200))
        XCTAssertEqual(KlipyAPI.failure(forStatus: 429), .rateLimited)
        XCTAssertEqual(KlipyAPI.failure(forStatus: 401), .unauthorized)
        XCTAssertEqual(KlipyAPI.failure(forStatus: 403), .unauthorized)
        XCTAssertEqual(KlipyAPI.failure(forStatus: 302), .server)
        XCTAssertEqual(KlipyAPI.failure(forStatus: 500), .server)
    }

    func testParsesDocumentedPageInReturnedOrder() throws {
        let page = try KlipyAPI.parsePage(MediaTestSupport.page([
            MediaTestSupport.row(slug: "b-2"), MediaTestSupport.row(slug: "a-1", title: ""),
            MediaTestSupport.row(slug: "c-3", extra: ["user": ["username": "maker"], "source": "Studio"])
        ]))
        XCTAssertEqual(page.items.map(\.slug), ["b-2", "a-1", "c-3"])
        XCTAssertTrue(page.hasNext)
        let first = page.items[0]
        XCTAssertEqual(first.title, "Hello")
        XCTAssertEqual(page.items[1].title, "KLIPY animation")
        XCTAssertEqual(page.items[2].attribution, "maker · Studio")
        // The small GIF is the grid preview; the 90px one is too coarse to prefer.
        XCTAssertEqual(first.preview.url.lastPathComponent, "b-2-sm.gif")
        XCTAssertEqual(first.preview.bytes, 314_884)
        // Only GIF and WebP renditions are kept, never jpg or mp4.
        XCTAssertEqual(Set(first.files.map(\.format)), [.gif, .webp])
        XCTAssertEqual(first.files.count, 8)
        // The 498-pixel GIFs here are 3.7 and 4 MB; the 220-pixel one is copied instead.
        XCTAssertEqual(MediaSafety.copyRendition(from: first.files)?.url.lastPathComponent, "b-2-sm.gif")
        XCTAssertEqual(first.blurPreview?.prefix(2), Data([0xFF, 0xD8]))
    }

    func testAdvertisementsAndUnsafeEntriesAreSkipped() throws {
        let page = try KlipyAPI.parsePage(MediaTestSupport.page([
            MediaTestSupport.row(slug: "ad-1", extra: ["type": "ad"]),
            MediaTestSupport.row(slug: "ad-2", extra: ["is_ad": true]),
            MediaTestSupport.row(slug: "ad-3", extra: ["advertisement": ["content": "<html>"]]),
            MediaTestSupport.row(slug: "other-host", host: "cdn.example"),
            MediaTestSupport.row(slug: "bad slug!"),
            MediaTestSupport.row(slug: "no-files", extra: ["file": [:] as [String: Any]]),
            MediaTestSupport.row(slug: "dup"), MediaTestSupport.row(slug: "dup"),
            MediaTestSupport.row(slug: "huge", extra: ["file": ["sm": ["gif": [
                "url": "https://static.klipy.com/h.gif", "width": 5000, "height": 5000, "size": 10]]]]),
            MediaTestSupport.row(slug: "weird-numbers", extra: ["file": ["sm": ["gif": [
                "url": "https://static.klipy.com/w.gif", "width": true, "height": 1.5, "size": "10"]]]]),
            MediaTestSupport.row(slug: "ok")
        ], hasNext: false))
        XCTAssertEqual(page.items.map(\.slug), ["dup", "ok"])
        XCTAssertFalse(page.hasNext)
    }

    func testMalformedPayloadsFailCleanly() {
        func failure(_ data: Data) -> MediaFailure? {
            do { _ = try KlipyAPI.parsePage(data); return nil } catch { return error as? MediaFailure }
        }
        XCTAssertEqual(failure(Data("not json".utf8)), .invalid)
        XCTAssertEqual(failure(Data("[]".utf8)), .invalid)
        XCTAssertEqual(failure(Data(#"{"result":true}"#.utf8)), .invalid)
        XCTAssertEqual(failure(Data(#"{"result":true,"data":{"data":"x"}}"#.utf8)), .invalid)
        XCTAssertEqual(failure(MediaTestSupport.page([], result: false)), .server)
        XCTAssertEqual(failure(Data(count: MediaSafety.maxJSONBytes + 1)), .invalid)
        XCTAssertNil(failure(MediaTestSupport.page([])))
    }
}
