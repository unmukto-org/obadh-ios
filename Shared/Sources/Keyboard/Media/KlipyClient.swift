import Foundation

/// The single door to the network. Tests and DEBUG fixtures replace it.
protocol MediaTransport: Sendable {
    /// Returns the body and status. Throws `MediaFailure` only.
    /// A body larger than `maxBytes` is `.tooLarge` and is never fully read.
    func send(_ request: URLRequest, maxBytes: Int) async throws -> (data: Data, status: Int)
}

/// KLIPY search, media loading and the share trigger. Holds no state beyond
/// its configuration, so cancelling the calling task cancels the request.
struct KlipyClient: Sendable {
    let appKey: String
    let customerID: String
    let version: String
    let transport: MediaTransport

    func browse(kind: MediaKind, query: String, page: Int) async throws -> MediaPage {
        guard let request = KlipyAPI.browseRequest(appKey: appKey, kind: kind, query: query, page: page,
                                                   customerID: customerID, version: version) else {
            throw MediaFailure.unauthorized
        }
        let data = try await body(of: request, maxBytes: MediaSafety.maxJSONBytes)
        return try KlipyAPI.parsePage(data)
    }

    /// Loads one rendition straight from KLIPY and checks it is what was declared.
    func media(_ file: MediaFile, thumbnail: Bool) async throws -> Data {
        guard MediaSafety.isPlausible(file, thumbnail: thumbnail),
              let request = KlipyAPI.mediaRequest(for: file, version: version) else {
            throw thumbnail ? MediaFailure.invalid : MediaFailure.tooLarge
        }
        let limit = thumbnail ? MediaSafety.maxThumbnailBytes : MediaSafety.maxMediaBytes
        let data = try await body(of: request, maxBytes: limit)
        guard MediaSafety.isValid(data, as: file, thumbnail: thumbnail) else { throw MediaFailure.invalid }
        return data
    }

    /// Best effort: a failed share report never affects what the user sees.
    func share(kind: MediaKind, slug: String, query: String) async {
        guard let request = KlipyAPI.shareRequest(appKey: appKey, kind: kind, slug: slug, query: query,
                                                  customerID: customerID, version: version) else { return }
        _ = try? await transport.send(request, maxBytes: MediaSafety.maxJSONBytes)
    }

    private func body(of request: URLRequest, maxBytes: Int) async throws -> Data {
        let response: (data: Data, status: Int)
        do {
            response = try await transport.send(request, maxBytes: maxBytes)
        } catch let failure as MediaFailure {
            throw failure
        } catch is CancellationError {
            throw MediaFailure.cancelled
        } catch {
            throw MediaFailure.offline
        }
        if let failure = KlipyAPI.failure(forStatus: response.status) { throw failure }
        return response.data
    }
}

/// The real transport: an ephemeral session with no cookies, no credential
/// storage and no URL cache, so nothing KLIPY returns is written to disk.
/// Redirects are refused, and a body is abandoned the moment it exceeds its cap.
final class URLSessionMediaTransport: NSObject, MediaTransport, URLSessionTaskDelegate {
    private let session: URLSession
    private let redirectGuard = RedirectGuard()

    override init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = KlipyAPI.requestTimeout
        configuration.timeoutIntervalForResource = 30
        configuration.httpMaximumConnectionsPerHost = 4
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration, delegate: redirectGuard, delegateQueue: nil)
        super.init()
    }

    func invalidate() { session.invalidateAndCancel() }

    func send(_ request: URLRequest, maxBytes: Int) async throws -> (data: Data, status: Int) {
        do {
            let (stream, response) = try await session.bytes(for: request)
            guard let http = response as? HTTPURLResponse else { throw MediaFailure.server }
            guard http.statusCode == 200 else { return (Data(), http.statusCode) }
            if http.expectedContentLength > Int64(maxBytes) { throw MediaFailure.tooLarge }
            var data = Data()
            data.reserveCapacity(max(0, min(maxBytes, Int(clamping: http.expectedContentLength))))
            var buffer = [UInt8]()
            buffer.reserveCapacity(16 * 1024)
            for try await byte in stream {
                buffer.append(byte)
                if buffer.count == 16 * 1024 {
                    guard data.count + buffer.count <= maxBytes else { throw MediaFailure.tooLarge }
                    data.append(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                }
            }
            guard data.count + buffer.count <= maxBytes else { throw MediaFailure.tooLarge }
            data.append(contentsOf: buffer)
            return (data, 200)
        } catch let failure as MediaFailure {
            throw failure
        } catch is CancellationError {
            throw MediaFailure.cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw MediaFailure.cancelled
        } catch {
            // The error text can contain the request URL, which carries the app
            // key. It is dropped here and never logged or shown.
            throw MediaFailure.offline
        }
    }

    private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest) async -> URLRequest? {
            nil
        }
    }
}
