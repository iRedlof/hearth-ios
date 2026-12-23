import Foundation
import HearthCore
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

/// PR #174's review round (0.3.9): a restart never forgets the shared chargers, a Full-speed snooze
/// that did not land never costs the place, charging alerts are told once across a restart, no
/// 1 Hz loop after a session, and a measurement stays with the account that made it.
@Suite struct AvoidSharedFixTests {
    typealias A = AvoidSharedTests
    typealias P = PowerTrackTests

    static func driveNow(_ h: RuntimeHarness) -> Bool { h.logs.lines.contains { $0.contains("Drive now") } }

    // MARK: - 1. After a restart

    @Test func aRestartMidOfferNeverAcceptsAnAutoExcludedOffer() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        try await A.set(h) { $0.avoidShared = true }
        StationInfoTests.answer(h.stub, shared: [A.shared])
        await h.runFor(65)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600,
                                                                             deviceId: A.shared)))
        let again = try await h.restarted()
        await again.runFor(90)
        #expect(h.stub.count(.accept) == 0)
        #expect(A.alerts(again).contains { $0.contains("(excluded): not accepted") }, "\(A.alerts(again))")
        #expect(h.stub.count(.stationInfo) == 2, "the saved cache, no new read")
    }

    @Test func aJoinRightAfterARestartSendsTheSubset() async throws {
        let h = try await ExcludedChargersTests.acting(excluded: [])
        defer { h.cleanup() }
        try await A.set(h) { $0.avoidShared = true }
        StationInfoTests.answer(h.stub, shared: [A.shared])
        await h.runFor(65)
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        let again = try await h.restarted()
        await again.runtime.tick()
        #expect(try await again.command(.join).outcome == "finished")
        let sent = try #require(h.stub.requests(.join).last?.request.httpBody)
        let body = try #require(try JSONSerialization.jsonObject(with: sent) as? [String: Any])
        #expect(body["deviceIds"] as? [Int] == [Int(A.plain)])
    }

    // MARK: - 2. A Full-speed snooze that did not land

    static func fullSpeedOffer(snooze: StubChargePoint.Reply? = nil, preflight: String? = nil) async throws
        -> RuntimeHarness {
        let h = try await RuntimeHarness.auto()
        try await A.fullSpeed(h)
        await A.readShared(h)
        h.stub.setDefault(.snoozeDetail, .http(200, body: A.detail(left: 1)))
        if let preflight {
            // The phone view's read shows 1 left; the snooze's own re-read shows `preflight`.
            h.stub.script(.snoozeDetail, [.http(200, body: A.detail(left: 1))])
            h.stub.setDefault(.snoozeDetail, .http(200, body: preflight))
        }
        if let snooze { h.stub.setDefault(.snooze, snooze) }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900,
                                                                             deviceId: A.shared)))
        await h.runFor(31)
        return h
    }

    /// QA-104 (0.3.42): a re-read that leaves the count out (unknown) no longer refuses the snooze
    /// (only an explicit 0 does), so it is sent; refused by ChargePoint, the offer is accepted at
    /// once, as any declined snooze ("unknown, declined"). Until 0.3.41 the re-read refused it.
    @Test(arguments: ["none left", "unknown, declined", "declined"])
    func aSnoozeThatDidNotLandIsAcceptedAtOnce(_ branch: String) async throws {
        let declined = StubChargePoint.Reply.http(200, body: StubActionBodies.declined)
        let h: RuntimeHarness = switch branch {
        case "none left": try await Self.fullSpeedOffer(preflight: A.detail(left: 0))
        case "unknown, declined":
            try await Self.fullSpeedOffer(snooze: declined, preflight: StubActionBodies.unknownOfferDetail)
        default: try await Self.fullSpeedOffer(snooze: declined)
        }
        defer { h.cleanup() }
        let sent = branch != "none left"
        #expect(h.stub.count(.accept) == 1, "\(branch): accepted at once")
        #expect(h.stub.count(.snooze) == (sent ? 1 : 0), "\(branch)")
        // Ruling F-39: "no snoozes left" only when the count really is 0 or unknown; a snooze
        // ChargePoint refused is "couldn't snooze".
        let note = sent ? "Accepted at about 3.3 kW: couldn't snooze"
            : "Accepted at about 3.3 kW: no snoozes left"
        #expect(A.alerts(h).contains { $0.contains(note) }, "\(A.alerts(h))")
        #expect(!Self.driveNow(h), "never Drive now for an offer not accepted")
        // Never another snooze try for the offer, whatever follows.
        h.stub.setDefault(.accept, .http(200, body: StubActionBodies.declined))
        await h.runFor(120)
        #expect(h.stub.count(.snooze) <= 1)
        #expect(!Self.driveNow(h))
    }

    /// QA-104 (0.3.42): Full speed decided the snooze on ChargePoint's count (1); its own re-read
    /// leaving the count out is not a 0, so the snooze goes, and ChargePoint's confirmation holds:
    /// snoozed, not accepted.
    @Test func aFullSpeedSnoozeWhoseReReadLeavesOutTheCountIsSent() async throws {
        let h = try await Self.fullSpeedOffer(preflight: StubActionBodies.unknownOfferDetail)
        defer { h.cleanup() }
        #expect(h.stub.count(.snooze) == 1)
        #expect(h.stub.count(.accept) == 0)
        #expect(A.alerts(h).contains { $0.contains("Snoozed: other port in use") }, "\(A.alerts(h))")
        #expect(!Self.driveNow(h))
    }

    @Test func anAcceptThatAlsoFailsNeverLoopsBackToSnooze() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        try await A.fullSpeed(h)
        await A.readShared(h)
        h.stub.setDefault(.snoozeDetail, .http(200, body: A.detail(left: 1)))
        h.stub.setDefault(.snooze, .http(200, body: StubActionBodies.declined))
        h.stub.setDefault(.accept, .http(200, body: StubActionBodies.declined))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900,
                                                                             deviceId: A.shared)))
        await h.runFor(300)
        #expect(h.stub.count(.snooze) == 1)
        #expect(h.stub.count(.accept) == 1, "the one fallback, never retried after ChargePoint refused it")
        #expect(!Self.driveNow(h))
    }

    // MARK: - 3. Charging alerts across a restart

    @Test func aRestartDoesNotTellTheSlowdownAgain() async throws {
        let h = try await P.charging(shared: [A.shared])
        defer { h.cleanup() }
        h.stub.setDefault(.chargingDetail, .http(200, body: P.chargingDetail(
            now: h.clock.now(), elapsed: 1800, kw: 3.3, points: P.series(dropAt: 900, until: 1740))))
        await h.runFor(31)
        #expect(h.logs.lines.filter { $0.contains("Charging alert: Charging slowed") }.count == 1)
        let again = try await h.restarted()
        await again.runFor(400)
        #expect(!again.logs.lines.contains { $0.contains("Charging alert") }, "\(again.logs.lines.suffix(5))")
        let view = try #require(await again.runtime.phoneView(at: again.clock.now()))
        #expect(view.chargingPower?.slowed == true, "still drawn slowed")
    }

    @Test func aRestartDoesNotTellTheMoveByAgain() async throws {
        let h = try await P.charging(shared: [])
        defer { h.cleanup() }
        h.stub.setDefault(.chargingDetail, .http(200, body: P.chargingDetail(
            now: h.clock.now(), elapsed: 600, kw: 6.6, points: P.series(dropAt: 4000, until: 540))))
        await h.runFor(31)
        let moveBy = try #require(await h.runtime.phoneView(at: h.clock.now())?.chargingPower?.moveBy)
        h.clock.set(moveBy - 15 * 60 + 1)
        await h.runFor(2)
        #expect(h.logs.lines.filter { $0.contains("Charging alert: Move your car by") }.count == 1)
        let again = try await h.restarted()
        await again.runFor(120)
        #expect(!again.logs.lines.contains { $0.contains("Move your car by") })
        #expect(try #require(await again.runtime.phoneView(at: again.clock.now())?.chargingPower?.moveBy) == moveBy,
                "the move-by survives the restart")
    }

    // MARK: - 4. After the session

    @Test func anUnplugBeforeTheMoveByAlertLeavesNoPastWake() async throws {
        let h = try await P.charging(shared: [])
        defer { h.cleanup() }
        h.stub.setDefault(.chargingDetail, .http(200, body: P.chargingDetail(
            now: h.clock.now(), elapsed: 600, kw: 6.6, points: P.series(dropAt: 4000, until: 540))))
        await h.runFor(31)
        let moveBy = try #require(await h.runtime.phoneView(at: h.clock.now())?.chargingPower?.moveBy)
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(400)
        #expect(await h.runtime.power.sessionId == nil, "the session's power is reset")
        #expect(await h.runtime.auto.offerDetail == nil, "the old offer is forgotten with the run")
        h.clock.set(moveBy - 10 * 60)
        let wake = await h.runtime.tick()
        #expect(wake.timeIntervalSince(h.clock.now()) > 1, "no 1 s stepping")
        let next = await h.runtime.tick()
        #expect(next > h.clock.now())
        #expect(!h.logs.lines.contains { $0.contains("Charging alert: Move your car by") }, "no move-by alert")
        // The session's end is told once instead (QA-07).
        #expect(h.logs.lines.filter { $0.contains("Charging alert: Charging done") }.count == 1)
    }

    // MARK: - 5. A measurement stays with its account

    static let sharedMap = ExcludedChargersTests.portsMap

    @Test func anotherAccountNeverSeesThisAccountsMeasurement() async throws {
        let book = StationInfoBook()
        let mine = StubChargePoint()
        mine.setDefault(.stations, .http(200, body: Self.sharedMap))
        StationInfoTests.answer(mine, shared: [102])
        let a = try await APIHarness.make(stub: mine, stationInfo: book)
        defer { a.cleanup() }
        // Account A's own session measured charger 101 (its file, read at boot).
        let kept = MeasuredChargers(byCharger: ["101": MeasuredShared(at: t0 - 3600, kw: 3.3)])
        _ = try OwnerOnlyFile.write(try JSONEncoder().encode(kept), to: a.runtime.file("measured-chargers.json"))
        let theirs = StubChargePoint()
        theirs.setDefault(.stations, .http(200, body: Self.sharedMap))
        let b = try await APIHarness.make(stub: theirs, stationInfo: book)
        defer { b.cleanup() }

        let aView = try await Self.stations(a, read: true)
        let bView = try await Self.stations(b, read: false)

        #expect(Self.source(aView, 101) == "measured")
        #expect(Self.source(bView, 101) == nil, "A's measurement is A's alone")
        #expect(Self.source(aView, 102) == "flag")
        #expect(Self.source(bView, 102) == "flag", "ChargePoint's flag is shared")
        #expect(theirs.count(.stationInfo) == 0, "B read nothing itself")
        #expect(await b.runtime.runtime.sharedPower(101) == nil)
    }

    /// Saves the location, checks the plugs (the map read), reads the stations list (with `read`,
    /// running the loop so the station details are read), and returns it.
    static func stations(_ h: APIHarness, read: Bool) async throws -> [[String: Any]] {
        await h.runtime.runtime.tick()
        let check = BrainCommand(requestId: UUID(), source: .dashboard, kind: .checkPlugs)
        let text: String = try await h.test { client in
            let id = try #require(try await LocationTests.discover(client).first).id
            try await LocationTests.put(client, ["location": ["id": id]]) { #expect($0.status == .ok) }
            #expect(try await h.runtime.runtime.acceptCommand(check))
            await h.runtime.runtime.runPlugCheck(check)
            if read {
                _ = await h.runtime.runtime.locationStations(wantedBy: .phone)
                await h.runtime.runFor(65)
            }
            return try await client.execute(uri: "/v1/location/stations", method: .get,
                                            headers: authorized()) { response in response.text }
        }
        let object = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
        return try #require(object?["stations"] as? [[String: Any]])
    }

    static func source(_ stations: [[String: Any]], _ id: Int) -> String? {
        (stations.first { $0["deviceId"] as? Int == id }?["shared"] as? [String: Any])?["source"] as? String
    }

    // MARK: - Measurement rules (ruling F-38, 90 days)

    @Test func anUnknownOtherPortIsNotMeasured() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        await A.readShared(h, shared: [])
        h.stub.setDefault(.snoozeDetail, .http(200, body: StubActionBodies.snoozeDetail(left: 1)))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.charging))
        h.stub.setDefault(.chargingDetail, .http(200, body: P.chargingDetail(
            now: h.clock.now(), elapsed: 1500, kw: 3.3, points: P.series(high: 3.3, dropAt: 0, until: 1440))))
        await h.runFor(31)
        #expect(await h.runtime.sharedPower(A.shared) == nil, "the other port was not known in use")
    }

    @Test func aMeasurementLapsesAfter90Days() async throws {
        let h = try await P.charging(shared: [])
        defer { h.cleanup() }
        h.stub.setDefault(.chargingDetail, .http(200, body: P.chargingDetail(
            now: h.clock.now(), elapsed: 1500, kw: 3.3, points: P.series(high: 3.3, dropAt: 0, until: 1440))))
        await h.runFor(31)
        let at = try #require(await h.runtime.sharedPower(A.shared)?.measuredAt)
        #expect(await h.runtime.measurement(A.shared, at: at + 89 * 86400) != nil)
        #expect(await h.runtime.measurement(A.shared, at: at + 90 * 86400) == nil)
    }

    // MARK: - Last round: M1, L1, L2

    /// M1: the snooze's re-read failed (a network blip): nothing is accepted; the snooze is tried
    /// again at the next reading, Full speed still in force.
    @Test func aBlipOnTheReReadRetriesTheSnoozeQuietly() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        try await A.fullSpeed(h)
        await A.readShared(h)
        h.stub.script(.snoozeDetail, [.http(200, body: A.detail(left: 1)), .offline(.timedOut)])
        h.stub.setDefault(.snoozeDetail, .http(200, body: A.detail(left: 1)))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900,
                                                                             deviceId: A.shared)))
        await h.runFor(90)
        #expect(h.stub.count(.accept) == 0, "a blip is no reason to accept at half speed")
        #expect(h.stub.count(.snooze) == 1, "the snooze, tried again at the next reading")
        #expect(A.alerts(h).contains { $0.contains("Snoozed: other port in use (about 3.3 kW)") }, "\(A.alerts(h))")
        #expect(!A.alerts(h).contains { $0.contains("Accepted at about") })
        #expect(!Self.driveNow(h))
    }

    /// M1: the gate refused the re-read (a DataDome hold): not accepted at once, nothing told;
    /// tried again quietly (and after the third try, ruling F-39, accepted as usual).
    @Test func aGateHoldIsNotAcceptedAtOnce() async throws {
        let stub = StubChargePoint()
        let held = HeldFlag()
        held.on = false
        let h = try await RuntimeHarness.auto(stub: stub, transport: { request in
            if StubChargePoint.kind(of: request) == .snoozeDetail, held.on { throw GateRefusal.held(until: t0 + 7200) }
            return try await stub.transport(request)
        })
        defer { h.cleanup() }
        try await A.fullSpeed(h)
        await A.readShared(h)
        stub.setDefault(.snoozeDetail, .http(200, body: A.detail(left: 1)))
        stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900,
                                                                           deviceId: A.shared)))
        // The phone view reads the count; then the hold begins, before the snooze's own re-read.
        stub.onRequest { kind in if kind == .snoozeDetail { held.on = true } }
        await h.runFor(31)
        #expect(stub.count(.accept) == 0, "a hold is no reason to accept at once")
        #expect(stub.count(.snooze) == 0)
        #expect(!A.alerts(h).contains { $0.contains("Accepted at about") })
        #expect(!Self.driveNow(h))
    }

    // MARK: - Ruling F-39

    /// Three snooze tries that never left: Full speed stops applying to the offer, and Auto's own
    /// accept resumes at the accept mode's time (here the last 2 minutes), with "couldn't snooze"
    /// (the count was 1). Never Drive now, never a fourth snooze try.
    @Test func afterThreeUnsentTriesTheOfferIsAcceptedInItsWindow() async throws {
        let h = try await RuntimeHarness.auto(acceptMode: .lastTwoMinutes)
        defer { h.cleanup() }
        try await A.fullSpeed(h)
        await A.readShared(h)
        // The phone view's read shows 1 left; every snooze re-read after it fails.
        h.stub.script(.snoozeDetail, [.http(200, body: A.detail(left: 1))])
        h.stub.setDefault(.snoozeDetail, .offline(.timedOut))
        let deadline = h.clock.now() + 600
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600,
                                                                             deviceId: A.shared)))
        let times = CallTimes(h)
        await h.runFor(300)
        #expect(h.stub.count(.snoozeDetail) == 1 + RunPolicy.unsentLimit, "the phone's read, then 3 tries")
        #expect(h.stub.count(.accept) == 0, "not before the accept window")
        #expect(h.logs.lines.contains { $0.contains("Full speed couldn't snooze this offer") })
        await h.runFor(400)
        #expect(h.stub.count(.snooze) == 0)
        #expect(h.stub.count(.snoozeDetail) == 1 + RunPolicy.unsentLimit, "never a fourth try")
        let accepts = times.times(.accept)
        #expect(accepts.count == 1)
        if let at = accepts.first { #expect(at >= deadline - 120 && at <= deadline, "\(at) vs \(deadline)") }
        #expect(A.alerts(h).contains { $0.contains("Accepted at about 3.3 kW: couldn't snooze") }, "\(A.alerts(h))")
        #expect(!Self.driveNow(h))
    }

    // MARK: - Rulings F-41 and F-42: the time box

    /// Every ChargePoint request from now on takes `latency` on the fake clock, and every snooze
    /// re-read after the phone view's fails. Returns when each accept answered and each snooze
    /// attempt began.
    static func slowChargePoint(_ h: RuntimeHarness, latency: TimeInterval) -> AcceptTimes {
        let clock = h.clock, details = CallCount(), times = AcceptTimes()
        h.stub.script(.snoozeDetail, [.http(200, body: A.detail(left: 1))])
        h.stub.setDefault(.snoozeDetail, .offline(.timedOut))
        h.stub.onRequest { kind in
            if kind == .snoozeDetail, details.next() > 1 { times.tryStarted(clock.now()) }
            clock.advance(latency)
            if kind == .accept { times.add(clock.now()) }
        }
        return times
    }

    static let latencies: [(CpAcceptMode, TimeInterval)] = [
        (.rightAway, 13), (.lastTwoMinutes, 13),
        (.rightAway, FullSpeedPolicy.requestTimeout), (.lastTwoMinutes, FullSpeedPolicy.requestTimeout),
    ]

    /// Every request answering in 13 s, or hanging to its time-out (30 s): the snooze episode stays
    /// inside its box and the accept answers before the deadline, in both Accept offers modes.
    @Test(arguments: latencies)
    func slowRequestsNearTheDeadlineEndInAnAcceptBeforeIt(_ mode: CpAcceptMode, _ latency: TimeInterval)
        async throws {
        let h = try await RuntimeHarness.auto(acceptMode: mode)
        defer { h.cleanup() }
        try await A.fullSpeed(h)
        await A.readShared(h)
        let deadline = h.clock.now() + 200
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 200,
                                                                             deviceId: A.shared)))
        let times = Self.slowChargePoint(h, latency: latency)
        await h.runFor(260)
        let accepts = times.all
        #expect(accepts.count == 1, "\(mode), \(latency) s")
        if let at = accepts.first {
            #expect(at < deadline, "\(mode), \(latency) s: answered \(at.timeIntervalSince(deadline)) s after the deadline")
        }
        #expect(h.stub.count(.snooze) == 0)
        for start in times.tries {
            #expect(FullSpeedPolicy.attemptFits(deadline: deadline, now: start), "\(mode): an attempt outside the box")
        }
        #expect(A.alerts(h).contains { $0.contains("Accepted at about 3.3 kW: couldn't snooze") }, "\(A.alerts(h))")
        #expect(!Self.driveNow(h))
    }

    @Test(arguments: [CpAcceptMode.rightAway, .lastTwoMinutes])
    func anOfferWithTooLittleTimeLeftIsAcceptedWithoutASnoozeTry(_ mode: CpAcceptMode) async throws {
        let h = try await RuntimeHarness.auto(acceptMode: mode)
        defer { h.cleanup() }
        try await A.fullSpeed(h)
        await A.readShared(h)
        h.stub.setDefault(.snoozeDetail, .http(200, body: A.detail(left: 1)))
        let tooShort = Int(FullSpeedPolicy.acceptWorst + FullSpeedPolicy.snoozeAttemptWorst) - 10
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(
            now: h.clock.now(), secondsLeft: tooShort, deviceId: A.shared)))
        await h.runFor(31)
        #expect(h.stub.count(.accept) == 1, "\(mode)")
        #expect(h.stub.count(.snooze) == 0)
        #expect(h.stub.count(.snoozeDetail) == 1, "the phone view's read only: no snooze attempt")
        #expect(A.alerts(h).contains { $0.contains("couldn't snooze") })
    }

    @Test func theBoxIsCountedInRealRequests() {
        #expect(FullSpeedPolicy.acceptWorst == 2 * (30 + 3) + 15)
        #expect(FullSpeedPolicy.snoozeAttemptWorst == 3 * (30 + 3))
        #expect(FullSpeedPolicy.attemptFits(deadline: t0 + 180, now: t0))
        #expect(!FullSpeedPolicy.attemptFits(deadline: t0 + 179, now: t0))
    }

    /// An offer with no deadline has no box: accepted at once, "couldn't snooze".
    @Test func anOfferWithNoDeadlineIsAcceptedAtOnce() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        try await A.fullSpeed(h)
        await A.readShared(h)
        h.stub.setDefault(.snoozeDetail, .http(200, body: A.detail(left: 1)))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offerWithoutWindow))
        await h.runFor(31)
        #expect(h.stub.count(.accept) == 1)
        #expect(h.stub.count(.snooze) == 0)
        #expect(h.stub.count(.snoozeDetail) == 1, "no snooze attempt")
        #expect(A.alerts(h).contains { $0.contains("Accepted at about 3.3 kW: couldn't snooze") }, "\(A.alerts(h))")
        #expect(!Self.driveNow(h))
    }

    /// A DataDome or gate hold near the deadline: the snooze re-read and the accept are both
    /// refused before they leave (one act per hold step, and a lane-3/4 read is refused), so
    /// nothing reaches ChargePoint and the offer lapses as any offer does in a hold. No new
    /// behaviour: no Drive now, no note that claims an accept, and no snooze or accept sent.
    @Test func aHoldNearTheDeadlineSendsNothingAndTellsNoAccept() async throws {
        let stub = StubChargePoint()
        let held = HeldFlag()
        held.on = false
        let h = try await RuntimeHarness.auto(stub: stub, transport: { request in
            let kind = StubChargePoint.kind(of: request)
            if held.on, [.snoozeDetail, .accept, .snooze].contains(kind) { throw GateRefusal.held(until: t0 + 7200) }
            return try await stub.transport(request)
        })
        defer { h.cleanup() }
        try await A.fullSpeed(h)
        await A.readShared(h)
        stub.setDefault(.snoozeDetail, .http(200, body: A.detail(left: 1)))
        stub.onRequest { kind in if kind == .snoozeDetail { held.on = true } }
        stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 200,
                                                                           deviceId: A.shared)))
        await h.runFor(240)
        #expect(stub.count(.accept) == 0 && stub.count(.snooze) == 0, "nothing left the brain")
        #expect(!A.alerts(h).contains { $0.contains("Accepted at about") })
        #expect(!Self.driveNow(h))
    }

    /// The fallback accept's own pre-check: a snooze that did land (ChargePoint's reply was lost)
    /// shows the snooze, so the accept is never sent.
    @Test func theAcceptsPreCheckBlocksWhenTheSnoozeLanded() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        try await A.fullSpeed(h)
        await A.readShared(h)
        let stub = h.stub
        let now = h.clock.now()
        stub.setDefault(.snoozeDetail, .http(200, body: A.detail(left: 1)))
        stub.setDefault(.snooze, .http(502, body: "<html>Bad gateway</html>"))
        stub.onRequest { kind in
            if kind == .snooze { stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.snoozed(now: now, secondsLeft: 3600))) }
        }
        stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: now, secondsLeft: 900,
                                                                           deviceId: A.shared)))
        await h.runFor(120)
        #expect(stub.count(.snooze) == 1)
        #expect(stub.count(.accept) == 0, "the pre-check saw the snooze")
        #expect(!Self.driveNow(h))
    }

    /// L1: the slowdown's told state is on disk before the alert goes out.
    @Test func theSlowdownIsSavedBeforeItIsTold() async throws {
        let marks = OrderLog()
        let place = PathBox()
        let h = try await P.charging(shared: [A.shared], directorySync: { _ in
            if let url = place.url, let data = try? Data(contentsOf: url),
               String(decoding: data, as: UTF8.self).contains(#""slowTold":true"#) {
                marks.saved()
            }
            return 0
        })
        defer { h.cleanup() }
        place.url = h.file("power.json")
        marks.watch(h.logs)
        h.stub.setDefault(.chargingDetail, .http(200, body: P.chargingDetail(
            now: h.clock.now(), elapsed: 1800, kw: 3.3, points: P.series(dropAt: 900, until: 1740))))
        await h.runFor(31)
        #expect(h.logs.lines.contains { $0.contains("Charging alert: Charging slowed") })
        #expect(marks.savedBefore("Charging alert: Charging slowed"), "power.json said slowTold before it was told")
    }

    /// L2: a failed write of power.json is tried again; it is not marked saved.
    @Test func aFailedPowerWriteIsTriedAgain() async throws {
        let failing = HeldFlag()
        failing.on = false
        let h = try await P.charging(shared: [A.shared], directorySync: { _ in failing.on ? EIO : 0 })
        defer { h.cleanup() }
        failing.on = true
        h.stub.setDefault(.chargingDetail, .http(200, body: P.chargingDetail(
            now: h.clock.now(), elapsed: 1800, kw: 3.3, points: P.series(dropAt: 900, until: 1740))))
        await h.runFor(31)
        #expect(await h.runtime.powerKeptOnDisk?.slowTold != true, "not marked saved")
        failing.on = false
        h.stub.setDefault(.chargingDetail, .http(200, body: P.chargingDetail(
            now: h.clock.now(), elapsed: 2400, kw: 3.3, points: P.series(dropAt: 900, until: 2340))))
        await h.runFor(400)
        #expect(await h.runtime.powerKeptOnDisk?.slowTold == true)
        let data = try Data(contentsOf: h.file("power.json"))
        #expect(try JSONDecoder().decode(PowerKept.self, from: data).slowTold)
    }
}

/// When power.json first said slowTold, as a count of the log lines said by then.
final class OrderLog: @unchecked Sendable {
    private let lock = NSLock()
    private var capture: LogCapture?
    private var savedAt: Int?
    func watch(_ logs: LogCapture) { lock.withLock { capture = logs } }
    func saved() { lock.withLock { if savedAt == nil, let capture { savedAt = capture.lines.count } } }
    /// Whether it was saved before the log said `line`.
    func savedBefore(_ line: String) -> Bool {
        lock.withLock {
            guard let savedAt, let capture else { return false }
            return !capture.lines.prefix(savedAt).contains { $0.contains(line) }
        }
    }
}

final class PathBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value: URL?
    var url: URL? {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}

final class CallCount: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.withLock { value += 1; return value } }
}

final class AcceptTimes: @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [Date] = []
    private var started: [Date] = []
    func add(_ date: Date) { lock.withLock { kept.append(date) } }
    func tryStarted(_ date: Date) { lock.withLock { started.append(date) } }
    var all: [Date] { lock.withLock { kept } }
    var tries: [Date] { lock.withLock { started } }
}
