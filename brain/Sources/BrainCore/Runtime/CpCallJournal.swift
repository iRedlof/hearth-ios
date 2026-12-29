import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore

/// When the gate let the current call go (`ChargePointGate.transport` marks it): the journal
/// splits a call's time into its wait for the gate and ChargePoint's answer. Thread-safe.
final class GateAdmission: @unchecked Sendable {
    @TaskLocal static var current: GateAdmission?

    private let lock = NSLock()
    private var admitted: Date?

    var at: Date? { lock.withLock { admitted } }

    func mark(_ date: Date) { lock.withLock { admitted = date } }
}

/// Logs every ChargePoint call of an account to its journal (`JournalEntry.Kind.cpCall`): the
/// host, which call (a fixed name, `CpCallKind`), its lane, how it ended, the HTTP code, its
/// time and its wait for the gate. Wraps the account's whole transport (gate and pause
/// included), so the sign-in, every read, every action and the public map are all logged.
///
/// Only the host name and a fixed call name are kept: never the path (a snooze detail's path
/// holds the offer's token), the query, a header, a cookie or the body. A portal or account call
/// also says, in fixed words, whether its reply changed the session cookie (`SessionCookieNote`).
enum CpCallJournal {
    static func wrapping(_ base: @escaping CpClient.Transport, journal: EventJournal,
                         clock: any BrainClock) -> CpClient.Transport {
        { request in
            let admission = GateAdmission()
            let lane = GateLane.current
            let started = clock.now()
            do {
                let reply = try await GateAdmission.$current.withValue(admission) { try await base(request) }
                let outcome = Self.outcome(request: request, data: reply.0, response: reply.1)
                journal.log(entry(request, lane: lane, started: started, admitted: admission.at, ended: clock.now())
                    .with {
                        $0.outcome = outcome
                        $0.http = reply.1.statusCode
                        $0.note = SessionCookieNote.text(request: request, response: reply.1)
                    })
                return reply
            } catch {
                journal.log(entry(request, lane: lane, started: started, admitted: admission.at, ended: clock.now())
                    .with {
                        $0.outcome = Self.outcome(error)
                        if case .held(let until)? = error as? GateRefusal {
                            $0.note = "gate hold until \(until.formatted(JournalTime.style))"
                        }
                    })
                throw error
            }
        }
    }

    private static func entry(_ request: URLRequest, lane: GateLane, started: Date, admitted: Date?,
                              ended: Date) -> JournalEntry {
        JournalEntry(t: started, kind: .cpCall).with {
            $0.host = request.url?.host
            $0.call = CpCallKind.name(of: request)
            $0.lane = lane.name
            if let admitted {
                $0.gateWaitMs = milliseconds(admitted.timeIntervalSince(started))
                $0.ms = milliseconds(ended.timeIntervalSince(admitted))
            } else {
                $0.ms = milliseconds(ended.timeIntervalSince(started))
            }
        }
    }

    /// ok (2xx), unauthorized (401), dataDome (a block, `GateDataDome`), redirect (3xx) or http
    /// (any other code).
    static func outcome(request: URLRequest, data: Data, response: HTTPURLResponse) -> String {
        let code = response.statusCode
        // First: a driver-host 2xx can be DataDome's challenge (QA-60), the gate's block.
        if GateDataDome.isBlock(request: request, data: data, response: response) { return "dataDome" }
        if (200..<300).contains(code) { return "ok" }
        if code == 401 { return "unauthorized" }
        if (300..<400).contains(code) { return "redirect" }
        return "http"
    }

    /// held (the gate's DataDome hold), notSent (paused, or another refusal before it left),
    /// cancelled, or unreachable (no reply).
    static func outcome(_ error: any Error) -> String {
        if error is GateRefusal { return "held" }
        if error is any CallNotSent { return "notSent" }
        if error is CancellationError { return "cancelled" }
        return "unreachable"
    }

    private static func milliseconds(_ seconds: TimeInterval) -> Int { max(0, Int((seconds * 1000).rounded())) }
}

extension GateLane {
    /// The lane's name in the journal.
    var name: String {
        switch self {
        case .offerWindow: "offerWindow"
        case .joinLeave: "joinLeave"
        case .runRead: "runRead"
        case .background: "background"
        }
    }
}

/// The fixed name of a ChargePoint call, from its path (and, for the map host's one endpoint,
/// whether the body asks for `user_status`). Never the path itself.
enum CpCallKind {
    static func name(of request: URLRequest) -> String {
        let path = request.url?.path ?? ""
        if path.hasSuffix("/account/login") { return "login" }
        if path.hasSuffix("/map-prod/v2") {
            let body = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
            return body.contains("user_status") ? "userStatus" : "stations"
        }
        if path.hasSuffix("/map-prod/v3/station/info") { return "stationInfo" }
        if path.hasSuffix("/profile/user") { return "profile" }
        if path.hasSuffix("/inlinestatus") { return "placeInLine" }
        if path.hasSuffix("/waitlist/join") { return "join" }
        if path.hasSuffix("/waitlist/leave") { return "leave" }
        if path.hasSuffix("/acceptV2") { return "accept" }
        if path.hasSuffix("/snoozeV2") { return "snooze" }
        if path.hasSuffix("/unsnoozeTheDriver") { return "unsnooze" }
        if path.contains("/get_notification_detail/") { return "snoozeDetail" }
        if path.contains("/driver-bff/v1/sessions/") { return "chargingDetail" }
        if path.contains("/process_rehold/1/") || path.hasPrefix("/fr/1/") { return "still" }
        if path.contains("/process_rehold/0/") || path.hasPrefix("/fr/0/") { return "done" }
        if path.hasSuffix("/stopSession") { return "stop" }
        if path.hasSuffix("/startsession") { return "start" }
        if path.hasSuffix("/session/ack") { return "stopAck" }
        return "other"
    }
}
