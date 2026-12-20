import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// ChargePoint's station detail (0.3.9, plan rule 2): decoded field by field, paced, cached for a
/// week across accounts, stopped on a refusal, and read only while wanted.
@Suite struct StationInfoTests {
    static let shared: Int64 = 16_235_001
    static let plain: Int64 = 13_104_611
    static let site = "loc-00000000fa4e0001"

    /// A reply as ChargePoint sends it (the research doc's masked sample), with other drivers'
    /// names, the host and the address in it.
    static func reply(shared: Bool, reduced: Bool = false, kw: String = "6.6") -> String {
        #"{"deviceId":"x","sharedPower":\#(shared),"reducedPower":\#(reduced),"#
            + #""maxPower":{"max":"\#(kw)","unit":"kW"},"modelNumber":"CT4020-HD-GW","#
            + #""lastChargedVehicles":[{"chargedTime":"2026-12-11","name":"Alice SECRET-DRIVER"}],"#
            + #""hostName":"SECRET-HOST","address":{"address1":"SECRET-STREET"},"latitude":"37.1","#
            + #""portsInfo":{"portCount":2,"dc":false,"ports":[{"outletNumber":1,"powerRange":{"max":"\#(kw)"}},"#
            + #"{"outletNumber":2,"powerRange":{"max":"\#(kw)"}}]}}"#
    }

    /// Answers each station detail by the charger the request names: `shared` ones flagged.
    static func answer(_ stub: StubChargePoint, shared: Set<Int64>) {
        stub.respond(.stationInfo) { request in
            let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems
            let id = query?.first { $0.name == "deviceId" }?.value.flatMap(Int64.init) ?? 0
            return .http(200, body: reply(shared: shared.contains(id)))
        }
    }

