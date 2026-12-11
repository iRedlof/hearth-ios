import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// The public station map (map host, no cookie) is one thing to DataDome, whatever the brain asks
/// it for: a block holds back every public-map call (any site, the location search too), the
/// back-off ladder climbs until a good reply, and the owner's calls (checkPlugs and the search)
/// share one hourly budget.
@Suite struct BrainPublicMapGuardTests {
    typealias S = PhoneStub
    typealias C = BrainPlugCheckTests

    static let block = StubChargePoint.Reply.http(403, body: StubBodies.dataDomeBlock)

    // MARK: - One back-off for every public-map call

    @Test func aSiteChangeDuringABackOffMakesNoCall() async throws {
        let stub = S.stub(try S.phase("not-queued"))
        let h = try await C.idle(stub)
        defer { h.cleanup() }
        guard case .found(let offers) = await h.runtime.discoverLocations(lat: 37.4, lon: -122.03),
              let other = offers.dropFirst().first else { throw PhoneTestError.noLocation }
        stub.setDefault(.stations, Self.block)
        let blocked = try await C.check(h)
        #expect(blocked.note == PlugCheckNotes.limited)
        let calls = stub.count(.stations)
        _ = try await h.runtime.changeSettings(SettingsChange(location: .offered(id: other.id), acceptMode: nil,
                                                              alerts: nil))
        h.clock.advance(3 * 60)
        let held = try await C.check(h)
        #expect(stub.count(.stations) == calls, "another site is no reason to call during the back-off")
        #expect(held.outcome == "failed", "no counts saved for this site")
        #expect(held.note == PlugCheckNotes.limited)
    }

    @Test func aSearchDuringABackOffMakesNoCall() async throws {
        let stub = S.stub(try S.phase("not-queued"))
        let h = try await C.idle(stub)
        defer { h.cleanup() }
        stub.setDefault(.stations, Self.block)
        _ = try await C.check(h)
        let calls = stub.count(.stations)
        h.clock.advance(60)
        #expect(await h.runtime.discoverLocations(lat: 37.4, lon: -122.03) == .limited)
        #expect(stub.count(.stations) == calls)
    }

    @Test func aSearchBlockHoldsBackTheNextCheck() async throws {
        let stub = S.stub(try S.phase("not-queued"))
        let h = try await C.idle(stub)
        defer { h.cleanup() }
        stub.setDefault(.stations, Self.block)
        #expect(await h.runtime.discoverLocations(lat: 37.4, lon: -122.03) == .unavailable)
        let calls = stub.count(.stations)
        h.clock.advance(3 * 60)
        _ = try await C.check(h)
        #expect(stub.count(.stations) == calls)
    }

    /// A timeout after a block does not reset the ladder: the next block backs off longer.
    @Test func theLadderKeepsClimbingThroughATimeout() async throws {
        let stub = S.stub(try S.phase("not-queued"))
        let h = try await C.idle(stub)
        defer { h.cleanup() }
        stub.setDefault(.stations, Self.block)
        _ = try await C.check(h)                       // block 1: 10 min
        h.clock.advance(10 * 60 + 5)
        stub.setDefault(.stations, .offline(.timedOut))
        _ = try await C.check(h)                       // a timeout: the ladder stays
        h.clock.advance(3 * 60)
        stub.setDefault(.stations, Self.block)
        _ = try await C.check(h)                       // block 2: 20 min
        let calls = stub.count(.stations)
        stub.setDefault(.stations, .http(200, body: LocationTests.nearby))
        h.clock.advance(15 * 60)
        _ = try await C.check(h)
        #expect(stub.count(.stations) == calls, "still backing off: 20 min after the second block")
        h.clock.advance(6 * 60)
        let fresh = try await C.check(h)
        #expect(stub.count(.stations) == calls + 1)
        #expect(fresh.outcome == "finished")
    }

