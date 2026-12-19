import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore
@testable import BrainCore

// A fake ChargePoint waitlist the test moves through a whole run (join, offer, snooze, hold,
// charging, done). The stub ChargePoint answers every read from it, and the actions move it as
// ChargePoint would (a join puts the account in line, a snooze makes it PASS, an accept holds the
// charger). Every read it answers is recorded with the manual clock's time, so a test can say what
// ChargePoint showed when the brain read it.

/// One moment of the fake line.
struct LineState: Sendable, Equatable {
    enum Step: Sendable, Equatable {
        case out
        case waiting
        case offer(start: Int, deadline: Int, token: String)
        case snoozed(start: Int, deadline: Int)
        case held(start: Int, deadline: Int, token: String)
        /// Plugged in at `since` (epoch seconds), drawing `powerKw`.
        case charging(since: Int, powerKw: Double)
        case plugOut
    }

    var step: Step = .out
    /// What `inlinestatus` answers.
    var position = 0
    /// What `get_notification_detail` answers for the offer or hold.
    var snoozesLeft = 1
}

/// A session's numbers as one charging-detail read gave them.
struct LineNumbers: Sendable, Equatable {
    let powerKw: Double
    let energyKwh: Double
    let minutes: Int
}

/// One read the fake line answered.
struct LineRead: Sendable {
    let seq: Int
    let kind: StubChargePoint.Kind
    let at: Date
    let state: LineState
    let numbers: LineNumbers?
}

final class FakeLine: @unchecked Sendable {
    static let sessionId: Int64 = 987_654
    /// The offered charger as the waitlist names it, and as the session names it.
    static let offerCharger = "MG MG-29 P3"
    static let sessionCharger = "MG - 29 P3"
    /// The one short name the activity shows for it, offered, held or charging.
    static let chargerShort = "MG-29"

    private let lock = NSLock()
    private let clock: ManualClock
    private var state = LineState()
    private var kept: [LineRead] = []

    init(clock: ManualClock) { self.clock = clock }

    var now: LineState { lock.withLock { state } }
    var reads: [LineRead] { lock.withLock { kept } }
    var readCount: Int { lock.withLock { kept.count } }

    /// The line moves (the test's doing, or ChargePoint's own).
    func move(_ change: (inout LineState) -> Void) { lock.withLock { change(&state) } }

    /// Epoch seconds now, whole.
    var nowSeconds: Int { Int(clock.now().timeIntervalSince1970.rounded(.down)) }

    /// The last read of `kind` the brain made before `seq`, at or before `at`.
    func lastRead(_ kind: StubChargePoint.Kind, atOrBefore at: Date, before seq: Int) -> LineRead? {
        reads.last { $0.kind == kind && $0.at <= at && $0.seq < seq }
    }

    /// Answers the stub's reads and actions from the line.
    func install(on stub: StubChargePoint) {
        stub.respond(.userStatus) { [self] _ in .http(200, body: answer(.userStatus).body) }
        stub.respond(.inlineStatus) { [self] _ in .http(200, body: answer(.inlineStatus).body) }
        stub.respond(.snoozeDetail) { [self] _ in .http(200, body: answer(.snoozeDetail).body) }
        stub.respond(.chargingDetail) { [self] _ in .http(200, body: answer(.chargingDetail).body) }
        stub.respond(.join) { [self] _ in
            move { $0.step = .waiting }
            return .http(200, body: StubActionBodies.joinLeaveSuccess) // QA-68: the success shape
        }
        stub.respond(.snooze) { [self] request in
            let seconds = Self.snoozeSeconds(request) ?? CP_AUTO_SNOOZE_SECONDS
            let start = nowSeconds
            move {
                $0.step = .snoozed(start: start, deadline: start + seconds)
                $0.snoozesLeft = max(0, $0.snoozesLeft - 1)
            }
            return .http(200, body: StubActionBodies.acknowledged)
        }
        stub.respond(.accept) { [self] _ in
            let start = nowSeconds
            move {
                guard case .offer(_, _, let token) = $0.step else { return }
                $0.step = .held(start: start, deadline: start + FakeLine.holdSeconds, token: token)
            }
            return .http(200, body: StubActionBodies.acknowledged)
        }
    }

