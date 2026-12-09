import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// The phone view's side reads (snoozes left on the portal host, the session's numbers on the
/// driver host, the public plug counts) and the snapshot's `target`.
@Suite struct BrainPhoneReadsTests {
    typealias S = PhoneStub

    static func refusals(_ h: RuntimeHarness, _ what: String) throws -> Int64 {
        try h.count("SELECT COUNT(*) FROM events WHERE kind = 'error' AND payload LIKE '%\(what): refused the session%'")
    }

    // MARK: - A side read refused (401)

    /// A driver-host 401 is recorded once, then that read is skipped while the session lasts. It
    /// never lapses the session and never signs in; the next adopted sign-in reads it again.
    @Test func aRefusedChargingReadIsSkippedUntilTheNextSignIn() async throws {
        let phase = try S.phase("charging")
        let stub = S.stub(phase)
        stub.setDefault(.chargingDetail, .http(401, body: "{}"))
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }
        await h.runtime.tick()
        h.clock.advance(ReadPolicy.mapEvery)
        await h.runtime.tick()
        #expect(stub.count(.chargingDetail) == 1)
        #expect(stub.count(.login) == 1, "a side-read 401 adds no sign-in")
        #expect(try Self.refusals(h, "driver host · charging detail") == 1)
        #expect(try h.count("SELECT COUNT(*) FROM events WHERE kind = 'logout'") == 0, "and is no lapse")
        let view = try #require(await h.runtime.snapshot().phone)
        #expect(view.display.bigAnswer == "—", "no numbers without the detail")

