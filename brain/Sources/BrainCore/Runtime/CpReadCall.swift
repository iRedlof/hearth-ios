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
    private var handedOver = false

    var reply: (data: Data, response: HTTPURLResponse)? { lock.withLock { recorded } }

    /// Whether the request was handed to the transport. False only when it provably never left
    /// (it could not be built): an action with no reply is then refused, never uncertain
    /// (`CpActionDelivery.neverLeft`).
    var started: Bool { lock.withLock { handedOver } }

    /// Whether the gate or the pause refused the call before it left (`CallNotSent`).
    var refused: Bool { lock.withLock { notSent } }
    /// Until when the gate's hold refused it (`GateRefusal.held`); nil otherwise.
    var refusedUntil: Date? { lock.withLock { heldUntil } }
    private var notSent = false
    private var heldUntil: Date?

    /// `base` with the reply recorded. `cookie`, when given, replaces the request's `Cookie`
    /// header (an empty one removes it). Every request is sent on the lane its work chose
    /// (`CpLane.sending`). A call the gate or the account's pause refused (`CallNotSent`) never
    /// left: it is not `started`.
    func wrapping(_ base: @escaping CpClient.Transport, cookie: String? = nil) -> CpClient.Transport {
        { [self] request in
            var sent = request
            if let cookie { sent.setValue(cookie.isEmpty ? nil : cookie, forHTTPHeaderField: "Cookie") }
            lock.withLock { handedOver = true }
            do {
                let (data, response) = try await CpLane.sending { try await base(sent) }
                lock.withLock { recorded = (data, response) }
                return (data, response)
            } catch let refused as any CallNotSent {
                lock.withLock {
                    handedOver = false
                    notSent = true
                    if case .held(let until)? = refused as? GateRefusal { heldUntil = until }
                }
                throw refused
            }
        }
    }
}

/// The gate lane of every ChargePoint call (spec §4): set by the work the call belongs to
/// (`working`), and put in `GateLane.current` right at the send (`sending`), so the shared gate
/// (`ChargePointGate.transport`) orders it. Work that names no lane sends on lane 4, the
/// background, explicitly.
enum CpLane {
    /// The lane the running work chose; nil: none (the background).
    @TaskLocal static var chosen: GateLane?
    /// A test probe: true inside `sending`, so a stub transport can tell a call that went
    /// through it from one that bypassed it.
    @TaskLocal static var explicit = false

    /// Runs `body` as work on `lane`: every call it makes is sent on that lane.
    nonisolated(nonsending) static func working<T>(_ lane: GateLane,
                                                   _ body: nonisolated(nonsending) () async throws -> T)
        async rethrows -> T {
        try await $chosen.withValue(lane, operation: body)
    }

    /// Runs one act's WHOLE flow (its preflight, the act, a re-sign-in it needs, its confirming
    /// read, a stop's acknowledgement polls; or "Sign in now") as one `GateAct`, a new id each
    /// time: during a DataDome hold the gate lets exactly one act per account per hold step through
    /// (`ChargePointGate`). Nothing inside may start an unstructured `Task` that calls ChargePoint
    /// (it would lose the act).
    nonisolated(nonsending) static func act<T>(_ kind: GateAct.Kind,
                                               _ body: nonisolated(nonsending) () async throws -> T)
        async rethrows -> T {
        try await GateAct.$current.withValue(GateAct(kind: kind), operation: body)
    }

    /// The gate's act kind of an acting command; nil for one that calls no action.
    static func actKind(_ kind: BrainCommandKind) -> GateAct.Kind? {
        switch kind {
        case .accept: .accept
        case .snooze: .snooze
        case .rejoin: .unsnooze
        case .still, .done: .answer
        case .join, .joinAuto: .join
        case .leave: .leave
        case .stop: .stop
        case .signIn, .autoOn, .autoOff, .watchOnlyOn, .watchOnlyOff, .checkPlugs: nil
        }
    }

    /// Sends one call: `GateLane.current` is the work's lane, or the background.
    nonisolated(nonsending) static func sending<T>(_ body: nonisolated(nonsending) () async throws -> T)
        async rethrows -> T {
        try await GateLane.$current.withValue(chosen ?? .background) {
            try await $explicit.withValue(true, operation: body)
        }
    }

    /// Whether a sign-in on the current work is a background one (not for an owner's action).
    static var background: Bool { (chosen ?? .background) >= .runRead }

    /// The lane of an owner command's work (spec §4): offer-window acts first, then join, leave
    /// and stop (with the sign-in they need); a plug check is background. Nil: no call.
    static func of(_ kind: BrainCommandKind) -> GateLane {
        switch kind {
        case .accept, .snooze, .rejoin, .still, .done: .offerWindow
        case .join, .joinAuto, .leave, .stop, .signIn, .autoOn, .autoOff, .watchOnlyOn, .watchOnlyOff: .joinLeave
        case .checkPlugs: .background
        }
    }
}

/// One read the brain makes: the periodic ones, and the checks around an action.
///
/// These and `CpActionCall` are the only ChargePoint calls the runtime makes (besides the
/// password sign-in and the public stations search). Every `CpActionCall` is gated by watch-only
/// (`AccountRuntime.actsAllowed`), checked right before it is sent.
struct CpRead: Sendable {
    let host: CpHost
    /// The secret-free name stored in events and shown in request steps.
    let name: String
    let call: @Sendable (CpClient) async throws -> String
    /// A 2xx body naming DataDome is its challenge page, a block (as the public map reads it):
    /// set for the charging detail, whose 200 replies are otherwise counted (QA-57 review).
    var twoHundredMayBeDataDome = false

    static let userStatus = CpRead(host: .map, name: "user status") { try await $0.userStatus() }
    static let profile = CpRead(host: .account, name: "profile") { try await $0.profile() }
    /// The place in line (ruling R13): read only while the map shows the owner in line.
    static let placeInLine = CpRead(host: .account, name: "place in line") { try await $0.inlineStatus() }
    /// The offer's snoozes left (the snooze preflight): a portal-host read keyed by the offer token,
    /// which is never recorded. `encodedToken` is the token made a path segment
    /// (`cpTokenPathSegment`: as ChargePoint gave it, as Android sends it).
    static func snoozeDetail(encodedToken: String) -> CpRead {
        CpRead(host: .portal, name: "snooze detail") { try await $0.snoozeDetail(offerToken: encodedToken) }
    }
    /// A live charging session's numbers (power, energy, time): read with each map read while
    /// ChargePoint shows a session, as the iPhone does.
    static func chargingDetail(sessionId: Int64) -> CpRead {
        CpRead(host: .driver, name: "charging detail", call: { try await $0.chargingDetail(sessionId: sessionId) },
               twoHundredMayBeDataDome: true)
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
        // Refused before it left (the gate's hold, a paused account): no call to record.
        if error is CancellationError || error is any CallNotSent || Task.isCancelled { return .cancelled }
        return .unreachable(reason: cpUnreachableReason(error))
    }

    /// A read whose 2xx body is DataDome's challenge (`cpBodyIsDataDomeChallenge`) is blocked, as
    /// the public map's is (`publicMapOutcome`); the rest as `classify` says.
    static func twoHundredDataDome(_ outcome: CpReadOutcome, reply: (data: Data, response: HTTPURLResponse)?)
        -> CpReadOutcome {
        guard case .ok = outcome, let (data, _) = reply, cpBodyIsDataDomeChallenge(data) else { return outcome }
        return .blocked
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
