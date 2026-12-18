import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore
@testable import BrainCore

// An in-memory ChargePoint for the runtime tests: a `CpClient.Transport` scripted per endpoint,
// recording every request it is sent. It never reaches a network. Reply shapes are copied from
// HearthCore's fixtures (`CpScriptedTransport`, `ChargePointTests`), which brain/ cannot link.

/// Obvious fakes only: no real ChargePoint account is ever used in tests.
enum StubAccount {
    static let email = "person@example.invalid"
    static let password = "fake-password-7f3a9c"
    static let credentials = CpCredentials(email: email, password: password)
    static let udid = "00000000-0000-4000-8000-00000000b005"
    static let userId: Int64 = 4242
}

enum StubBodies {
    /// `CpScriptedTransport.idle`: not in line.
    static let idle = #"{"user_status":{}}"#
    /// `ChargePointTests`' real-shaped offer: a charger is offered and waits for an answer.
    static let acceptPending = #"{"user_status":{"waitlist":{"state":{"state":"ACCEPT_PENDING","regionId":0,"#
        + #""currentTimeUTC":1792372115,"startTimeUTC":1792372024,"deviceId":16235001,"duration":1200,"#
        + #""token":"T0K3N","portNo":1},"stations":[{"deviceId":13104611,"name":"MG MG-7 P2"},"#
        + #"{"deviceId":16235001,"name":"MG MG-29 P3"}]}}}"#
    static let profile = #"{"user":{"userId":4242,"email":"person@example.invalid"}}"#
    /// The account host's place in line.
    static let inline = #"{"positionInline":3}"#
    static let dataDomeBlock = #"{"url":"https://geo.captcha-delivery.com/captcha/?initialCid=x","datadome":1}"#

    static func signedIn(session: String) -> String {
        #"{"sessionId":"\#(session)","ssoSessionId":"sso-\#(session)","user":{"userId":4242}}"#
    }
}

final class StubChargePoint: @unchecked Sendable {
    enum Kind: String, CaseIterable, Sendable {
        case login, userStatus, stations, profile, inlineStatus
        case join, leave, accept, snooze, unsnooze, still, done, snoozeDetail, chargingDetail, startStop, ack, other
        case stationInfo
    }

    enum Reply: Sendable {
        case http(Int, body: String, headers: [String: String] = [:])
        case offline(URLError.Code)
    }

    struct Sent: Sendable {
        let kind: Kind
        let request: URLRequest
        var cookie: String? { request.value(forHTTPHeaderField: "Cookie") }
    }

    /// The endpoints the brain must never call while watch-only.
    static let actions: Set<Kind> = [.join, .leave, .accept, .snooze, .unsnooze, .still, .done, .startStop]

    private let lock = NSLock()
    private var queued: [Kind: [Reply]] = [:]
    private var defaults: [Kind: Reply] = [:]
    private var responders: [Kind: @Sendable (URLRequest) -> Reply] = [:]
    private var sent: [Sent] = []
    private var logins = 0
    private var hook: (@Sendable (Kind) -> Void)?
    private var hanging: Set<Kind> = []
    private var holds: [Kind: ReplyHold] = [:]

    init() {
        defaults[.userStatus] = .http(200, body: StubBodies.idle)
        defaults[.profile] = .http(200, body: StubBodies.profile)
        defaults[.inlineStatus] = .http(200, body: StubBodies.inline)
    }

    /// Replies used once each, in order, before the endpoint's default.
    func script(_ kind: Kind, _ replies: [Reply]) {
        lock.withLock { queued[kind, default: []].append(contentsOf: replies) }
    }

    func setDefault(_ kind: Kind, _ reply: Reply) {
        lock.withLock { defaults[kind] = reply }
    }

    /// `kind` answered from the request itself (after any scripted reply, before the default), as
    /// ChargePoint answers what the request names. `reply` must not call back into the stub.
    func respond(_ kind: Kind, _ reply: @escaping @Sendable (URLRequest) -> Reply) {
        lock.withLock { responders[kind] = reply }
    }

    /// Runs before each reply (for example to inspect files while a sign-in is in flight).
    func onRequest(_ body: @escaping @Sendable (Kind) -> Void) {
        lock.withLock { hook = body }
    }

    var requests: [Sent] { lock.withLock { sent } }

    func count(_ kind: Kind) -> Int { requests.filter { $0.kind == kind }.count }

    func requests(_ kind: Kind) -> [Sent] { requests.filter { $0.kind == kind } }

    /// The session id the n-th successful default sign-in hands out (1-based).
    static func session(_ n: Int) -> String { "stub-session-\(String(format: "%04d", n))-SECRET" }
    /// The `ssoSessionId` the n-th default sign-in hands out.
    static func ssoSession(_ n: Int) -> String { "sso-\(session(n))" }
    static func coulomb(_ n: Int) -> String { "stub-coulomb-\(String(format: "%04d", n))-SECRET" }
    static let authSession = "stub-auth-session-SECRET"
    static let dataDome = "stub-datadome-SECRET"

