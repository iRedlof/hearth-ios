import Foundation
import HearthCore
import Hummingbird
import HummingbirdTesting
import Testing
@testable import BrainCore

/// `checkPlugs`: the owner asks for the saved site's plug counts (one public read, on demand),
/// and the snapshot's `settings` (every setting the phone can change).
@Suite struct BrainPlugCheckTests {
    typealias S = PhoneStub

    /// Idle at the saved site, signed in, no run, watch-only on (the defaults).
    static func idle(_ stub: StubChargePoint) async throws -> RuntimeHarness {
        try await S.prepare(try S.phase("not-queued"), stub: stub, run: false)
    }

    static func check(_ h: RuntimeHarness, source: BrainRequestSource = .iphone) async throws -> RequestRow {
        let command = BrainCommand(requestId: UUID(), source: source, kind: .checkPlugs)
        #expect(try await h.runtime.acceptCommand(command))
        await h.runtime.runPlugCheck(command)
        return try await h.row(command.requestId)
    }

    static func plugs(_ h: RuntimeHarness) async throws -> [String: Any]? {
        let location = try #require(try await S.snapshotObject(h)["location"] as? [String: Any])
        return location["plugs"] as? [String: Any]
    }

    // MARK: - One read, when asked

    @Test func aCheckReadsThePlugsOnceAndTheCardIsTheAppsIdleCard() async throws {
        let stub = S.stub(try S.phase("not-queued"))
        let h = try await Self.idle(stub)
        defer { h.cleanup() }
        #expect(await h.runtime.settings.watchOnly, "a read: allowed while watch-only is on")
        let row = try await Self.check(h)
        #expect(row.outcome == "finished")
        #expect(row.note == "1 of 2 free")
        #expect(stub.count(.stations) == 2, "the search, then this check")
        let location = try #require(await h.runtime.settings.location)
        let view = try #require(await h.runtime.snapshot().phone)
        let app = try S.iPhonePath(try S.phase("not-queued"), location: location, stationsRead: true,
                                   at: view.observedAt)
        #expect(view.state == app.state)
        #expect(view.display == app.display)
        #expect(view.display.plugsFree == "1 of 2 free")
        let plugs = try #require(try await Self.plugs(h))
        #expect(Set(plugs.keys) == ["free", "inUse", "offline", "total", "floors", "checkedAt"])
        #expect(plugs["free"] as? Int == 1 && plugs["inUse"] as? Int == 1 && plugs["total"] as? Int == 2)
        #expect((plugs["floors"] as? [[String: Any]])?.map { $0["level"] as? String } == ["P1", "P2"])
        #expect((plugs["checkedAt"] as? String)?.wholeMatch(of: isoWithOffset) != nil)
    }

    @Test func plugsAreNullUntilChecked() async throws {
        let h = try await Self.idle(S.stub(try S.phase("not-queued")))
        defer { h.cleanup() }
        let location = try #require(try await S.snapshotObject(h)["location"] as? [String: Any])
        #expect(Set(location.keys) == DashboardSnapshot.locationKeys)
        #expect(location["plugs"] is NSNull)
    }

    @Test func aCheckWithinTwoMinutesAnswersFromTheLastOne() async throws {
        let stub = S.stub(try S.phase("not-queued"))
        let h = try await Self.idle(stub)
        defer { h.cleanup() }
        _ = try await Self.check(h)
        h.clock.advance(90)
        let again = try await Self.check(h)
        #expect(again.outcome == "finished")
        #expect(again.note == PlugCheckNotes.justNow)
        #expect(stub.count(.stations) == 2, "no call within the cooldown")
        h.clock.advance(40)
        _ = try await Self.check(h)
        #expect(stub.count(.stations) == 3, "after two minutes, a new read")
    }

    @Test func aBlockedCheckBacksOffAndAnswersFromTheLastCounts() async throws {
        let stub = S.stub(try S.phase("not-queued"))
        let h = try await Self.idle(stub)
        defer { h.cleanup() }
        _ = try await Self.check(h) // good counts kept
        stub.setDefault(.stations, .http(403, body: StubBodies.dataDomeBlock))
        h.clock.advance(150)
        let blocked = try await Self.check(h)
        #expect(blocked.outcome == "failed")
        #expect(blocked.note == PlugCheckNotes.limited)
        #expect(stub.count(.stations) == 3)
        // Within the back-off (10 min after the first block): no call, the last counts.
        h.clock.advance(5 * 60)
        let held = try await Self.check(h)
        #expect(held.outcome == "finished")
        #expect(held.note.hasPrefix(PlugCheckNotes.limitedShowing))
        #expect(stub.count(.stations) == 3)
        #expect(try await Self.plugs(h)?["free"] as? Int == 1, "the last good counts stay")
        h.clock.advance(6 * 60)
        _ = try await Self.check(h)
        #expect(stub.count(.stations) == 4, "tried again after the back-off")
    }

