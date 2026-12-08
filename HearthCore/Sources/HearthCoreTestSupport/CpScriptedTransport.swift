import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore

// Scripted ChargePoint transport shared by the session, accept and availability tests in both
// HearthCoreTests and HearthKitTests. Public HearthCore API only, so this target needs no
// testability build.

// MARK: - Fixtures

public final class CpAlertLog: @unchecked Sendable {
    private let lock = NSLock()
    private var alerts: [CpAlert] = []
    public init() {}
    public func add(_ alert: CpAlert) { lock.withLock { alerts.append(alert) } }
    public var all: [CpAlert] { lock.withLock { alerts } }
}

public enum CpScriptedFailure: Sendable { case status(Int), offline }

/// Answers each ChargePoint request by kind, records what was sent, and never reaches a network.
public final class CpScriptedTransport: CpOwnedTransport, @unchecked Sendable {
    public static let idle = "{\"user_status\":{}}"
    public static let waiting = "{\"user_status\":{\"waitlist\":{\"state\":{\"state\":\"WAITING\"},\"stations\":[{\"deviceId\":1},{\"deviceId\":2}]}}}"
    /// Offered at 199 990 s for 20 minutes: open at the tests' 200 000 s.
    public static let offer = "{\"user_status\":{\"waitlist\":{\"state\":{\"state\":\"ACCEPT_PENDING\",\"token\":\"offer\",\"deviceId\":1,\"portNo\":1,\"startTimeUTC\":199990,\"duration\":1200},\"stations\":[{\"deviceId\":1},{\"deviceId\":2}]}}}"
    public static let held = "{\"user_status\":{\"waitlist\":{\"state\":{\"state\":\"PENDING_PLUG_IN\",\"token\":\"offer\",\"deviceId\":1,\"portNo\":1,\"startTimeUTC\":199990,\"duration\":1200},\"stations\":[{\"deviceId\":1},{\"deviceId\":2}]}}}"

    private let lock = NSLock()
    private var status = idle
    private var failing: [String: CpScriptedFailure] = [:]
    private var rolled: [String: String] = [:]
    private var log: [String] = []
    private var snoozes: Int?
    private var afterAccept: String?
    private var stations: String?
    private var cookieless: [String] = []

    public init() {}

    public var statusBody: String { get { lock.withLock { status } } set { lock.withLock { status = newValue } } }
    public var failures: [String: CpScriptedFailure] { get { lock.withLock { failing } } set { lock.withLock { failing = newValue } } }
    public var cookies: [String: String] { get { lock.withLock { rolled } } set { lock.withLock { rolled = newValue } } }
    public var sent: [String] { lock.withLock { log } }
    public var allowance: Int? { get { lock.withLock { snoozes } } set { lock.withLock { snoozes = newValue } } }
    /// What the status read answers once an Accept has been sent.
    public var statusAfterAccept: String? { get { lock.withLock { afterAccept } } set { lock.withLock { afterAccept = newValue } } }
    /// What a stations read answers (the map reply). Nil: "{}".
    public var stationsBody: String? { get { lock.withLock { stations } } set { lock.withLock { stations = newValue } } }
    /// The kinds of the requests sent with no session at all (no cookie, no session token).
    public var sentWithoutSession: [String] { lock.withLock { cookieless } }

    public static func kind(_ request: URLRequest) -> String {
        let path = request.url?.path ?? ""
        if path.hasSuffix("/inlinestatus") { return "inline" }
        if path.hasSuffix("/waitlist/join") { return "join" }
        if path.hasSuffix("/waitlist/leave") { return "leave" }
        if path.hasSuffix("/acceptV2") { return "accept" }
        if path.hasSuffix("/snoozeV2") { return "snooze" }
        if path.contains("/get_notification_detail/") { return "allowance" }
        if path.hasSuffix("/mobileapi/v5") { return "renew" }
        if path.hasSuffix("/profile/user") { return "profile" }
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        return body?["user_status"] != nil ? "status" : "stations"
    }

    public func prepare(_ request: URLRequest) throws -> any CpPreparedRequest {
        let kind = Self.kind(request)
        guard let url = request.url else { throw URLError(.badURL) }
        let anonymous = request.value(forHTTPHeaderField: "Cookie") == nil
            && request.value(forHTTPHeaderField: "cp-session-token") == nil
        return CpScriptedPrepared(url: url, body: body(kind), failure: failures[kind], cookie: cookies[kind]) { [self] in
            lock.withLock {
                log.append(kind)
                if anonymous { cookieless.append(kind) }
                if kind == "accept", let afterAccept { status = afterAccept }
            }
        }
    }

    private func body(_ kind: String) -> String {
        switch kind {
        case "status": return statusBody
        case "inline": return "{\"positionInline\":1}"
        case "allowance": return allowance.map { "{\"response\":{\"remainingSnoozeCount\":\($0)}}" } ?? "{}"
        case "accept", "snooze": return "{\"result\":true,\"response\":{\"success\":true}}"
        case "stations": return stationsBody ?? "{}"
        default: return "{}"
        }
    }
}

private struct CpScriptedPrepared: CpPreparedRequest {
    let url: URL
    let body: String
    let failure: CpScriptedFailure?
    let cookie: String?
    let onStart: @Sendable () -> Void
    func start() { onStart() }
    func cancel() {}
    func response() async throws -> (Data, HTTPURLResponse) {
        var code = 200
        switch failure {
        case .offline: throw URLError(.notConnectedToInternet)
        case .status(let value): code = value
        case nil: break
        }
        let headers = cookie.map { ["Set-Cookie": "coulomb_sess=\($0); Max-Age=7200; Path=/"] }
        guard let response = HTTPURLResponse(url: url, statusCode: code, httpVersion: nil, headerFields: headers) else {
            throw URLError(.badServerResponse)
        }
        return (Data(body.utf8), response)
    }
}
