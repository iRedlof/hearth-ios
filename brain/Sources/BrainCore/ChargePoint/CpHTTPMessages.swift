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
/// framing ones, and its body. Only http and https URLs are accepted.
func cpClientRequest(_ request: URLRequest) throws -> HTTPClientRequest {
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
    if let body = request.httpBody {
        outgoing.body = .bytes(ByteBuffer(bytes: body))
    }
    return outgoing
}

/// The reply as an `HTTPURLResponse` for `url` (redirects are never followed, so the reply is
/// always the request URL's). Every header is kept; a name that repeats (several `Set-Cookie`)
/// keeps its first spelling and its values joined by ", " in arrival order, which is how
/// Foundation folds them and how `CpCookieJar` reads them.
func cpURLResponse(url: URL, status: Int, version: HTTPVersion, headers: HTTPHeaders) throws -> HTTPURLResponse {
    var fields: [String: String] = [:]
    var spelling: [String: String] = [:]
    for (name, value) in headers {
        let key = name.lowercased()
        if let first = spelling[key] {
            fields[first] = fields[first].map { "\($0), \(value)" } ?? value
        } else {
            spelling[key] = name
            fields[name] = value
        }
    }
    guard let response = HTTPURLResponse(url: url, statusCode: status,
                                         httpVersion: "HTTP/\(version.major).\(version.minor)",
                                         headerFields: fields) else {
        throw URLError(.badServerResponse)
    }
    return response
}
