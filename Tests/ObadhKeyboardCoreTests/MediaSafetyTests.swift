import Foundation
import XCTest
@testable import ObadhKeyboardCore

final class MediaSafetyTests: XCTestCase {
    func testSlugRules() {
        XCTAssertTrue(MediaSafety.isSlug("hello-hi_662"))
        XCTAssertFalse(MediaSafety.isSlug(""))
        XCTAssertFalse(MediaSafety.isSlug("a/b"))
        XCTAssertFalse(MediaSafety.isSlug("a b"))
        XCTAssertFalse(MediaSafety.isSlug("হ্যালো"))
        XCTAssertFalse(MediaSafety.isSlug(String(repeating: "a", count: 201)))
    }

    func testGeneratedGIFPassesAndEveryTruncationFails() {
        let data = MediaTestSupport.gif(width: 24, height: 16, frames: 3)
        let file = MediaTestSupport.file("a", width: 24, height: 16, bytes: data.count)
        XCTAssertTrue(MediaSafety.isValid(data, as: file, thumbnail: true))
        for length in stride(from: 0, to: data.count, by: 7) {
            XCTAssertFalse(MediaSafety.isValid(data.prefix(length), as: file, thumbnail: true), "prefix \(length)")
        }
        XCTAssertFalse(MediaSafety.isValid(data + Data([0]), as: file, thumbnail: true), "trailing bytes")
    }

    func testGIFMustMatchDeclaredCanvasAndFrameBudget() {
        let data = MediaTestSupport.gif(width: 24, height: 16, frames: 3)
        XCTAssertFalse(MediaSafety.isValid(data, as: MediaTestSupport.file("a", width: 16, height: 24, bytes: data.count), thumbnail: true))
        XCTAssertFalse(MediaSafety.isValid(data, as: MediaTestSupport.file("a", format: .webp, width: 24, height: 16, bytes: data.count), thumbnail: true))
        // Live KLIPY results include loops of 300 frames and more. A tile decodes
        // one frame at a time, so length alone is not a reason to refuse one.
        let long = MediaTestSupport.gif(width: 4, height: 4, frames: 302)
        let longFile = MediaTestSupport.file("l", width: 4, height: 4, bytes: long.count)
        XCTAssertTrue(MediaSafety.isValid(long, as: longFile, thumbnail: true))
        XCTAssertTrue(MediaSafety.isValid(long, as: longFile, thumbnail: false))
    }

    func testFrameOutsideCanvasIsRejected() {
        var bytes = [UInt8](MediaTestSupport.gif(width: 24, height: 16, frames: 1))
        let descriptor = bytes.firstIndex(of: 0x2C)!
        bytes[descriptor + 5] = 200 // frame width, low byte
        XCTAssertFalse(MediaSafety.isValid(Data(bytes), as: MediaTestSupport.file("a", width: 24, height: 16, bytes: bytes.count), thumbnail: true))
    }

    func testMinimalLosslessWebP() {
        // RIFF + VP8L header for a 1x1 image: signature 0x2F then 14-bit sizes minus one.
        let payload: [UInt8] = [0x2F, 0x00, 0x00, 0x00, 0x00, 0x00]
        var bytes: [UInt8] = Array("RIFF".utf8) + [UInt8(4 + 8 + payload.count), 0, 0, 0] + Array("WEBP".utf8)
        bytes += Array("VP8L".utf8) + [UInt8(payload.count), 0, 0, 0] + payload
        let file = MediaTestSupport.file("w", format: .webp, width: 1, height: 1, bytes: bytes.count)
        XCTAssertTrue(MediaSafety.isValid(Data(bytes), as: file, thumbnail: true))
        XCTAssertFalse(MediaSafety.isValid(Data(bytes.dropLast()), as: file, thumbnail: true))
        XCTAssertFalse(MediaSafety.isValid(Data(bytes), as: MediaTestSupport.file("w", format: .webp, width: 2, height: 1, bytes: bytes.count), thumbnail: true))
    }