    /// How long ChargePoint holds an accepted charger for the plug.
    static let holdSeconds = 900

    private func answer(_ kind: StubChargePoint.Kind) -> (body: String, numbers: LineNumbers?) {
        let at = clock.now()
        return lock.withLock {
            let reply = Self.body(kind, state, at: at)
            kept.append(LineRead(seq: kept.count, kind: kind, at: at, state: state, numbers: reply.numbers))
            return reply
        }
    }

    private static func body(_ kind: StubChargePoint.Kind, _ state: LineState, at: Date)
        -> (body: String, numbers: LineNumbers?) {
        switch kind {
        case .inlineStatus: return (#"{"positionInline":\#(state.position)}"#, nil)
        case .snoozeDetail:
            let token = switch state.step {
            case .offer(_, _, let token), .held(_, _, let token): token
            default: StubActionBodies.offerToken
            }
            return (StubActionBodies.snoozeDetail(left: state.snoozesLeft, token: token), nil)
        case .chargingDetail:
            guard case let .charging(since, power) = state.step else {
                return (#"{"charging_status":{"error_message":"no session"}}"#, nil)
            }
            let seconds = max(0, Int(at.timeIntervalSince1970) - since)
            let numbers = LineNumbers(powerKw: power, energyKwh: (power * Double(seconds) / 36).rounded() / 100,
                                      minutes: seconds / 60)
            return (chargingDetail(numbers, seconds: seconds), numbers)
        default: return (userStatus(state.step), nil)
        }
    }

    static func userStatus(_ step: LineState.Step) -> String {
        switch step {
        case .out: return StubBodies.idle
        case .waiting:
            return #"{"user_status":{"waitlist":{"state":{"state":"WAITING"},"stations":\#(StubAutoBodies.stations)}}}"#
        case let .offer(start, deadline, token):
            return waitlist("ACCEPT_PENDING", start: start, deadline: deadline, token: token)
        case let .held(start, deadline, token):
            return waitlist("PENDING_PLUG_IN", start: start, deadline: deadline, token: token)
        case let .snoozed(start, deadline):
            return #"{"user_status":{"waitlist":{"state":{"state":"PASS","startTimeUTC":\#(start),"#
                + #""duration":\#(deadline - start)},"stations":\#(StubAutoBodies.stations)}}}"#
        case .charging:
            return #"{"user_status":{"charging":{"state":"in_use","sessionId":\#(sessionId)}}}"#
        case .plugOut: return BrainRunPushTests.plugOut
        }
    }

    private static func waitlist(_ phase: String, start: Int, deadline: Int, token: String) -> String {
        #"{"user_status":{"waitlist":{"state":{"state":"\#(phase)","startTimeUTC":\#(start),"#
            + #""duration":\#(deadline - start),"deviceId":16235001,"portNo":1,"token":"\#(token)"},"#
            + #""stations":\#(StubAutoBodies.stations)}}}"#
    }

    private static func chargingDetail(_ numbers: LineNumbers, seconds: Int) -> String {
        #"{"charging_status":{"session_id":\#(sessionId),"power_kw":\#(numbers.powerKw),"#
            + #""energy_kwh":\#(numbers.energyKwh),"session_time":\#(seconds * 1000),"#
            + #""stop_charge_supported":true,"enable_stop_charging":true,"miles_added":1.5,"#
            + #""vehicle_info":{"make":"Kia","model":"EV6"},"device_name":"\#(sessionCharger)"}}"#
    }

    /// The snooze length `snoozeV2` asked for (`snoozeTime=<seconds>`), when it names one.
    private static func snoozeSeconds(_ request: URLRequest) -> Int? {
        let body = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
        let field = body.split(separator: "&").first { $0.hasPrefix("snoozeTime=") }
        return field.flatMap { Int($0.dropFirst("snoozeTime=".count)) }
    }
}