    var transport: CpClient.Transport {
        { [self] request in
            let kind = Self.kind(of: request)
            if lock.withLock({ hanging.contains(kind) }) {
                _ = try answer(request) // recorded as sent
                try await Task.sleep(nanoseconds: 3_600_000_000_000) // until cancelled
            }
            if let hold = lock.withLock({ holds[kind] }) {
                let reply = Result { try answer(request) } // recorded as sent, then held
                await hold.wait()
                try Task.checkCancellation()
                return try reply.get()
            }
            return try answer(request)
        }
    }

    /// Requests of `kind` are recorded as sent, then wait in `hold` until the test releases it.
    func hold(_ kind: Kind, with hold: ReplyHold) {
        lock.withLock { holds[kind] = hold }
    }

    /// Requests of `kind` never answer (until their task is cancelled).
    func hang(_ kind: Kind) {
        lock.withLock { _ = hanging.insert(kind) }
    }

    private func answer(_ request: URLRequest) throws -> (Data, HTTPURLResponse) {
        let kind = Self.kind(of: request)
        let (reply, hook) = lock.withLock { () -> (Reply, (@Sendable (Kind) -> Void)?) in
            sent.append(Sent(kind: kind, request: request))
            if var waiting = queued[kind], !waiting.isEmpty {
                let next = waiting.removeFirst()
                queued[kind] = waiting
                return (next, hook)
            }
            if let responder = responders[kind] { return (responder(request), hook) }
            return (defaults[kind] ?? defaultReply(kind), hook)
        }
        hook?(kind)
        switch reply {
        case .offline(let code):
            throw URLError(code)
        case let .http(status, body, headers):
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: headers)!
            return (Data(body.utf8), response)
        }
    }

    /// Called with the lock held.
    private func defaultReply(_ kind: Kind) -> Reply {
        guard kind == .login else { return .http(404, body: "{}") }
        logins += 1
        return Self.signInReply(logins)
    }

    /// A successful sign-in reply carrying the n-th session and the three kept cookies.
    static func signInReply(_ n: Int) -> Reply {
        .http(200, body: StubBodies.signedIn(session: session(n)), headers: [
            "Set-Cookie": "coulomb_sess=\(coulomb(n)); Max-Age=7200; Path=/, "
                + "auth-session=\(authSession); Max-Age=15552000; Path=/, "
                + "datadome=\(dataDome); Max-Age=31536000; Domain=.chargepoint.com",
        ])
    }

    /// A sign-in reply shaped like ChargePoint's real one (spike 2026-12-07, live 2026-12-10): the
    /// session is only the body's `sessionId`; the reply sets `auth-session` and `datadome` (each
    /// its own `Set-Cookie`, folded with `, `, `Expires` dates holding commas) and NO `coulomb_sess`.
    static func realSignInReply(_ n: Int) -> Reply {
        .http(200, body: StubBodies.signedIn(session: session(n)), headers: [
            "Set-Cookie": "auth-session=\(authSession); Max-Age=15552000; "
                + "Expires=Tue, 08 Jun 2027 08:02:16 GMT; Path=/; Domain=.chargepoint.com; Secure; HttpOnly, "
                + "datadome=\(dataDome); Max-Age=31536000; Expires=Fri, 10 Dec 2027 08:02:16 GMT; "
                + "Domain=.chargepoint.com; Path=/; Secure; SameSite=Lax",
        ])
    }

    static func kind(of request: URLRequest) -> Kind {
        let path = request.url?.path ?? ""
        let body = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
        if path.hasSuffix("/account/login") { return .login }
        if path.hasSuffix("/map-prod/v2") { return body.contains("user_status") ? .userStatus : .stations }
        if path.hasSuffix("/map-prod/v3/station/info") { return .stationInfo }
        if path.hasSuffix("/profile/user") { return .profile }
        if path.hasSuffix("/inlinestatus") { return .inlineStatus }
        if path.hasSuffix("/waitlist/join") { return .join }
        if path.hasSuffix("/waitlist/leave") { return .leave }
        if path.hasSuffix("/acceptV2") { return .accept }
        if path.hasSuffix("/snoozeV2") { return .snooze }
        if path.hasSuffix("/unsnoozeTheDriver") { return .unsnooze }
        if path.contains("/get_notification_detail/") { return .snoozeDetail }
        if path.contains("/driver-bff/v1/sessions/") { return .chargingDetail }
        if path.contains("/process_rehold/1/") || path.hasPrefix("/fr/1/") { return .still }
        if path.contains("/process_rehold/0/") || path.hasPrefix("/fr/0/") { return .done }
        if path.hasSuffix("/stopSession") || path.hasSuffix("/startsession") { return .startStop }
        if path.hasSuffix("/session/ack") { return .ack }
        return .other
    }
}