    func testSizeBounds() {
        let ok = MediaTestSupport.file("a", width: 320, height: 320, bytes: MediaSafety.maxThumbnailBytes)
        XCTAssertTrue(MediaSafety.isPlausible(ok, thumbnail: true))
        XCTAssertFalse(MediaSafety.isPlausible(MediaTestSupport.file("a", width: 321, height: 10, bytes: 10), thumbnail: true))
        XCTAssertFalse(MediaSafety.isPlausible(MediaTestSupport.file("a", width: 10, height: 10, bytes: MediaSafety.maxThumbnailBytes + 1), thumbnail: true))
        XCTAssertFalse(MediaSafety.isPlausible(MediaTestSupport.file("a", width: 1025, height: 10, bytes: 10), thumbnail: false))
        XCTAssertFalse(MediaSafety.isPlausible(MediaTestSupport.file("a", width: 10, height: 10, bytes: MediaSafety.maxMediaBytes + 1), thumbnail: false))
        XCTAssertFalse(MediaSafety.isPlausible(MediaTestSupport.file("a", width: 0, height: 10, bytes: 10), thumbnail: false))
    }

    func testCopyRenditionIsAlwaysAnAnimatedGIF() {
        let webpOnly = [MediaTestSupport.file("a", format: .webp, width: 320, height: 320, bytes: 10)]
        XCTAssertNil(MediaSafety.copyRendition(from: webpOnly), "no still or WebP substitute")
        let files = [
            MediaTestSupport.file("xs", width: 90, height: 90, bytes: 10),
            MediaTestSupport.file("hd", width: 498, height: 498, bytes: 4000),
            MediaTestSupport.file("md", width: 320, height: 320, bytes: 900),
            MediaTestSupport.file("w", format: .webp, width: 498, height: 498, bytes: 5)
        ]
        XCTAssertEqual(MediaSafety.copyRendition(from: files)?.url.lastPathComponent, "md.gif")
    }

    /// Shapes seen in live results on 2026-11-29.
    func testPreviewPrefersATileSharpRenditionOverTheTinyOne() {
        // A portrait item: the 220-wide size is 258 tall, the tiny one 77 by 90.
        let portrait = [
            MediaTestSupport.file("xs", width: 77, height: 90, bytes: 13_000),
            MediaTestSupport.file("xs", format: .webp, width: 77, height: 90, bytes: 8_000),
            MediaTestSupport.file("sm", width: 220, height: 258, bytes: 59_000),
            MediaTestSupport.file("sm", format: .webp, width: 220, height: 258, bytes: 27_000),
            MediaTestSupport.file("md", width: 426, height: 498, bytes: 456_000)
        ]
        XCTAssertEqual(MediaSafety.previewCandidates(from: portrait).prefix(2).map(\.url.lastPathComponent), ["sm.gif", "sm.webp"])
        // A long loop whose 240-pixel GIF is 2 MB: nothing sharp is light enough,
        // so the tiny GIF is shown, with the tiny WebP behind it.
        let heavy = [
            MediaTestSupport.file("xs", width: 90, height: 90, bytes: 355_000),
            MediaTestSupport.file("xs", format: .webp, width: 90, height: 90, bytes: 234_000),
            MediaTestSupport.file("sm", width: 240, height: 240, bytes: 2_090_000),
            MediaTestSupport.file("sm", format: .webp, width: 240, height: 240, bytes: 1_099_000)
        ]
        XCTAssertEqual(MediaSafety.previewCandidates(from: heavy).map(\.url.lastPathComponent), ["xs.gif", "xs.webp"])
    }

