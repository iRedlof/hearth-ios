import AsyncHTTPClient
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import NIOCore
import NIOHTTP1

// Translation between Foundation's request/response types (the `CpClient.Transport` signature
// every caller uses) and AsyncHTTPClient's.

/// Headers the client frames itself from the body; a caller's copy is dropped so it can never
/// disagree with the bytes sent.
private let cpFramingHeaders: Set<String> = ["content-length", "transfer-encoding"]

/// `request` for AsyncHTTPClient: its URL, method (GET when unset), every header except the
/// framing ones, each of `defaultHeaders` it does not set itself (names compared without case),
/// and its body. Only http and https URLs are accepted.
func cpClientRequest(_ request: URLRequest,
                     defaultHeaders: [(name: String, value: String)] = []) throws -> HTTPClientRequest {
    guard let url = request.url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
          url.host != nil else {
        throw URLError(.unsupportedURL)
    }
    var outgoing = HTTPClientRequest(url: url.absoluteString)
    outgoing.method = HTTPMethod(rawValue: request.httpMethod ?? "GET")
    let fields = (request.allHTTPHeaderFields ?? [:]).sorted { $0.key.lowercased() < $1.key.lowercased() }
    for (name, value) in fields where !cpFramingHeaders.contains(name.lowercased()) {
        outgoing.headers.add(name: name, value: value)
    }
    for (name, value) in defaultHeaders where !outgoing.headers.contains(name: name) {
        outgoing.headers.add(name: name, value: value)
    }
    if let body = request.httpBody {
        outgoing.body = .bytes(ByteBuffer(bytes: body))
    }
    return outgoing
}

/// The reply as an `HTTPURLResponse` for the URL AsyncHTTPClient says answered (the last request
/// in its history; `requestURL` only when it kept none), so `cpPasswordSignIn`'s "reply came from
/// another address" backstop checks what really answered. Every header is kept; a name that
/// repeats (several `Set-Cookie`) keeps its first spelling and its values joined by ", " in
/// arrival order, which is how Foundation folds them and how `CpCookieJar` reads them. When the
/// client inflated the body, `Content-Encoding` and the compressed `Content-Length` are dropped,
/// since they describe bytes the caller never sees.
func cpURLResponse(_ response: HTTPClientResponse, requestURL: URL) throws -> HTTPURLResponse {
    let dropped = cpWasInflated(response.headers) ? cpInflatedBodyHeaders : []
    var fields: [String: String] = [:]
    var spelling: [String: String] = [:]
    for (name, value) in response.headers where !dropped.contains(name.lowercased()) {
        let key = name.lowercased()
        if let first = spelling[key] {
            fields[first] = fields[first].map { "\($0), \(value)" } ?? value
        } else {
            spelling[key] = name
            fields[name] = value
        }
    }
    guard let reply = HTTPURLResponse(url: response.url ?? requestURL, statusCode: Int(response.status.code),
                                      httpVersion: "HTTP/\(response.version.major).\(response.version.minor)",
                                      headerFields: fields) else {
        throw URLError(.badServerResponse)
    }
    return reply
}

/// Headers that describe a compressed body, not the inflated one handed back.
private let cpInflatedBodyHeaders: Set<String> = ["content-encoding", "content-length"]

/// Whether the client's decompressor inflated this reply: the same test NIOHTTPCompression makes
/// (the first `Content-Encoding` token, lower-cased, is `gzip` or `deflate`).
func cpWasInflated(_ headers: HTTPHeaders) -> Bool {
    guard let encoding = headers[canonicalForm: "Content-Encoding"].first?.lowercased() else { return false }
    return encoding == "gzip" || encoding == "deflate"
}
