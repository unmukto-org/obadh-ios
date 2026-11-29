#if DEBUG
import CoreGraphics
import Foundation
import ImageIO

/// A stand-in for KLIPY in DEBUG builds, so the picker can be developed, driven
/// and measured without an app key or a network. Responses have KLIPY's
/// documented shape; every animation is drawn here on demand. No provider
/// artwork exists in the repository or the build. Never compiled into Release.
///
/// Queries with special meaning: `empty` (no results), `offline`, `limit` (429),
/// `denied` (403).
final class MediaFixtureTransport: MediaTransport, @unchecked Sendable {
    static let pageCount = 6
    static let perPage = 24
    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    /// Requests seen so far, by kind: `browse`, `thumbnail`, `media`, `share`.
    var requestCounts: [String: Int] { lock.withLock { counts } }

    private func count(_ kind: String) { lock.withLock { counts[kind, default: 0] += 1 } }

    func send(_ request: URLRequest, maxBytes: Int) async throws -> (data: Data, status: Int) {
        guard let url = request.url, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw MediaFailure.invalid
        }
        try await Task.sleep(for: .milliseconds(120))
        if parts.host == MediaSafety.mediaHost {
            let fields = url.pathComponents
            guard fields.count == 6, let seed = Int(fields[3]),
                  let size = Optional(fields[4].split(separator: "x").compactMap { Int($0) }), size.count == 2 else {
                return (Data(), 404)
            }
            count(size[0] > MediaSafety.maxThumbnailDimension ? "media" : "thumbnail")
            let data = Self.cachedGIF(seed: seed, width: size[0], height: size[1], sticker: fields[2] == "stickers")
            if data.count > maxBytes { throw MediaFailure.tooLarge }
            return (data, 200)
        }
        if request.httpMethod == "POST" {
            count("share")
            return (Data(#"{"result":true}"#.utf8), 200)
        }
        count("browse")
        let items = Dictionary(uniqueKeysWithValues: (parts.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        let query = items["q"] ?? "", page = Int(items["page"] ?? "1") ?? 1
        switch query {
        case "offline": throw MediaFailure.offline
        case "limit": return (Data(), 429)
        case "denied": return (Data(), 403)
        default: break
        }
        let kind = url.pathComponents.contains("stickers") ? "stickers" : "gifs"
        let rows: [[String: Any]] = query == "empty" ? [] : (0..<Self.perPage).map { index in
            let seed = query.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 1000 } * 1000 + (page - 1) * Self.perPage + index
            let shapes: [(Int, Int)] = kind == "stickers" ? [(200, 200)] : [(220, 165), (220, 220), (220, 124), (176, 220), (220, 147)]
            let (w, h) = shapes[seed % shapes.count]
            func entry(_ scale: Double, _ name: String) -> [String: Any] {
                let width = Int(Double(w) * scale), height = Int(Double(h) * scale)
                return ["url": "https://static.klipy.com/fixture/\(kind)/\(seed)/\(width)x\(height)/\(name).gif",
                        "width": width, "height": height, "size": 200_000]
            }
            var row: [String: Any] = [
                "id": seed, "slug": "fixture-\(kind)-\(seed)", "type": kind == "stickers" ? "sticker" : "gif",
                "title": query.isEmpty ? "Sample \(seed % 1000)" : "\(query) \(index + 1)",
                "file": ["sm": ["gif": entry(1, "sm")], "md": ["gif": entry(1.6, "md")]]
            ]
            if seed % 7 == 0 { row["user"] = ["username": "fixture artist"] }
            return row
        }
        let body: [String: Any] = ["result": true, "data": [
            "data": rows, "current_page": page, "per_page": Self.perPage, "has_next": page < Self.pageCount
        ]]
        return (try JSONSerialization.data(withJSONObject: body), 200)
    }

    private static let drawLock = NSLock()

    /// Drawing an animation costs several megabytes for a moment, which would
    /// be charged to the picker in a memory measurement. So each distinct one is
    /// drawn once, one at a time, and kept in the temporary directory; after the
    /// first pass a fixture request is a file read, like a network response.
    static func cachedGIF(seed: Int, width: Int, height: Int, sticker: Bool) -> Data {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("obadh-media-fixtures", isDirectory: true)
        let file = directory.appendingPathComponent("\(sticker ? "s" : "g")-\(seed % 40)-\(width)x\(height).gif")
        if let data = try? Data(contentsOf: file), !data.isEmpty { return data }
        return drawLock.withLock {
            autoreleasepool {
                let data = gif(seed: seed % 40, width: width, height: height, sticker: sticker)
                try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                try? data.write(to: file, options: .atomic)
                return data
            }
        }
    }

    /// An animation with enough movement and color to cost what a real one
    /// costs to decode: 24 full frames at the requested size.
    static func gif(seed: Int, width: Int, height: Int, sticker: Bool, frames: Int = 24) -> Data {
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "com.compuserve.gif" as CFString, frames, nil) else {
            return Data()
        }
        CGImageDestinationSetProperties(destination, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        let frameProperties = [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.06]] as CFDictionary
        let hue = CGFloat(seed % 12) / 12
        let space = CGColorSpaceCreateDeviceRGB()
        for index in 0..<frames {
            guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { continue }
            let phase = CGFloat(index) / CGFloat(frames)
            let w = CGFloat(width), h = CGFloat(height)
            if !sticker {
                let colors = [color(hue, 0.55, 0.95), color(hue + 0.12, 0.7, 0.75)] as CFArray
                if let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 1]) {
                    context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: w, y: h), options: [])
                }
                for stripe in 0..<6 {
                    context.setFillColor(color(hue + 0.3, 0.35, 1, alpha: 0.18))
                    let x = (CGFloat(stripe) / 6 + phase).truncatingRemainder(dividingBy: 1) * (w + 40) - 40
                    context.fill(CGRect(x: x, y: 0, width: 18, height: h))
                }
            }
            let angle = phase * 2 * .pi
            let radius = min(w, h) * (sticker ? 0.34 : 0.2)
            let center = CGPoint(x: w / 2 + cos(angle) * w * 0.18, y: h / 2 + sin(angle) * h * 0.18)
            context.setFillColor(color(hue + 0.5, 0.75, 1))
            context.fillEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
            context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.9))
            let eye = radius * 0.22
            for side in [-1.0, 1.0] {
                context.fillEllipse(in: CGRect(x: center.x + CGFloat(side) * radius * 0.4 - eye / 2,
                                               y: center.y + radius * 0.15, width: eye, height: eye * (0.4 + 0.6 * abs(cos(angle)))))
            }
            if let image = context.makeImage() { CGImageDestinationAddImage(destination, image, frameProperties) }
        }
        CGImageDestinationFinalize(destination)
        return output as Data
    }

    private static func color(_ hue: CGFloat, _ saturation: CGFloat, _ brightness: CGFloat, alpha: CGFloat = 1) -> CGColor {
        let h = (hue.truncatingRemainder(dividingBy: 1) + 1).truncatingRemainder(dividingBy: 1) * 6
        let c = brightness * saturation, x = c * (1 - abs(h.truncatingRemainder(dividingBy: 2) - 1)), m = brightness - c
        let (r, g, b): (CGFloat, CGFloat, CGFloat)
        switch Int(h) {
        case 0: (r, g, b) = (c, x, 0)
        case 1: (r, g, b) = (x, c, 0)
        case 2: (r, g, b) = (0, c, x)
        case 3: (r, g, b) = (0, x, c)
        case 4: (r, g, b) = (x, 0, c)
        default: (r, g, b) = (c, 0, x)
        }
        return CGColor(red: r + m, green: g + m, blue: b + m, alpha: alpha)
    }
}
#endif