    /// Booted, signed in, a location saved, Avoid-shared on as asked.
    static func harness(avoid: Bool = true, shared: Set<Int64> = [shared]) async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.auto(run: false, auto: false)
        answer(h.stub, shared: shared)
        var settings = await h.runtime.settings
        settings.avoidShared = avoid
        try await h.runtime.saveSettings(settings)
        return h
    }

    // MARK: - Decoding

    @Test func onlyTheFlagsAndThePortPowerAreDecoded() throws {
        let entry = try #require(StationInfoReply.entry(Data(Self.reply(shared: true).utf8), at: t0))
        #expect(entry == StationInfoEntry(readAt: t0, sharedPower: true, reducedPower: false, portKw: 6.6, portCount: 2))
        // The decoded reply has no place for anything else: other drivers, the host, the address.
        let reply = try JSONDecoder().decode(StationInfoReply.self, from: Data(Self.reply(shared: true).utf8))
        let names = Set(Mirror(reflecting: reply).children.compactMap(\.label))
        #expect(names == ["sharedPower", "reducedPower", "portsInfo"])
        #expect(!names.contains("lastChargedVehicles") && !names.contains("hostName") && !names.contains("address"))
    }

    @Test func aReplyWithoutTheFlagsIsNotAStationDetail() {
        #expect(StationInfoReply.entry(Data(#"{"lastChargedVehicles":[]}"#.utf8), at: t0) == nil)
        #expect(StationInfoReply.entry(Data(#"{"sharedPower":"yes","reducedPower":false}"#.utf8), at: t0) == nil)
        #expect(StationInfoReply.entry(Data("<html>".utf8), at: t0) == nil)
    }

    @Test func theRequestIsAnonymous() throws {
        let request = try StationInfoPolicy.request(deviceId: 450_141)
        #expect(request.url?.absoluteString
            == "https://mc.chargepoint.com/map-prod/v3/station/info?deviceId=450141&use_cache=false")
        #expect(request.httpMethod == "GET")
        #expect(request.httpShouldHandleCookies == false)
        #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(request.value(forHTTPHeaderField: "cp-region") == "NA-US")
    }

    /// Other drivers' names, the host and the address are never kept, stored or logged.
    @Test func personalFieldsAreNeverStoredOrLogged() async throws {
        let h = try await Self.harness()
        defer { h.cleanup() }
        await h.runFor(65)
        #expect(h.stub.count(.stationInfo) == 2)
        let kept = (try? String(contentsOf: h.file("station-info.json"), encoding: .utf8)) ?? ""
        #expect(kept.contains("sharedPower"), "the cache was written")
        let rows = try await h.store.requests(filter: "all", limit: 500)
        let everything = kept + h.logs.lines.joined() + rows.map { "\($0)" }.joined()
        for secret in ["SECRET-DRIVER", "Alice", "SECRET-HOST", "SECRET-STREET", "lastChargedVehicles"] {
            #expect(!everything.contains(secret), "\(secret)")
        }
    }

    // MARK: - The book

    @Test func readsArePacedThirtySecondsApartBrainWide() async {
        let book = StationInfoBook()
        let first = await book.claim(ids: [1, 2], at: t0)
        #expect(first == 1)
        await book.finish(id: 1, .read(Self.entry(at: t0)), at: t0)
        #expect(await book.claim(ids: [1, 2], at: t0 + 29) == nil, "the pace holds")
        #expect(await book.claim(ids: [3], at: t0 + 29) == nil, "for every charger and account")
        #expect(await book.claim(ids: [1, 2], at: t0 + 30) == 2)
        await book.finish(id: 2, .read(Self.entry(at: t0 + 30)), at: t0 + 30)
        #expect(await book.claim(ids: [1, 2], at: t0 + 3600) == nil, "both cached")
        #expect(await book.nextCallAt(ids: [1, 2], at: t0 + 3600) == t0 + StationInfoPolicy.ttl, "a week after the first")
    }

    @Test func anEntryIsReadAgainAfterSevenDays() async {
        let book = StationInfoBook()
        _ = await book.claim(ids: [1], at: t0)
        await book.finish(id: 1, .read(Self.entry(at: t0)), at: t0)
        #expect(await book.claim(ids: [1], at: t0 + 7 * 86400 - 1) == nil)
        #expect(await book.claim(ids: [1], at: t0 + 7 * 86400) == 1)
    }

    /// Keyed by charger: another account's place, or a changed charger list, reads only the
    /// chargers missing or expired.
    @Test func anotherPlaceReadsOnlyTheChargersNotKnown() async {
        let book = StationInfoBook()
        _ = await book.claim(ids: [1], at: t0)
        await book.finish(id: 1, .read(Self.entry(at: t0)), at: t0)
        #expect(await book.claim(ids: [1, 2], at: t0 + 60) == 2)
        await book.finish(id: 2, .read(Self.entry(at: t0 + 60)), at: t0 + 60)
        #expect(await book.claim(ids: [2, 1], at: t0 + 120) == nil)
    }

    /// A 404, a 5xx or a reply that is not a station detail: that charger waits 1, 2, 4 h … at most
    /// a week, across a restart; the others go on.
    @Test func aFailingChargerBacksOffOnItsOwnAcrossARestart() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("si-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("station-info.json")
        var book = StationInfoBook(url: url)
        var now = t0
        for (round, hours) in [1.0, 2.0, 4.0, 8.0].enumerated() {
            let other = Int64(100 + round)
            #expect(await book.claim(ids: [1], at: now) == 1)
            await book.finish(id: 1, .failed, at: now)
            book = StationInfoBook(url: url) // a restart: no immediate call
            #expect(await book.claim(ids: [1], at: now + hours * 3600 - 1) == nil, "\(hours) h")
            #expect(await book.claim(ids: [other], at: now + 31) == other, "another charger is not held")
            await book.finish(id: other, .read(Self.entry(at: now + 31)), at: now + 31)
            now += hours * 3600
        }
        #expect(StationInfoPolicy.failedRetry(failures: 20) == StationInfoPolicy.ttl, "at most a week")
        #expect(await book.claim(ids: [1], at: now) == 1)
        await book.finish(id: 1, .read(Self.entry(at: now)), at: now)
        #expect(await book.nextCallAt(ids: [1], at: now + 60) == now + StationInfoPolicy.ttl, "a good read resets it")
    }

    @Test func aChargerNoPlaceNamesFor30DaysIsDropped() async {
        let book = StationInfoBook()
        _ = await book.claim(ids: [1], at: t0)
        await book.finish(id: 1, .read(Self.entry(at: t0)), at: t0)
        // Only charger 2 is named from now on; a save 31 days later drops charger 1.
        let later = t0 + 31 * 86400
        _ = await book.claim(ids: [2], at: later)
        await book.finish(id: 2, .read(Self.entry(at: later)), at: later)
        #expect(await book.entries([1, 2], at: later + 1).keys.sorted() == ["2"])
    }

    @Test func aRefusalStopsEveryReadForOneTwoThenFourHours() async {
        let book = StationInfoBook()
        var now = t0
        for hours in [1.0, 2.0, 4.0, 4.0] {
            let id = await book.claim(ids: [1], at: now)
            #expect(id == 1)
            await book.finish(id: 1, .stopped, at: now)
            #expect(await book.claim(ids: [1], at: now + hours * 3600 - 1) == nil, "\(hours) h")
            now += hours * 3600
        }
        #expect(await book.claim(ids: [1], at: now) == 1)
        await book.finish(id: 1, .read(Self.entry(at: now)), at: now)
        #expect(await book.stopped(at: now) == false, "a good reply resets the back-off")
    }

    @Test func aCallThatNeverLeftChangesNothing() async {
        let book = StationInfoBook()
        _ = await book.claim(ids: [1], at: t0)
        await book.finish(id: 1, .notSent, at: t0)
        #expect(await book.claim(ids: [1], at: t0 + 1) == nil, "the pace is spent")
        #expect(await book.claim(ids: [1], at: t0 + 30) == 1, "but no back-off")
        #expect(await book.stopped(at: t0 + 1) == false)
    }

    @Test func theCacheSurvivesARestart() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("si-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("station-info.json")
        let book = StationInfoBook(url: url)
        _ = await book.claim(ids: [1], at: t0)
        await book.finish(id: 1, .read(Self.entry(at: t0)), at: t0)
        let again = StationInfoBook(url: url)
        #expect(await again.claim(ids: [1], at: t0 + 60) == nil)
        #expect(await again.entries([1], at: t0 + 60)["1"]?.sharedPower == true)
    }

    static func entry(at date: Date, shared: Bool = true) -> StationInfoEntry {
        StationInfoEntry(readAt: date, sharedPower: shared, reducedPower: false, portKw: 6.6, portCount: 2)
    }

    // MARK: - The runtime

    @Test func avoidSharedReadsEachChargerOnceAtThePace() async throws {
        let h = try await Self.harness()
        defer { h.cleanup() }
        let times = CallTimes(h)
        await h.runFor(120)
        let calls = times.times(.stationInfo)
        #expect(calls.count == 2, "each of the site's two chargers once")
        if calls.count == 2 { #expect(calls[1].timeIntervalSince(calls[0]) >= 30) }
        #expect(h.stub.requests(.stationInfo).allSatisfy { $0.cookie == nil }, "anonymous")
        #expect(await h.runtime.sharedChargers() == [Self.shared])
    }

    @Test func nothingIsReadWithAvoidSharedOffAndThePageClosed() async throws {
        let h = try await Self.harness(avoid: false)
        defer { h.cleanup() }
        await h.runFor(600)
        #expect(h.stub.count(.stationInfo) == 0)
        // Opening the Excluded chargers page asks for the badges.
        _ = await h.runtime.locationStations(wantedBy: .phone)
        await h.runFor(65)
        #expect(h.stub.count(.stationInfo) == 2)
        let view = try #require(await h.runtime.locationStations())
        #expect(view.sharedRead == 2 && view.sharedCheckedAt != nil)
        let shared = try #require(await h.runtime.sharedPower(Self.shared))
        #expect(shared.source == .flag && shared.kw == 3.3)
        #expect(await h.runtime.sharedPower(Self.plain) == nil)
        #expect(await h.runtime.effectiveExcluded().isEmpty, "Avoid-shared is off")
    }

    @Test(arguments: [401, 403]) func aRefusalStopsTheReads(_ code: Int) async throws {
        let h = try await Self.harness()
        defer { h.cleanup() }
        h.stub.script(.stationInfo, [.http(code, body: "{}")])
        await h.runFor(1800)
        #expect(h.stub.count(.stationInfo) == 1, "no other call within the hour")
        await h.runFor(1900)
        #expect(h.stub.count(.stationInfo) == 3, "both chargers once the hour is over")
    }

    @Test func aBotCheckStopsTheReadsAndHoldsThePublicMap() async throws {
        let h = try await Self.harness()
        defer { h.cleanup() }
        h.stub.script(.stationInfo, [.http(200, body: StubBodies.dataDomeBlock)])
        await h.runFor(31)
        #expect(await h.runtime.publicMap.backingOff(at: h.clock.now()), "the map host's own back-off too")
        await h.runFor(1800)
        #expect(h.stub.count(.stationInfo) == 1)
    }

    /// In a DataDome hold the gate refuses the call before it leaves: no back-off, no event; it is
    /// tried again at the pace once the hold ends.
    @Test func aCallTheGateRefusedIsNotABlock() async throws {
        let stub = StubChargePoint()
        let held = HeldFlag()
        let h = try await RuntimeHarness.make(stub: stub, transport: { request in
            if StubChargePoint.kind(of: request) == .stationInfo, held.on {
                throw GateRefusal.held(until: t0 + 3600)
            }
            return try await stub.transport(request)
        })
        defer { h.cleanup() }
        Self.answer(stub, shared: [Self.shared])
        await h.runtime.tick()
        var settings = await h.runtime.settings
        settings.location = BrainActionsTests.location
        settings.avoidShared = true
        try await h.runtime.saveSettings(settings)
        await h.runFor(120)
        #expect(stub.count(.stationInfo) == 0, "the gate let none through")
        #expect(await h.runtime.context.stationInfo.stopped(at: h.clock.now()) == false)
        held.on = false
        await h.runFor(65)
        #expect(stub.count(.stationInfo) == 2)
    }
}

final class HeldFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = true
    var on: Bool {
        get { lock.withLock { value } }
        set { lock.withLock { value = newValue } }
    }
}
