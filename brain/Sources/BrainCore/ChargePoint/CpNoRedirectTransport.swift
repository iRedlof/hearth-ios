import AsyncHTTPClient
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore
import NIOCore
import NIOHTTPCompression

/// Limits of `cpNoRedirectTransport`.
public enum CpNoRedirect {
    /// The whole call (wait for a connection, connect, TLS, send, wait, read the whole body) must
    /// finish within this many seconds.
    public static let resourceTimeout: TimeInterval = 30
    /// A reply body larger than this is refused (`CpNoRedirectTransportError.replyTooLarge`).
    public static let maxReplyBytes = 1_048_576
    /// Connecting (TCP and TLS) must finish within this many seconds.
    static let connectTimeout: TimeInterval = 10
    /// The connection may sit this many seconds without a byte arriving: an idle timer, reset by
    /// every byte, so only `resourceTimeout` bounds a trickling reply. One value for every call
    /// (AsyncHTTPClient sets it per client); `URLRequest.timeoutInterval` is not used.
    static let idleReadTimeout: TimeInterval = 20
    /// Added to a ChargePoint request that does not set them. HearthCore's `CpClient` sets neither;
    /// without them every poll would reach DataDome looking like a bot, so it carries the
    /// ChargePoint app's User-Agent (as the sign-in does) and a US-English Accept-Language.
    /// `Accept-Encoding: deflate, gzip` is added by the client itself, which inflates the reply
    /// (see `CpHTTPClient`).
    static let defaultHeaders: [(name: String, value: String)] = [
        ("User-Agent", CpSignIn.userAgent),
        ("Accept-Language", "en-US,en;q=0.9"),
    ]
}

public enum CpNoRedirectTransportError: Error, Sendable, Equatable {
    case replyTooLarge
}

/// The process's one HTTP client (swift-server/async-http-client on swift-nio): every ChargePoint
/// call and Supervisor discovery.
///
/// - Redirects are never followed (`.disallow`): a 3xx comes back as the reply itself, and
///   `cpPasswordSignIn` turns it into `.failed`, so the password body and cookies go only to the
///   URL they were addressed to.
/// - No cookie storage: the client parses no cookies and keeps none. The brain's `CpCookieJar`
///   is the only cookie state, sent explicitly as each request's `Cookie` header.
/// - TLS: certificates are verified in full against the system's trust roots (AsyncHTTPClient's
///   default `TLSConfiguration.makeClientConfiguration()`; swift-nio-ssl on Linux).
/// - Compressed replies: a request without its own `Accept-Encoding` asks for `deflate, gzip`
///   (the old URLSession transport, through libcurl, asked for compression too), and the reply is
///   inflated with the same 1 MB cap as a plain body (`.replyTooLarge`).
/// - One connection per call (`maximumUsesPerConnection = 1`), as the former per-call URLSession
///   had: a request is never written to a pooled connection the server may have closed meanwhile.
/// - A failed connection is reported at once (`retryConnectionEstablishment = false`); the brain's
///   own schedule and sign-in ladder are the only retry policy.
///
/// The add-on makes one in `main.swift` for ChargePoint and Supervisor discovery;
/// `BrainServer.run()` shuts it down once its service group has ended, so after every part that
/// uses it has stopped. Tests make their own and shut it down (`shutdown()` is required before the
/// last reference goes: debug builds trap otherwise).
public final class CpHTTPClient: Sendable {
    let client: HTTPClient

    public init() {
        var configuration = HTTPClient.Configuration(
            redirectConfiguration: .disallow,
            timeout: .init(connect: .cpSeconds(CpNoRedirect.connectTimeout),
                           read: .cpSeconds(CpNoRedirect.idleReadTimeout)),
            decompression: .enabled(limit: .size(CpNoRedirect.maxReplyBytes)))
        configuration.maximumUsesPerConnection = 1
        configuration.connectionPool.retryConnectionEstablishment = false
        // macOS (tests) runs Network.framework: fail a refused connection instead of waiting for
        // the network to change.
        configuration.networkFrameworkWaitForConnectivity = false
        client = HTTPClient(eventLoopGroup: HTTPClient.defaultEventLoopGroup, configuration: configuration)
    }

    /// Ends every call in flight and closes every connection. Throws
    /// `HTTPClientError.alreadyShutdown` when called a second time.
    public func shutdown() async throws {
        try await client.shutdown()
    }
}

