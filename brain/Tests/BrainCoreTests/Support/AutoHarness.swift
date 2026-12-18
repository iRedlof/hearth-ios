import Foundation
import HearthCore
import Testing
@testable import BrainCore

// Waitlist states for Auto and the run, with deadlines relative to the test's clock, and the
// harness that starts a run the way the owner does (Join, then Auto on).

enum StubAutoBodies {
    static let stations = #"[{"deviceId":13104611,"name":"MG MG-7 P2"},{"deviceId":16235001,"name":"MG MG-29 P3"}]"#

    /// A charger offered (`ACCEPT_PENDING`) whose deadline is `secondsLeft` after `now`.
    static func offer(now: Date, secondsLeft: Int, deviceId: Int64 = 16_235_001,
                      token: String = StubActionBodies.offerToken) -> String {
        waitlist("ACCEPT_PENDING", now: now, secondsLeft: secondsLeft, deviceId: deviceId, token: token)
    }

    /// Accepted, waiting for the plug (`PENDING_PLUG_IN`) until `secondsLeft` after `now`.
    static func held(now: Date, secondsLeft: Int, deviceId: Int64 = 16_235_001,
                     token: String = StubActionBodies.offerToken) -> String {
        waitlist("PENDING_PLUG_IN", now: now, secondsLeft: secondsLeft, deviceId: deviceId, token: token)
    }

    /// Snoozed (`PASS`) until `secondsLeft` after `now`: ChargePoint names no charger and no token.
    static func snoozed(now: Date, secondsLeft: Int) -> String {
        let start = Int(now.timeIntervalSince1970) - 60
        return #"{"user_status":{"waitlist":{"state":{"state":"PASS","startTimeUTC":\#(start),"#
            + #""duration":\#(60 + secondsLeft)},"stations":\#(stations)}}}"#
    }

    /// An offer at chargers outside the saved location.
    static func offerElsewhere(now: Date, secondsLeft: Int) -> String {
        let start = Int(now.timeIntervalSince1970) - 60
        return #"{"user_status":{"waitlist":{"state":{"state":"ACCEPT_PENDING","startTimeUTC":\#(start),"#
            + #""duration":\#(60 + secondsLeft),"deviceId":99000001,"portNo":1,"token":"T0K3N"},"#
            + #""stations":[{"deviceId":99000001,"name":"XX XX-1 P1"}]}}}"#
    }

    /// The offer `offer` makes (charger 16235001, port 1) shown without its window (no start, no
    /// duration), as ChargePoint sometimes sends it.
    static let offerWithoutWindow = #"{"user_status":{"waitlist":{"state":{"state":"ACCEPT_PENDING","#
        + #""deviceId":16235001,"portNo":1,"token":"T0K3N"},"stations":\#(stations)}}}"#

    /// In line, in a phase this build does not know (read as `UNKNOWN`).
    static let unknownPhase = #"{"user_status":{"waitlist":{"state":{"state":"SOMETHING_NEW"},"#
        + #""stations":\#(stations)}}}"#

    /// In line, `PENDING`.
    static let pending = #"{"user_status":{"waitlist":{"state":{"state":"PENDING"},"stations":\#(stations)}}}"#

    /// Charging, with no waitlist.
    static let charging = #"{"user_status":{"charging":{"state":"in_use","sessionId":987654}}}"#

    private static func waitlist(_ phase: String, now: Date, secondsLeft: Int, deviceId: Int64, token: String) -> String {
        let start = Int(now.timeIntervalSince1970) - 60
        return #"{"user_status":{"waitlist":{"state":{"state":"\#(phase)","startTimeUTC":\#(start),"#
            + #""duration":\#(60 + secondsLeft),"deviceId":\#(deviceId),"portNo":1,"token":"\#(token)"},"#
            + #""stations":\#(stations)}}}"#
    }

    /// The deadline in ms of an `offer`/`held` body built at `now`.
    static func deadlineMs(now: Date, secondsLeft: Int) -> Int64 {
        (Int64(now.timeIntervalSince1970) + Int64(secondsLeft)) * 1000
    }
}

extension RuntimeHarness {
    /// Booted and signed in, watch-only off, a location saved, every action confirming; with
    /// `run`, joined (a run) and, with `auto`, Auto on, waiting in line.
    static func auto(acceptMode: CpAcceptMode = .rightAway, run: Bool = true, auto: Bool = true,
                     keptFiles: KeptFileOps? = nil, stub: StubChargePoint = StubChargePoint(),
                     transport: CpClient.Transport? = nil, directorySync: OwnerOnlyFile.DirectorySync? = nil,
                     runCadence: RunCadence = .engineTests, clock: ManualClock? = nil,
                     admission: any SignInAdmission = OpenAdmission(),
                     sourceLocation: SourceLocation = #_sourceLocation) async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.make(stub: stub, directorySync: directorySync, keptFiles: keptFiles,
                                              admission: admission, transport: transport, clock: clock,
                                              runCadence: runCadence)
        h.stub.confirmActions()
        await h.runtime.tick()
        try await h.runtime.setWatchOnly(false)
        var settings = await h.runtime.settings
        settings.location = BrainActionsTests.location
        settings.acceptMode = acceptMode
        try await h.runtime.saveSettings(settings)
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        guard run else { return h }
        // The join's preflight sees no queue; its re-read, and every read after, the place in line.
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        let join = try await h.command(.join, sourceLocation: sourceLocation)
        #expect(join.outcome == "finished", sourceLocation: sourceLocation)
        #expect(await h.runtime.runRecord != nil, "a finished join starts a run", sourceLocation: sourceLocation)
        if auto {
            let on = try await h.command(.autoOn, sourceLocation: sourceLocation)
            #expect(on.outcome == "finished", "\(on.note)", sourceLocation: sourceLocation)
            #expect(await h.runtime.runRecord?.run.armed == true, sourceLocation: sourceLocation)
        }
        return h
    }

    /// Receives an owner command from the dashboard (the durable receive), runs it, returns its row.
    @discardableResult
    func command(_ kind: BrainCommandKind, minutes: Int? = nil,
                 sourceLocation: SourceLocation = #_sourceLocation) async throws -> RequestRow {
        let command = BrainCommand(requestId: UUID(), source: .dashboard, kind: kind, minutes: minutes)
        #expect(try await runtime.acceptCommand(command), sourceLocation: sourceLocation)
        await runtime.runCommand(command)
        return try await row(command.requestId, sourceLocation: sourceLocation)
    }

    func row(_ id: UUID, sourceLocation: SourceLocation = #_sourceLocation) async throws -> RequestRow {
        let rows = try await store.requests(filter: "all", limit: 500)
        return try #require(rows.first { $0.id == id }, sourceLocation: sourceLocation)
    }

    /// The requests Auto made, oldest first.
    func autoRows() async throws -> [RequestRow] {
        try await store.requests(filter: "all", limit: 500).filter { $0.source == "auto" }.reversed()
    }
}

/// Records when each request of the given kinds reached the stub, by the manual clock.
final class CallTimes: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [(StubChargePoint.Kind, Date)] = []

    init(_ h: RuntimeHarness) {
        let clock = h.clock
        h.stub.onRequest { [self] kind in lock.withLock { kept.append((kind, clock.now())) } }
    }

    func times(_ kind: StubChargePoint.Kind) -> [Date] { lock.withLock { kept.filter { $0.0 == kind }.map(\.1) } }
}