    @Test(arguments: [StubChargePoint.Reply.http(429, body: "{}"),
                      StubChargePoint.Reply.http(503, body: StubBodies.dataDomeBlock),
                      StubChargePoint.Reply.http(200, body: StubBodies.dataDomeBlock)])
    func aRateLimitOrAnyDataDomeReplyIsABlock(_ reply: StubChargePoint.Reply) async throws {
        let stub = S.stub(try S.phase("not-queued"))
        let h = try await C.idle(stub)
        defer { h.cleanup() }
        stub.setDefault(.stations, reply)
        let blocked = try await C.check(h)
        #expect(blocked.note == PlugCheckNotes.limited)
        let calls = stub.count(.stations)
        h.clock.advance(5 * 60)
        _ = try await C.check(h)
        #expect(stub.count(.stations) == calls, "backing off")
    }

    @Test func aBackOffWithNoSavedCountsFails() async throws {
        let stub = S.stub(try S.phase("not-queued"))
        let h = try await C.idle(stub)
        defer { h.cleanup() }
        stub.setDefault(.stations, Self.block)
        _ = try await C.check(h)
        h.clock.advance(3 * 60)
        let held = try await C.check(h)
        #expect(held.outcome == "failed")
        #expect(held.note == PlugCheckNotes.limited)
    }

    // MARK: - The hourly budget

    @Test func checksAndSearchesShareEightCallsAnHour() async throws {
        let stub = S.stub(try S.phase("not-queued"))
        let h = try await C.idle(stub)          // its search at t0 is one of the eight
        defer { h.cleanup() }
        var notes: [String] = []
        for _ in 0..<20 {
            h.clock.advance(150)               // past the 2-min cooldown each time
            notes.append(try await C.check(h).note)
        }
        #expect(stub.count(.stations) == PublicMapPolicy.hourlyCalls, "at most eight in the hour")
        #expect(notes.last == PlugCheckNotes.budgetSpent)
        #expect(try await C.plugs(h)?["free"] as? Int == 1, "the cached counts answer")
        #expect(await h.runtime.discoverLocations(lat: 37.4, lon: -122.03) == .limited)
        #expect(stub.count(.stations) == PublicMapPolicy.hourlyCalls)
        h.clock.advance(15 * 60)               // the first calls leave the rolling hour
        _ = try await C.check(h)
        #expect(stub.count(.stations) == PublicMapPolicy.hourlyCalls + 1)
    }

    // MARK: - Minors

    @Test func aReadThatNamesNoneOfTheSitesPlugsIsZeroNotNull() async throws {
        let stub = S.stub(try S.phase("not-queued"))
        let h = try await C.idle(stub)
        defer { h.cleanup() }
        let elsewhere = #"{"map_data":{"stations":[{"device_id":901,"lat":37.5,"lon":-122.1,"name1":"Far","#
            + #""name2":"","address1":"9 Far Rd","ports":[{"status_v2":"available"}]}]}}"#
        stub.setDefault(.stations, .http(200, body: elsewhere))
        _ = try await C.check(h)
        let plugs = try #require(try await C.plugs(h))
        #expect(plugs["total"] as? Int == 0)
        #expect(plugs["free"] as? Int == 0)
    }

    /// 0.2.12: a run that reads no plugs (a held charger's card has no floors) no longer answers
    /// "the run hasn't read the plugs yet"; the check reads them itself, into `location.plugs`.
    @Test func duringARunThatReadsNoPlugsTheCheckReadsThem() async throws {
        let phase = try S.phase("accept-pending")
        let stub = S.stub(phase)
        let h = try await S.prepare(phase, stub: stub)
        defer { h.cleanup() }
        let before = stub.count(.stations)
        let row = try await C.check(h)
        #expect(row.outcome == "finished")
        #expect(row.note == "1 of 2 free")
        #expect(stub.count(.stations) == before + 1)
        #expect(try await C.plugs(h)?["free"] as? Int == 1)
    }
}