    /// The phone view `minutes` after the check, after the idle map read that is due by then
    /// (the account's own `user_status`; the plugs are never read while idle).
    static func viewAfterIdleRead(_ h: RuntimeHarness, checkedAt: Date, minutes: Double) async throws
        -> BrainPhoneView {
        h.clock.set(checkedAt.addingTimeInterval(minutes * 60))
        await h.runtime.tick()
        return try #require(await h.runtime.snapshot().phone)
    }

    @Test func countsStayOnThePhoneCardForTwoHoursWithTheirCheckedTime() async throws {
        let stub = S.stub(try S.phase("not-queued"))
        let h = try await Self.idle(stub)
        defer { h.cleanup() }
        let checkedAt = h.clock.now()
        _ = try await Self.check(h)
        let stations = stub.count(.stations)
        let checked = HearthTimeFormatter.shortTime(checkedAt, timeZone: losAngeles)
        for minutes in [31.0, 119.0] {
            let view = try await Self.viewAfterIdleRead(h, checkedAt: checkedAt, minutes: minutes)
            #expect(view.observedAt > checkedAt.addingTimeInterval(30 * 60), "a newer map read at \(minutes) min")
            #expect(view.display.plugsFree == "1 of 2 free", "shown at \(minutes) min")
            #expect(view.state.now?.free == 1)
            #expect(view.display.checkedAt == checked, "the counts' own Checked time at \(minutes) min")
            #expect(view.display.checkedAt != HearthTimeFormatter.shortTime(view.observedAt, timeZone: losAngeles))
        }
        #expect(stub.count(.stations) == stations, "no plug read while idle")
        let old = try await Self.viewAfterIdleRead(h, checkedAt: checkedAt, minutes: 121)
        #expect(old.display.plugsFree == nil, "hidden after two hours")
        #expect(old.state.now == nil)
        #expect(old.display.checkedAt == HearthTimeFormatter.shortTime(old.observedAt, timeZone: losAngeles), "the reading's time again")
        #expect(try await Self.plugs(h)?["free"] as? Int == 1, "the snapshot keeps them, with checkedAt")
        #expect(stub.count(.stations) == stations, "still no plug read")
    }

