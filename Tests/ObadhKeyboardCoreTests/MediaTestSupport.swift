import CoreGraphics
import Foundation
import ImageIO
@testable import ObadhKeyboardCore

/// Test media is drawn here, never downloaded: no provider artwork is committed.
enum MediaTestSupport {
    static func gif(width: Int, height: Int, frames: Int) -> Data {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "com.compuserve.gif" as CFString, frames, nil)!
        let frameProperties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary
        for index in 0..<frames {
            let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.setFillColor(CGColor(red: CGFloat(index) / CGFloat(max(1, frames)), green: 0.4, blue: 0.7, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            CGImageDestinationAddImage(destination, context.makeImage()!, frameProperties)
        }
        CGImageDestinationFinalize(destination)
        return data as Data
    }

    static func file(_ name: String, format: MediaFormat = .gif, width: Int, height: Int, bytes: Int) -> MediaFile {
        MediaFile(url: URL(string: "https://static.klipy.com/ii/test/\(name).\(format.rawValue)")!,
                  format: format, width: width, height: height, bytes: bytes)
    }

    static func item(_ slug: String, bytes: Int = 1000) -> MediaItem {
        let small = file("\(slug)-sm", width: 120, height: 90, bytes: bytes)
        let large = file("\(slug)-md", width: 320, height: 240, bytes: bytes * 4)
        return MediaItem(slug: slug, title: slug, attribution: "", preview: small, files: [small, large], blurPreview: nil)
    }

    /// One row in the shape KLIPY documents for search and trending.
    static func row(slug: String, title: String = "Hello", extra: [String: Any] = [:],
                    host: String = "static.klipy.com") -> [String: Any] {
        func entry(_ name: String, _ ext: String, _ side: Int, _ size: Int) -> [String: Any] {
            ["url": "https://\(host)/ii/abc/\(slug)-\(name).\(ext)", "width": side, "height": side, "size": size]
        }
        var row: [String: Any] = [
            "id": 1, "slug": slug, "title": title, "type": "gif", "tags": [],
            "blur_preview": "data:image/jpeg;base64," + Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00]).base64EncodedString(),
            "file": [
                "hd": ["gif": entry("hd", "gif", 498, 4_001_918), "webp": entry("hd", "webp", 498, 285_228),
                       "jpg": entry("hd", "jpg", 498, 19_255), "mp4": entry("hd", "mp4", 498, 119_294)],
                "md": ["gif": entry("md", "gif", 498, 3_721_260), "webp": entry("md", "webp", 498, 643_490)],
                "sm": ["gif": entry("sm", "gif", 220, 314_884), "webp": entry("sm", "webp", 220, 80_118)],
                "xs": ["gif": entry("xs", "gif", 90, 71_468), "webp": entry("xs", "webp", 90, 25_340)]
            ]
        ]
        for (key, value) in extra { row[key] = value }
        return row
    }

    static func page(_ rows: [[String: Any]], hasNext: Bool = true, result: Bool = true) -> Data {
        try! JSONSerialization.data(withJSONObject: [
            "result": result,
            "data": ["data": rows, "current_page": 1, "per_page": 24, "has_next": hasNext]
        ])
    }
}

/// Records every request in order and answers from a script.
final class RecordingTransport: MediaTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    var handler: @Sendable (URLRequest) throws -> (Data, Int) = { _ in (Data(), 200) }

    var requests: [URLRequest] { lock.withLock { recorded } }

    func send(_ request: URLRequest, maxBytes: Int) async throws -> (data: Data, status: Int) {
        lock.withLock { recorded.append(request) }
        let (data, status) = try handler(request)
        if data.count > maxBytes { throw MediaFailure.tooLarge }
        return (data, status)
    }
}
