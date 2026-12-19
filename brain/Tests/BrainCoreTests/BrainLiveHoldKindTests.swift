import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// F-85: the Live Activity updates the brain pushes carry `holdKind` while the run is held
/// ("held" | "notCharging" | "unplugged"), and no such key in any other phase.
@Suite struct BrainLiveHoldKindTests {
    static func lastKind(_ h: RuntimeHarness) async throws -> (phase: String?, kind: Any?) {
        let push = try #require(await BrainLiveReadsTests.liveUpdates(h).last)
        let state = try #require(push.aps["content-state"] as? [String: Any])
        return (state["phase"] as? String, state["holdKind"])
    }

    static func held(_ phase: String, now: Date) -> String {
        #"{"user_status":{"waitlist":{"state":{"state":"\#(phase)","deviceId":16235001,"portNo":1,"#
            + #""token":"\#(StubActionBodies.encodedToken)","startTimeUTC":\#(Int64(now.timeIntervalSince1970 * 1000)),"#
            + #""duration":1800},"stations":\#(StubAutoBodies.stations)}}}"#
    }

    @Test(arguments: [("PENDING_PLUG_IN", "held"), ("CHARGING_FAULT", "notCharging"), ("DIB_PLUG_OUT", "unplugged")])
    func aHeldRunPushesWhichHoldItIs(_ phase: String, _ kind: String) async throws {
        let h = try await BrainRunPushTests.phoneRun()
        defer { h.cleanup() }
        await h.runFor(31)
        let inLine = try await Self.lastKind(h)
        #expect(inLine.phase == "in_line" && inLine.kind == nil, "in line: no holdKind key")
        let body = phase == "PENDING_PLUG_IN" ? StubAutoBodies.held(now: h.clock.now(), secondsLeft: 1800)
            : Self.held(phase, now: h.clock.now())
        h.stub.setDefault(.userStatus, .http(200, body: body))
        await h.runFor(31)
        let pushed = try await Self.lastKind(h)
        #expect(pushed.phase == "held")
        #expect(pushed.kind as? String == kind)
    }
}
