import Foundation

/// Request building and response parsing for KLIPY's v1 API. Pure functions:
/// the network lives in `KlipyClient`, behind `MediaTransport`.
enum KlipyAPI {
    static let perPage = 24
    static let maxPage = 20
    static let maxQueryLength = 120
    static let requestTimeout: TimeInterval = 12

    /// Fixed, not read from the device: results are tuned for Bangladesh and the
    /// strictest content filter KLIPY offers.
    static let locale = "bd"
    static let contentFilter = "high"
    static let formatFilter = "gif,webp"

    static func userAgent(version: String) -> String { "Obadh-iOS/\(version)" }

    private static func endpoint(appKey: String, kind: MediaKind, route: String, query: [URLQueryItem]) -> URL? {
        guard !appKey.isEmpty, appKey.utf8.allSatisfy({ $0 > 0x20 && $0 < 0x7F && $0 != 0x2F && $0 != 0x3F && $0 != 0x23 }) else {
            return nil
        }
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = MediaSafety.apiHost
        parts.path = "/api/v1/\(appKey)/\(kind.path)/\(route)"
        if !query.isEmpty {
            parts.queryItems = query
            // URLComponents leaves "+" alone, and a server reads it as a space.
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        return parts.url
    }

    private static func request(_ url: URL, version: String, accept: String) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: requestTimeout)
        request.setValue(userAgent(version: version), forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.httpShouldHandleCookies = false
        return request
    }

    /// Trending when `query` is blank, search otherwise. The query is the only
    /// text the user typed that ever leaves the device.
    static func browseRequest(appKey: String, kind: MediaKind, query: String, page: Int,
                              customerID: String, version: String) -> URLRequest? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...maxPage).contains(page), trimmed.count <= maxQueryLength else { return nil }
        var items = [
            URLQueryItem(name: "page", value: String(page)),
            URLQueryItem(name: "per_page", value: String(perPage)),
            URLQueryItem(name: "customer_id", value: customerID),
            URLQueryItem(name: "locale", value: locale),
            URLQueryItem(name: "content_filter", value: contentFilter),
            URLQueryItem(name: "format_filter", value: formatFilter)
        ]
        if !trimmed.isEmpty { items.append(URLQueryItem(name: "q", value: trimmed)) }
        guard let url = endpoint(appKey: appKey, kind: kind, route: trimmed.isEmpty ? "trending" : "search", query: items) else {
            return nil
        }
        return request(url, version: version, accept: "application/json")
    }

    /// KLIPY's share trigger, sent once the item has been handed to the user.
    /// `q` is the search that found it, empty for trending and recents.
    static func shareRequest(appKey: String, kind: MediaKind, slug: String, query: String,
                             customerID: String, version: String) -> URLRequest? {
        guard MediaSafety.isSlug(slug),
              let url = endpoint(appKey: appKey, kind: kind, route: "share/\(slug)", query: []),
              let body = try? JSONSerialization.data(withJSONObject: [
                  "customer_id": customerID,
                  "q": String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxQueryLength))
              ], options: [.sortedKeys]) else { return nil }
        var request = request(url, version: version, accept: "application/json")
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        return request
    }

    static func mediaRequest(for file: MediaFile, version: String) -> URLRequest? {
        guard MediaSafety.isMediaURL(file.url) else { return nil }
        return request(file.url, version: version, accept: "image/gif,image/webp")
    }

    static func failure(forStatus status: Int) -> MediaFailure? {
        switch status {
        case 200: return nil
        case 429: return .rateLimited
        case 401, 403: return .unauthorized
        default: return .server
        }
    }

    /// Parses a search or trending page. Items keep the order KLIPY returned.
    /// An entry is skipped only when it is an advertisement (monetization is off
    /// for Obadh) or when none of its files passes the safety bounds.
    static func parsePage(_ data: Data) throws -> MediaPage {
        guard data.count <= MediaSafety.maxJSONBytes,
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw MediaFailure.invalid
        }
        guard root["result"] as? Bool == true else { throw MediaFailure.server }
        guard let payload = root["data"] as? [String: Any], let rows = payload["data"] as? [Any] else {
            throw MediaFailure.invalid
        }
        var seen = Set<String>()
        var items: [MediaItem] = []
        for case let row as [String: Any] in rows.prefix(50) {
            if isAdvertisement(row) { continue }
            guard let slug = row["slug"] as? String, MediaSafety.isSlug(slug), !seen.contains(slug),
                  let sizes = row["file"] as? [String: Any] else { continue }
            let files = files(from: sizes)
            guard let preview = MediaSafety.preview(from: files) else { continue }
            seen.insert(slug)
            let title = (row["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "KLIPY animation"
            items.append(MediaItem(slug: slug, title: String(title.prefix(160)),
                                   attribution: attribution(in: row), preview: preview, files: files,
                                   blurPreview: blurPreview(row["blur_preview"])))
        }
        return MediaPage(items: items, hasNext: payload["has_next"] as? Bool ?? false)
    }

    private static func isAdvertisement(_ row: [String: Any]) -> Bool {
        (row["type"] as? String) == "ad" || (row["is_ad"] as? Bool) == true || row["advertisement"] != nil
    }

    private static func files(from sizes: [String: Any]) -> [MediaFile] {
        var result: [MediaFile] = []
        var urls = Set<URL>()
        for size in ["xs", "sm", "md", "hd"] {
            guard let variants = sizes[size] as? [String: Any] else { continue }
            for format in [MediaFormat.gif, .webp] {
                guard let entry = variants[format.rawValue] as? [String: Any],
                      let text = entry["url"] as? String, let url = URL(string: text),
                      let width = integer(entry["width"]), let height = integer(entry["height"]),
                      let bytes = integer(entry["size"]) else { continue }
                let file = MediaFile(url: url, format: format, width: width, height: height, bytes: bytes)
                guard MediaSafety.isPlausible(file, thumbnail: false), urls.insert(url).inserted else { continue }
                result.append(file)
            }
        }
        return result
    }

    private static func integer(_ value: Any?) -> Int? {
        // NSNumber also bridges booleans and fractions; accept whole numbers only.
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double == double.rounded(), abs(double) < 1e9 else { return nil }
        return number.intValue
    }

    private static func attribution(in row: [String: Any]) -> String {
        var author = ""
        for key in ["user", "creator", "author"] where author.isEmpty {
            if let object = row[key] as? [String: Any] {
                author = (object["username"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? (object["name"] as? String) ?? ""
            } else if let text = row[key] as? String, text != "null" {
                author = text
            }
        }
        let source = (row["source"] as? String).flatMap { $0 == "null" ? nil : $0 } ?? ""
        return [String(author.prefix(100)), String(source.prefix(160))].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// `data:image/jpeg;base64,...`, a few hundred bytes. Anything else is ignored.
    private static func blurPreview(_ value: Any?) -> Data? {
        guard let text = value as? String, text.utf8.count <= 16 * 1024,
              text.hasPrefix("data:image/jpeg;base64,"),
              let data = Data(base64Encoded: String(text.dropFirst("data:image/jpeg;base64,".count))),
              data.count >= 4, data[data.startIndex] == 0xFF, data[data.startIndex + 1] == 0xD8 else { return nil }
        return data
    }
}