    @Test func noSiteOrNoSessionIsNoRead() async throws {
        let stub = S.stub(try S.phase("not-queued"))
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }
        await h.runtime.tick()
        let row = try await Self.check(h)
        #expect(row.outcome == "failed")
        #expect(row.note == ActionNotes.noLocation)
        #expect(stub.count(.stations) == 0)
    }

    @Test func duringARunTheRunsReadsAnswer() async throws {
        let phase = try S.phase("waiting-3")
        let stub = S.stub(phase)
        let h = try await S.prepare(phase, stub: stub)
        defer { h.cleanup() }
        let before = stub.count(.stations)
        let row = try await Self.check(h)
        #expect(row.outcome == "finished")
        #expect(row.note == PlugCheckNotes.duringRun)
        #expect(stub.count(.stations) == before, "the run keeps its own pace")
    }

    // MARK: - During a run that is not reading the plugs (0.2.12)

    /// The saved site with both plugs free (`LocationTests.nearby` has one of two).
    static let allFree = LocationTests.nearby.replacingOccurrences(of: "in_use", with: "available")

    /// A run that was in line (the run read the plugs) and whose hold then lapsed: the run stays
    /// active, not in line, until its idle limit. `minutes` after its last map read, no tick since.
    static func lapsedRun(_ stub: StubChargePoint, minutes: Double) async throws -> RuntimeHarness {
        let h = try await S.prepare(try S.phase("waiting-3"), stub: stub)
        stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        h.clock.advance(ReadPolicy.mapEvery)
        await h.runtime.tick()
        #expect(await h.runtime.runRecord != nil, "the run is still active")
        h.clock.advance(minutes * 60)
        return h
    }

    @Test func aRunNotInLineDoesNotHoldBackTheCheckAndItsCountsShow() async throws {
        let stub = S.stub(try S.phase("waiting-3"))
        let h = try await Self.lapsedRun(stub, minutes: 3)
        defer { h.cleanup() }
        stub.setDefault(.stations, .http(200, body: Self.allFree))
        let before = stub.count(.stations)
        let row = try await Self.check(h)
        #expect(row.outcome == "finished")
        #expect(row.note == "2 of 2 free")
        #expect(stub.count(.stations) == before + 1, "one read of its own")
        let view = try #require(await h.runtime.snapshot().phone)
        #expect(view.display.plugsFree == "2 of 2 free", "the phone card shows the new counts")
        #expect(view.state.now?.free == 2)
        let plugs = try #require(try await Self.plugs(h))
        #expect(plugs["free"] as? Int == 2 && plugs["total"] as? Int == 2)
    }

    /// The owner's no-idle-polling rule holds during a run too: not in line, the run reads no plugs.
    @Test func aRunWithNoWaitlistEntryForThirtyMinutesReadsNoPlugs() async throws {
        let stub = S.stub(try S.phase("waiting-3"))
        let h = try await S.prepare(try S.phase("waiting-3"), stub: stub)
        defer { h.cleanup() }
        stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        let stations = stub.count(.stations), maps = stub.count(.userStatus)
        for _ in 0..<30 {
            h.clock.advance(60)
            await h.runtime.tick()
        }
        // Android's rule: out of line on two readings in a row ends the run (`cpTrackPhase`).
        #expect(await h.runtime.runRecord == nil, "the run ended out of line")
        #expect(stub.count(.userStatus) > maps + 5, "the map kept being read")
        #expect(stub.count(.stations) == stations, "no plug read in 30 min with no waitlist entry")
    }

    @Test func aRunInLineWhosePlugReadIsRecentAnswersWithNoCall() async throws {
        let phase = try S.phase("waiting-3")
        let stub = S.stub(phase)
        let h = try await S.prepare(phase, stub: stub)
        defer { h.cleanup() }
        h.clock.advance(4 * 60) // past the cooldown, within the run's own 5-min pace
        let before = stub.count(.stations)
        let row = try await Self.check(h)
        #expect(row.outcome == "finished")
        #expect(row.note == PlugCheckNotes.duringRun)
        #expect(stub.count(.stations) == before, "no extra call")
    }

    @Test func aRunInLineWhosePlugReadIsOldReadsOnce() async throws {
        let phase = try S.phase("waiting-3")
        let stub = S.stub(phase)
        let h = try await S.prepare(phase, stub: stub)
        defer { h.cleanup() }
        h.clock.advance(6 * 60) // the run's reads have not happened since
        stub.setDefault(.stations, .http(200, body: Self.allFree))
        let before = stub.count(.stations)
        let row = try await Self.check(h)
        #expect(row.note == "2 of 2 free")
        #expect(stub.count(.stations) == before + 1)
        #expect(try await Self.plugs(h)?["free"] as? Int == 2)
    }

    @Test func duringARunTheCooldownAndTheHourlyBudgetHold() async throws {
        let stub = S.stub(try S.phase("waiting-3"))
        let h = try await Self.lapsedRun(stub, minutes: 1)
        defer { h.cleanup() }
        let before = stub.count(.stations)
        #expect(try await Self.check(h).note == "1 of 2 free", "not in line: the check reads")
        h.clock.advance(60)
        let soon = try await Self.check(h)
        #expect(soon.note == PlugCheckNotes.justNow, "the check a minute ago answers")
        #expect(stub.count(.stations) == before + 1)
        // The location search was one of the owner's calls: seven checks spend the hour's budget.
        for _ in 0..<(PublicMapPolicy.hourlyCalls - 2) {
            h.clock.advance(PlugCheckPolicy.cooldown + 1)
            #expect(try await Self.check(h).outcome == "finished")
        }
        #expect(stub.count(.stations) == before + PublicMapPolicy.hourlyCalls - 1)
        h.clock.advance(PlugCheckPolicy.cooldown + 1)
        let spent = try await Self.check(h)
        #expect(spent.note == PlugCheckNotes.budgetSpent)
        #expect(stub.count(.stations) == before + PublicMapPolicy.hourlyCalls - 1, "no call past the budget")
    }

    @Test func duringARunTheBlockBackOffHolds() async throws {
        let stub = S.stub(try S.phase("waiting-3"))
        let h = try await Self.lapsedRun(stub, minutes: 3)
        defer { h.cleanup() }
        stub.setDefault(.stations, .http(403, body: StubBodies.dataDomeBlock))
        let before = stub.count(.stations)
        let blocked = try await Self.check(h)
        #expect(blocked.outcome == "failed")
        #expect(blocked.note == PlugCheckNotes.limited)
        #expect(stub.count(.stations) == before + 1)
        h.clock.advance(3 * 60)
        let held = try await Self.check(h)
        #expect(held.outcome == "finished")
        #expect(held.note.hasPrefix(PlugCheckNotes.limitedShowing))
        #expect(stub.count(.stations) == before + 1, "no call during the back-off")
    }

    // MARK: - Through the API

    static func post(_ client: any TestClientProtocol, id: UUID) async throws -> (HTTPResponse.Status, String?) {
        try await client.execute(uri: "/v1/command", method: .post, headers: authorized(),
                                 body: jsonBody(["command": "checkPlugs", "source": "iphone",
                                                 "requestId": id.uuidString])) { response in
            (response.status, try? response.jsonObject()["requestId"] as? String)
        }
    }

    /// Allowed while watch-only is on, and a check asked for while one waits joins it.
    @Test func aSecondCheckWhileOneWaitsJoinsIt() async throws {
        let stub = S.stub(try S.phase("not-queued"))
        let h = try await APIHarness.over(try await Self.idle(stub))
        defer { h.cleanup() }
        await h.runtime.secrets.add(credentials: [apiSecret])
        let first = UUID(), second = UUID()
        let (status, id) = try await h.test { client in try await Self.post(client, id: first) }
        #expect(status == .accepted)
        #expect(id == first.uuidString.lowercased())
        let (again, joined) = try await h.test { client in try await Self.post(client, id: second) }
        #expect(again == .accepted)
        #expect(joined == first.uuidString.lowercased(), "joins the waiting check")
        let rows = try await h.runtime.store.requests(filter: "all", limit: 50).filter { $0.command == "checkPlugs" }
        #expect(rows.count == 1)
        let consumer = Task { await h.commands.run(on: h.runtime.runtime) }
        defer { consumer.cancel() }
        for _ in 0..<500 {
            guard StoreVocabulary.inFlight.contains(try await h.runtime.row(first).outcome) else { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let done = try await h.runtime.row(first)
        #expect(done.outcome == "finished", "\(done.outcome) \(done.note)")
        #expect(stub.count(.stations) == 2, "one read for both")
        let (later, fresh) = try await h.test { client in try await Self.post(client, id: second) }
        #expect(later == .accepted)
        #expect(fresh == second.uuidString.lowercased(), "a new check once the last one finished")
    }

    // MARK: - Settings

    @Test func theSnapshotCarriesEverySetting() async throws {
        let h = try await Self.idle(S.stub(try S.phase("not-queued")))
        defer { h.cleanup() }
        let saved = try #require(await h.runtime.settings.location)
        let settings = try #require(try await S.snapshotObject(h)["settings"] as? [String: Any])
        #expect(Set(settings.keys) == ["acceptMode", "alerts", "location", "watchOnly", "historyDays",
                                         "excludedChargers", "avoidShared", "includeShared",
                                         "sharedExcluded", "sharedCheckedAt", "zeroIncluded"])
        #expect(settings["avoidShared"] as? Bool == false && settings["fullSpeedOnly"] == nil, "F-44: disabled")
        #expect(settings["includeShared"] as? [Int] == [] && settings["sharedExcluded"] as? [Int] == [])
        #expect(settings["sharedCheckedAt"] is NSNull && settings["zeroIncluded"] as? Bool == false)
        #expect(settings["acceptMode"] as? String == CpAcceptMode.iosDefault.rawValue)
        #expect(settings["watchOnly"] as? Bool == true)
        let alerts = try #require(settings["alerts"] as? [String: Bool])
        #expect(alerts == ["offer": true, "accepted": true, "snoozed": true, "second": true, "move": true])
        let location = try #require(settings["location"] as? [String: Any])
        #expect(Set(location.keys) == ["id", "name"])
        #expect(location["id"] as? String == OfferedLocation(location: saved).id)
        #expect(location["name"] as? String == saved.title)
    }

    @Test func settingsShowNoSiteAsNull() async throws {
        let h = try await RuntimeHarness.make()
        defer { h.cleanup() }
        await h.runtime.tick()
        let settings = try #require(try await S.snapshotObject(h)["settings"] as? [String: Any])
        #expect(settings["location"] is NSNull)
    }
}