        // The map host refuses the session: the brain signs in again, and reads the detail again.
        stub.script(.userStatus, [.http(401, body: "{}")])
        stub.setDefault(.chargingDetail, .http(200, body: S.chargingDetail))
        h.clock.advance(ReadPolicy.mapEvery)
        await h.runtime.tick()
        #expect(stub.count(.login) == 2)
        #expect(stub.count(.chargingDetail) == 2)
        #expect(try #require(await h.runtime.snapshot().phone).display.bigAnswer == "4.5")
    }

    @Test func aRefusedSnoozesLeftReadIsSkippedUntilTheNextSignIn() async throws {
        let phase = try S.phase("accept-pending")
        let stub = S.stub(phase)
        stub.setDefault(.snoozeDetail, .http(401, body: "{}"))
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }
        await h.runtime.tick()
        h.clock.advance(ReadPolicy.mapEvery)
        await h.runtime.tick()
        h.clock.advance(ReadPolicy.mapEvery)
        await h.runtime.tick()
        #expect(stub.count(.snoozeDetail) == 1)
        #expect(stub.count(.login) == 1)
        #expect(try Self.refusals(h, "portal host · snooze detail") == 1)
        #expect(h.logs.lines.filter { $0.contains("snooze detail skipped until the next sign-in") }.count == 1,
                "the skip is logged once per session")
        #expect(try #require(await h.runtime.snapshot().phone).state.snoozesLeft == nil)
    }

    // MARK: - During a run

    /// A run reads the map every few seconds; the phone's side reads stay at their own pace:
    /// the snoozes left once per offer, the place in line as Auto reads it (its last reply kept).
    @Test func fastRunReadsDoNotMultiplyTheSideReads() async throws {
        let waiting = try S.phase("waiting-3")
        let stub = S.stub(waiting)
        let h = try await S.prepare(waiting, stub: stub)
        defer { h.cleanup() }
        await h.runFor(4 * 60)
        #expect(stub.count(.userStatus) > 6, "the run's fast reads")
        #expect(stub.count(.inlineStatus) < stub.count(.userStatus))
        #expect(stub.count(.stations) <= 2, "the search and one plug-count read in five minutes")
        let view = try #require(await h.runtime.snapshot().phone)
        #expect(view.display.bigAnswer == "#3", "the kept place in line, not \"In line\"")

        let offer = try S.phase("accept-pending")
        let offerStub = S.stub(offer)
        let o = try await S.prepare(offer, stub: offerStub)
        defer { o.cleanup() }
        await o.runFor(4 * 60)
        #expect(offerStub.count(.userStatus) > 6)
        // Once before the run, once in it (a run starts Auto's per-offer cache afresh), never per read.
        #expect(offerStub.count(.snoozeDetail) == 2, "once for this offer in the run")
        let held = try #require(await o.runtime.snapshot().phone)
        #expect(held.state.snoozesLeft == 1)
        #expect(held.display.keys.map(\.command) == ["accept", "snooze"])
    }

    /// Auto's park notes on the run ("acted", "in flight") are not failures on the phone: the
    /// view is the same as with no note, and not stale.
    @Test func autoParkNotesAreNeutralOnThePhone() async throws {
        let phase = try S.phase("accept-pending")
        let deadline = Int64(S.start + 1200) * 1000
        var views: [CpSnapshot] = []
        for reason in ["", AutoNotes.acted, AutoNotes.inFlight] {
            let plain = CpRun(armed: true, startedAt: 1)
            let run = reason.isEmpty ? plain : cpRecordAutoFailure(plain, "ACCEPT_PENDING", deadline, reason)
            let h = try await S.prepare(phase, stub: S.stub(phase), record: run)
            defer { h.cleanup() }
            let view = try #require(await h.runtime.snapshot().phone)
            #expect(view.display.stale == false, "\(reason)")
            #expect(!(view.display.statusLine ?? "").contains("Auto"), "\(reason)")
            views.append(view.display)
        }
        #expect(views.allSatisfy { $0 == views[0] })
    }

    // MARK: - A side read that fails

    /// A failed charging-detail read waits the full map period before it is tried again, however
    /// fast the run reads the map (it is never retried every 30 s or 5 s).
    @Test func aFailedChargingReadWaitsAMapPeriod() async throws {
        let phase = try S.phase("charging")
        let stub = S.stub(phase)
        stub.setDefault(.chargingDetail, .http(403, body: "{}"))
        let h = try await S.prepare(phase, stub: stub) // reads at t0 and t0 + 5 min
        defer { h.cleanup() }
        #expect(stub.count(.chargingDetail) == 2)
        await h.runFor(4 * 60)
        #expect(stub.count(.userStatus) > 6, "the run's fast reads")
        #expect(stub.count(.chargingDetail) == 2, "no retry within the map period")
        await h.runFor(90)
        #expect(stub.count(.chargingDetail) == 3)
        // Blocked by DataDome: a longer back-off (ReadPolicy.mapBackoff).
        stub.setDefault(.chargingDetail, .http(403, body: StubBodies.dataDomeBlock))
        await h.runFor(5 * 60)
        #expect(stub.count(.chargingDetail) == 4)
        await h.runFor(5 * 60)
        #expect(stub.count(.chargingDetail) == 4, "backing off after the block")
    }

    @Test func aFailedPlugCountReadWaitsAMapPeriodAndABlockLonger() async throws {
        let phase = try S.phase("waiting-3")
        let stub = S.stub(phase)
        stub.script(.stations, [.http(200, body: LocationTests.nearby)]) // the search
        stub.setDefault(.stations, .http(403, body: "{}"))
        let h = try await S.prepare(phase, stub: stub) // the plug counts at t0 + 5 min fail
        defer { h.cleanup() }
        #expect(stub.count(.stations) == 2)
        await h.runFor(4 * 60)
        #expect(stub.count(.userStatus) > 6, "the run's fast reads")
        #expect(stub.count(.stations) == 2, "no retry within the map period")
        stub.setDefault(.stations, .http(403, body: StubBodies.dataDomeBlock))
        await h.runFor(90)
        #expect(stub.count(.stations) == 3, "tried again after the map period, and blocked")
        await h.runFor(8 * 60)
        #expect(stub.count(.stations) == 3, "backing off after the block")
    }

    // MARK: - Plug counts

    /// Idle (signed in, a saved site, no run), the brain never polls the plug counts: they are
    /// read only when asked (`checkPlugs`).
    @Test func idleReadsNoPlugCountsByItself() async throws {
        let phase = try S.phase("not-queued")
        let stub = S.stub(phase)
        let h = try await S.prepare(phase, stub: stub, run: false)
        defer { h.cleanup() }
        await h.runFor(30 * 60)
        #expect(stub.count(.stations) == 1, "the search only")
        let phone = try #require(await h.runtime.snapshot().phone)
        #expect(phone.state.now == nil)
        #expect(phone.display.bigAnswer == "—")
    }

    // MARK: - Target

    static func target(_ served: PhoneStub.Served) throws -> [String: Any] {
        let object = try #require(try JSONSerialization.jsonObject(with: Data(served.json.utf8)) as? [String: Any])
        return try #require(object["target"] as? [String: Any])
    }

    /// The snapshot's `target` names the entry the preflight reads, and the command validator takes it.
    @Test(arguments: ["accept-pending", "pending-plug-in", "pass", "charging-fault", "waiting-3"])
    func theTargetRoundTripsThroughTheCommandValidator(_ name: String) async throws {
        let phase = try S.phase(name)
        let raw = try Self.target(try await S.serve(phase))
        #expect(Set(raw.keys) == ["phase", "stationIds", "deviceId", "port", "startMs", "sessionId"])
        #expect(raw["sessionId"] is NSNull, "no session while in line")
        let (target, problem) = APIInput.commandTarget(raw, kind: .accept)
        #expect(problem == nil)
        let parsed = try #require(target)
        let preflight = try cpOwnedObservation(statusJson: phase.status)
        #expect(parsed.matches(preflight.identity))
        #expect(parsed.phase == preflight.identity.phase)
        #expect(parsed.stationIds == [101, 102])
        let offered = name != "waiting-3" && name != "pass"
        #expect(parsed.deviceId == (offered ? .value(102) : .absent))
        #expect(parsed.port == (offered ? .value(1) : .absent))
        let windowed = name != "waiting-3"
        #expect(parsed.startMs == (windowed ? .value(Int64(S.start) * 1000) : .absent))
        if !offered { #expect(raw["deviceId"] is NSNull && raw["port"] is NSNull) }
    }

    /// A target whose offer named no charger does not match a read that names one (the iPhone's
    /// `sameTargetKey`), and a different port or offer start does not match either.
    @Test func aTargetMatchesOnlyTheSameOffer() throws {
        let offer = try cpOwnedObservation(statusJson: S.held("ACCEPT_PENDING")).identity
        let none: [String: Any] = ["phase": "ACCEPT_PENDING", "stationIds": [101, 102], "deviceId": NSNull()]
        let noCharger = try #require(APIInput.commandTarget(none, kind: .accept).value)
        #expect(noCharger.deviceId == .absent)
        #expect(!noCharger.matches(offer), "null deviceId means no charger, not unchecked")
        let unchecked = try #require(APIInput.commandTarget(["phase": "ACCEPT_PENDING", "stationIds": [101, 102]],
                                                            kind: .accept).value)
        #expect(unchecked.matches(offer), "a left-out deviceId (an older client) is not checked")
        let same: [String: Any] = ["phase": "ACCEPT_PENDING", "stationIds": [101, 102], "deviceId": 102,
                                   "port": 1, "startMs": S.start * 1000]
        #expect(try #require(APIInput.commandTarget(same, kind: .accept).value).matches(offer))
        for (key, value) in [("port", 2 as Any), ("startMs", (S.start + 60) * 1000), ("port", NSNull()),
                             ("startMs", NSNull()), ("deviceId", 101)] {
            var changed = same
            changed[key] = value
            let target = try #require(APIInput.commandTarget(changed, kind: .accept).value, "\(key)")
            #expect(!target.matches(offer), "\(key) = \(value)")
        }
        let otherCharger = try cpOwnedObservation(statusJson: S.held("ACCEPT_PENDING", device: 101)).identity
        #expect(!(try #require(APIInput.commandTarget(same, kind: .accept).value)).matches(otherCharger))
    }

    @Test func nothingActionableHasNoTarget() async throws {
        let served = try await S.serve(try S.phase("not-queued"))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(served.json.utf8)) as? [String: Any])
        #expect(object["target"] is NSNull)
        let charging = try await S.serve(try S.phase("charging"))
        let chargingObject = try #require(try JSONSerialization.jsonObject(with: Data(charging.json.utf8))
            as? [String: Any])
        let session = try #require(chargingObject["target"] as? [String: Any], "a stoppable session is actionable (stop)")
        #expect((session["sessionId"] as? NSNumber)?.int64Value == PhoneStub.sessionId)
    }

    @Test func aTargetMustNameAChargerPart() {
        let refused: [[String: Any]] = [
            ["phase": "ACCEPT_PENDING"],
            ["phase": "ACCEPT_PENDING", "stationIds": NSNull()],
            ["phase": "ACCEPT_PENDING", "stationIds": NSNull(), "port": 1],
            ["phase": "ACCEPT_PENDING", "deviceId": 1, "port": 0],
            ["phase": "ACCEPT_PENDING", "deviceId": 1, "startMs": "1"],
            ["phase": "ACCEPT_PENDING", "deviceId": 1, "startMs": -5],
        ]
        for raw in refused { #expect(APIInput.commandTarget(raw, kind: .accept).problem == APIInput.targetRule, "\(raw)") }
        let noCharger: [String: Any] = ["phase": "WAITING", "stationIds": NSNull(), "deviceId": NSNull()]
        #expect(APIInput.commandTarget(noCharger, kind: .accept).value
            == CommandTarget(phase: "WAITING", deviceId: .absent))
    }

    @Test func aTargetTooWideForACommandLeavesTheStationsUnchecked() throws {
        let ids = (1...51).map { #"{"deviceId":\#($0),"name":"MG MG\#($0) P1"}"# }.joined(separator: ",")
        let wide = #"{"user_status":{"waitlist":{"state":{"state":"ACCEPT_PENDING","startTimeUTC":\#(S.start),"#
            + #""duration":1200,"deviceId":7,"portNo":1},"stations":[\#(ids)]}}}"#
        let reading = try BrainPhone.reading(statusJson: wide, replies: .init(), location: nil, at: t0)
        #expect(BrainPhone.target(reading) == CommandTarget(phase: "ACCEPT_PENDING", deviceId: .value(7), port: .value(1),
                                                            startMs: .value(Int64(S.start) * 1000), sessionId: .absent))
        let waiting = #"{"user_status":{"waitlist":{"state":{"state":"WAITING"},"stations":[\#(ids)]}}}"#
        let line = try BrainPhone.reading(statusJson: waiting, replies: .init(), location: nil, at: t0)
        #expect(BrainPhone.target(line) == CommandTarget(phase: "WAITING", deviceId: .absent, port: .absent,
                                                         startMs: .absent, sessionId: .absent))
    }
}
