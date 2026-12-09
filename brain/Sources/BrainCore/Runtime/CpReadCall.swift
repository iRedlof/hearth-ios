import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore

/// Records the raw reply of the one ChargePoint request it wraps, so the runtime can see the
/// HTTP code, body and `Set-Cookie` that `CpClient` and `cpPasswordSignIn` keep to themselves.
///
/// HearthCore's `CpClient` sends only `Cookie: coulomb_sess=<token>`. The brain must also send
/// `auth-session` and `datadome` (spec §5.2), so `wrapping(_:cookie:)` replaces that header with
/// the whole jar's (already validated, see `CpCookieJar.header`). HearthCore is left unchanged.
final class CpReplyTap: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: (data: Data, response: HTTPURLResponse)?
    private var firstRecorded: (data: Data, response: HTTPURLResponse)?
    private var handedOver = false

    var reply: (data: Data, response: HTTPURLResponse)? { lock.withLock { recorded } }
    /// The first reply, when the call made several (stop, then its acknowledgement).
    var first: (data: Data, response: HTTPURLResponse)? { lock.withLock { firstRecorded } }
    /// Whether the request was handed to the transport. False only when it provably never left
    /// (it could not be built): an action with no reply is then refused, never uncertain
    /// (`CpActionDelivery.neverLeft`).
    var started: Bool { lock.withLock { handedOver } }

    /// `base` with the reply recorded. `cookie`, when given, replaces the request's `Cookie`
    /// header (an empty one removes it).
    func wrapping(_ base: @escaping CpClient.Transport, cookie: String? = nil) -> CpClient.Transport {
        { [self] request in
            var sent = request
            if let cookie { sent.setValue(cookie.isEmpty ? nil : cookie, forHTTPHeaderField: "Cookie") }
            lock.withLock { handedOver = true }
            let (data, response) = try await base(sent)
            lock.withLock {
                recorded = (data, response)
                if firstRecorded == nil { firstRecorded = (data, response) }
            }
            return (data, response)
        }
    }
}

/// One read the brain makes: the periodic ones, and the checks around an action.
///
/// These and `CpActionCall` are the only ChargePoint calls the runtime makes (besides the
/// password sign-in and the public stations search). Every `CpActionCall` is gated by watch-only
/// (`BrainRuntime.actsAllowed`), checked right before it is sent.
struct CpRead: Sendable {
    let host: CpHost
    /// The secret-free name stored in events and shown in request steps.
    let name: String
    let call: @Sendable (CpClient) async throws -> String

    static let userStatus = CpRead(host: .map, name: "user status") { try await $0.userStatus() }
    static let profile = CpRead(host: .account, name: "profile") { try await $0.profile() }
    /// The place in line (ruling R13): read only while the map shows the owner in line.
    static let placeInLine = CpRead(host: .account, name: "place in line") { try await $0.inlineStatus() }
    /// The offer's snoozes left (the snooze preflight): a portal-host read keyed by the offer token,
    /// which is never recorded.
    static func snoozeDetail(offerToken: String) -> CpRead {
        CpRead(host: .portal, name: "snooze detail") { try await $0.snoozeDetail(offerToken: offerToken) }
    }
    /// A live charging session's numbers (power, energy, time): read with each map read while
    /// ChargePoint shows a session, as the iPhone does.
    static func chargingDetail(sessionId: Int64) -> CpRead {
        CpRead(host: .driver, name: "charging detail") { try await $0.chargingDetail(sessionId: sessionId) }
    }
}

/// How one read went, from the raw reply (never from `CpClient`'s error text).
enum CpReadOutcome: Equatable, Sendable {
    case ok(code: Int, body: String)
    /// HTTP 401: this host refused the session.
    case unauthorized
    /// HTTP 403 from DataDome's bot check: counted as blocked, never as a logout.
    case blocked
    /// Any other answer.
    case refused(code: Int)
    /// No answer at all (offline, DNS, timeout): a transport error, never a logout.
    case unreachable(reason: String)
    /// The task was cancelled (shutdown): nothing is recorded.
    case cancelled

    static func classify(reply: (data: Data, response: HTTPURLResponse)?, error: Error?) -> CpReadOutcome {
        if let (data, response) = reply {
            let code = response.statusCode
            switch code {
            case 200..<300: return .ok(code: code, body: String(decoding: data, as: UTF8.self))
            case 401: return .unauthorized
            case 403 where cpIsDataDomeBlock(data: data, response: response): return .blocked
            default: return .refused(code: code)
            }
        }
        if error is CancellationError || Task.isCancelled { return .cancelled }
        return .unreachable(reason: cpUnreachableReason(error))
    }

    /// The HTTP code a request step shows (`.some(nil)`: no reply); nil when nothing is recorded.
    var stepCode: Int?? {
        switch self {
        case .ok(let code, _), .refused(let code): code
        case .unauthorized: 401
        case .blocked: 403
        case .unreachable: .some(nil)
        case .cancelled: nil
        }
    }

    /// The event the store keeps for this read; nil when nothing is recorded.
    func event(_ read: CpRead, ms: Int) -> BrainEvent? { event(host: read.host, name: read.name, ms: ms) }

    /// The same for a call that is not a periodic read (the public stations search).
    func event(host: CpHost, name: String, ms: Int) -> BrainEvent? {
        switch self {
        case .ok(let code, _): .call(host: host, name: name, code: code, ms: ms)
        case .unauthorized: .call(host: host, name: name, code: 401, ms: ms)
        case .blocked: .callBlocked(host: host, name: name, ms: ms)
        case .refused(let code): .call(host: host, name: name, code: code, ms: ms)
        case .unreachable: .call(host: host, name: name, code: nil, ms: ms)
        case .cancelled: nil
        }
    }
}

/// A short, secret-free reason for a transport error (the request is never included).
func cpUnreachableReason(_ error: Error?) -> String {
    if error as? CpNoRedirectTransportError == .replyTooLarge { return "reply too large" }
    if let urlError = error as? URLError { return "unreachable (URLError \(urlError.code.rawValue))" }
    return "unreachable (\(error.map { "\(type(of: $0))" } ?? "no reply"))"
}

/// Milliseconds since `start` on the monotonic clock (call durations never jump with the wall
/// clock).
func cpElapsedMs(since start: ContinuousClock.Instant) -> Int {
    let elapsed = ContinuousClock.now - start
    return Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
}

/// "map host · user status · 200 · 480 ms", the detail of a request step (dashboard wording).
func cpCallDetail(host: CpHost, name: String, code: Int?, ms: Int) -> String {
    [ "\(host.rawValue) host", name, code.map(String.init) ?? "no reply", "\(ms) ms" ].joined(separator: " · ")
}