    func testCopyPrefersALightRenditionOverTheSharpestOne() {
        let files = [
            MediaTestSupport.file("xs", width: 90, height: 90, bytes: 355_000),
            MediaTestSupport.file("sm", width: 240, height: 240, bytes: 2_090_000),
            MediaTestSupport.file("hd", width: 648, height: 648, bytes: 4_895_000)
        ]
        XCTAssertEqual(MediaSafety.copyRendition(from: files)?.url.lastPathComponent, "sm.gif")
        XCTAssertEqual(MediaSafety.copyRendition(from: [files[0], files[2]])?.url.lastPathComponent, "xs.gif")
        XCTAssertEqual(MediaSafety.copyRendition(from: [files[2]])?.url.lastPathComponent, "hd.gif")
        let tooBig = MediaTestSupport.file("x", width: 648, height: 648, bytes: MediaSafety.maxMediaBytes + 1)
        XCTAssertNil(MediaSafety.copyRendition(from: [tooBig]))
    }

    func testCopyRenditionShrinksWithAvailableMemory() {
        let megabyte = 1024 * 1024
        XCTAssertEqual(MediaSafety.copyByteBudget(availableMemory: nil), MediaSafety.maxMediaBytes)
        XCTAssertEqual(MediaSafety.copyByteBudget(availableMemory: 0), MediaSafety.maxMediaBytes)
        XCTAssertEqual(MediaSafety.copyByteBudget(availableMemory: 200 * megabyte), MediaSafety.maxMediaBytes)
        XCTAssertEqual(MediaSafety.copyByteBudget(availableMemory: 14 * megabyte), 2 * megabyte)
        XCTAssertEqual(MediaSafety.copyByteBudget(availableMemory: 4 * megabyte), 0)
        let files = [
            MediaTestSupport.file("sm", width: 220, height: 220, bytes: 300_000),
            MediaTestSupport.file("md", width: 498, height: 498, bytes: 2_700_000)
        ]
        XCTAssertEqual(MediaSafety.copyRendition(from: files, byteBudget: 6 * megabyte)?.url.lastPathComponent, "md.gif")
        XCTAssertEqual(MediaSafety.copyRendition(from: files, byteBudget: 2 * megabyte)?.url.lastPathComponent, "sm.gif")
        XCTAssertNil(MediaSafety.copyRendition(from: files, byteBudget: 0))
    }
}

final class MediaMemoryCacheTests: XCTestCase {
    private func url(_ index: Int) -> URL { URL(string: "https://static.klipy.com/\(index).gif")! }

    func testStaysWithinByteAndCountLimits() {
        let cache = MediaMemoryCache(byteLimit: 1000, countLimit: 5)
        for index in 0..<50 {
            cache.insert(Data(count: 300), for: url(index))
            XCTAssertLessThanOrEqual(cache.totalBytes, 1000)
            XCTAssertLessThanOrEqual(cache.count, 5)
        }
        XCTAssertEqual(cache.count, 3)
        XCTAssertNil(cache.data(for: url(0)))
        XCTAssertNotNil(cache.data(for: url(49)))
        for index in 100..<110 { cache.insert(Data(count: 1), for: url(index)) }
        XCTAssertEqual(cache.count, 5)
    }

    func testEvictsLeastRecentlyUsedFirst() {
        let cache = MediaMemoryCache(byteLimit: 900, countLimit: 10)
        for index in 0..<3 { cache.insert(Data(count: 300), for: url(index)) }
        XCTAssertNotNil(cache.data(for: url(0)))
        cache.insert(Data(count: 300), for: url(3))
        XCTAssertNotNil(cache.data(for: url(0)))
        XCTAssertNil(cache.data(for: url(1)))
    }

    func testOversizedEntryIsNotStoredAndReplaceKeepsAccounting() {
        let cache = MediaMemoryCache(byteLimit: 1000, countLimit: 5)
        cache.insert(Data(count: 1001), for: url(0))
        XCTAssertEqual(cache.count, 0)
        cache.insert(Data(count: 400), for: url(1))
        cache.insert(Data(count: 100), for: url(1))
        XCTAssertEqual(cache.totalBytes, 100)
        cache.removeAll()
        XCTAssertEqual(cache.totalBytes, 0)
        XCTAssertEqual(cache.count, 0)
    }
}