/// The real ChargePoint transport over `http`: never follows a redirect, keeps no cookies, and
/// ends every call within `deadline` seconds (`CpNoRedirect.resourceTimeout` in production;
/// tests pass a short one).
///
/// - Overall deadline: the whole call, body included, races a timer and throws
///   `URLError(.timedOut)` when the timer wins (AsyncHTTPClient's own request deadline covers the
///   head only; it is passed too).
/// - Reply bodies over `CpNoRedirect.maxReplyBytes` throw `CpNoRedirectTransportError.replyTooLarge`.
/// - Cancelling the calling task cancels the request inside AsyncHTTPClient, which fails it
///   promptly; the call then throws `CancellationError`. Everything is structured (a task group,
///   no unstructured task), so nothing of the call outlives it.
/// - The reply is an `HTTPURLResponse` for the URL AsyncHTTPClient answered (its history), else
///   the request's, with every header; repeated headers (several `Set-Cookie`) are folded into one
///   comma-joined value, as Foundation does. An inflated reply drops `Content-Encoding` and the
///   compressed `Content-Length` (`cpURLResponse`).
public func cpNoRedirectTransport(_ http: CpHTTPClient,
                                  deadline: TimeInterval = CpNoRedirect.resourceTimeout) -> CpClient.Transport {
    brainHTTPTransport(http, deadline: deadline, defaultHeaders: CpNoRedirect.defaultHeaders)
}

/// The same transport for any host, adding only `defaultHeaders` a request does not set itself
/// (Supervisor discovery passes none).
func brainHTTPTransport(_ http: CpHTTPClient, deadline: TimeInterval,
                        defaultHeaders: [(name: String, value: String)] = []) -> CpClient.Transport {
    let client = http.client
    return { request in try await cpCall(request, client: client, deadline: deadline, defaultHeaders: defaultHeaders) }
}

private func cpCall(_ request: URLRequest, client: HTTPClient, deadline: TimeInterval,
                    defaultHeaders: [(name: String, value: String)]) async throws -> (Data, HTTPURLResponse) {
    try Task.checkCancellation()
    let outgoing = try cpClientRequest(request, defaultHeaders: defaultHeaders)
    guard let url = request.url else { throw URLError(.badURL) }
    let limit = TimeAmount.cpSeconds(deadline)
    do {
        return try await cpWithin(seconds: deadline) {
            let response = try await client.execute(outgoing, deadline: .now() + limit)
            let body = try await response.body.collect(upTo: CpNoRedirect.maxReplyBytes)
            let reply = try cpURLResponse(response, requestURL: url)
            return (Data(body.readableBytesView), reply)
        }
    } catch {
        throw cpTransportError(error, cancelled: Task.isCancelled)
    }
}

/// `body`, or `URLError(.timedOut)` once `seconds` have passed (the loser is cancelled and
/// awaited before this returns).
private func cpWithin<T: Sendable>(seconds: TimeInterval,
                                   _ body: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask(operation: body)
        group.addTask {
            try await Task.sleep(for: .cpSeconds(seconds))
            throw URLError(.timedOut)
        }
        defer { group.cancelAll() }
        guard let first = try await group.next() else { throw URLError(.timedOut) }
        return first
    }
}

/// The brain's error for what AsyncHTTPClient threw. A cancelled caller always gets
/// `CancellationError` (the runtime records nothing for it); timeouts become `URLError(.timedOut)`
/// and an oversized body `replyTooLarge`. Anything else is passed on: the runtime logs only its
/// type name.
func cpTransportError(_ error: Error, cancelled: Bool) -> Error {
    if cancelled || error is CancellationError { return CancellationError() }
    if error is NIOTooManyBytesError { return CpNoRedirectTransportError.replyTooLarge }
    if error as? NIOHTTPDecompression.DecompressionError == .limit { return CpNoRedirectTransportError.replyTooLarge }
    if let clientError = error as? HTTPClientError, cpTimeouts.contains(clientError) { return URLError(.timedOut) }
    return error
}

private let cpTimeouts: [HTTPClientError] = [
    .deadlineExceeded, .readTimeout, .writeTimeout, .connectTimeout, .tlsHandshakeTimeout,
    .getConnectionFromPoolTimeout,
]

extension TimeAmount {
    static func cpSeconds(_ seconds: TimeInterval) -> TimeAmount {
        .nanoseconds(Int64(max(seconds, 0) * 1_000_000_000))
    }
}

extension Duration {
    static func cpSeconds(_ seconds: TimeInterval) -> Duration {
        .nanoseconds(Int64(max(seconds, 0) * 1_000_000_000))
    }
}
