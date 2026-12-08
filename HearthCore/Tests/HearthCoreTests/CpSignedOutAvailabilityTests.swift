import Foundation
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import HearthCore
import HearthCoreTestSupport

/// Signed out, or signed in but unable to join, the card still shows how many plugs are free at
/// the saved site (Android keeps the site's floors beside its "Sign in"). ChargePoint's station
/// map answers without any session, so the counts stay live; the card still asks for a sign-in.
final class CpSignedOutAvailabilityTests: XCTestCase {
    private static let instant = Date(timeIntervalSince1970: 200_000)
    private static let nowMs: Int64 = 200_000_000
    private let now = CpSignedOutAvailabilityTests.instant

    /// Two chargers of the fixture site: device 1 on P2 (1 free, 1 in use), device 2 on P3 (2 free).
    static let stations = """
    {"map_data":{"stations":[
      {"device_id":1,"lat":0.5,"lon":0.5,"name1":"MG","name2":"MG-1 P2","ports":[{"status":"available"},{"status":"in_use"}]},
      {"device_id":2,"lat":0.5,"lon":0.6,"name1":"MG","name2":"MG-2 P3","ports":[{"status":"available"},{"status":"available"}]},
      {"device_id":9,"lat":0.7,"lon":0.7,"name1":"Elsewhere","name2":"EL-9 P1","ports":[{"status":"available"}]}
    ]}}
    """
    static let floors = [CpFloor(level: "P2", free: 1, total: 2), CpFloor(level: "P3", free: 2, total: 2)]

    private enum Signed { case never, expired, joinExpired, signedIn }

    private func configured(_ signed: Signed, location: CpLocation? = CpStoreFixture.location) throws -> (CpStateStore, URL) {
        let directory = try CpStoreFixture.directory(self)
        let store = CpStateStore(directory: directory)
        var session = signed == .never ? CpSession() : CpStoreFixture.session
        session.renewedAt = Self.nowMs - 60 * 60 * 1000
        session.expired = signed == .expired
        session.joinExpired = signed == .joinExpired
        _ = try store.bootstrap(legacy: CpLegacyState(session: session, location: location, runWire: "0|0|0|7|0|||"), now: now)
        return (store, directory)
    }

    private func runtime(_ store: CpStateStore, _ directory: URL, _ transport: CpScriptedTransport,
                         at instant: Date? = nil) -> CpOwnedRuntime {
        let clock = instant ?? now
        return CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { clock })
    }

    /// Site counts of two chargers (four plugs), `free` of them free, read at `at` for `site`.
    private func counts(_ at: Date, free: Int, site: String) -> CpPublicAvailability {
        CpPublicAvailability(observedAt: at, selectionRevision: site, floors: [],
                             free: free, inUse: 4 - free, offline: 0, stations: 2)
    }

    private func transport() -> CpScriptedTransport {
        let value = CpScriptedTransport()
        value.stationsBody = Self.stations
        return value
    }

    // MARK: - The request

    func testThePublicMapRequestCarriesNoSessionAndNoAccount() throws {
        let bounds = CpBounds(swLat: 1, swLon: 2, neLat: 3, neLon: 4)
        let request = try cpPublicStationsRequest(bounds)
        XCTAssertEqual(request.url?.absoluteString, CpClient.MAP + "v2")
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertFalse(request.httpShouldHandleCookies)
        XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
        XCTAssertNil(request.value(forHTTPHeaderField: "cp-session-token"))
        let body = try XCTUnwrap(request.httpBody.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Any] })
        XCTAssertNil(body["user_id"], "No account is named")
        XCTAssertNil(body["user_status"])
        let map = try XCTUnwrap(body["map_data"] as? [String: Any])
        XCTAssertEqual(map["sw_lat"] as? Double, 1); XCTAssertEqual(map["sw_lon"] as? Double, 2)
        XCTAssertEqual(map["ne_lat"] as? Double, 3); XCTAssertEqual(map["ne_lon"] as? Double, 4)
    }

    // MARK: - What the card shows

    func testAnExpiredSessionTriesItsOwnReadThenTheMapWithoutIt() async throws {
        let (store, directory) = try configured(.expired)
        let transport = transport()
        transport.failures["status"] = .status(401)
        let display = try await runtime(store, directory, transport).refresh()
        XCTAssertEqual(transport.sent, ["status", "stations"])
        XCTAssertEqual(transport.sentWithoutSession, ["stations"], "The kept cookie never goes to the public read")
        XCTAssertEqual(display.bigAnswer, "Sign in")
        XCTAssertEqual(display.actionLabel, "Sign in")
        XCTAssertEqual(display.floors, Self.floors)
        XCTAssertEqual(display.plugsFree, "3 of 4 free")
        XCTAssertEqual(display.checkedAt, cpClockString(now))
        XCTAssertTrue(display.keys.isEmpty, "Nothing to join or leave without a sign-in")
    }

    func testSigningOutForgetsTheSiteSoNothingIsRead() async throws {
        let (store, directory) = try configured(.never)
        XCTAssertNil(try store.snapshot(now: now).location, "A signed-out store keeps no site")
        let transport = transport()
        _ = try await runtime(store, directory, transport).refresh()
        XCTAssertEqual(transport.sent, [])
    }

    func testCantJoinShowsTheFloorsItsOwnReadJustSaw() async throws {
        let (store, directory) = try configured(.joinExpired)
        let transport = transport()
        transport.failures["profile"] = .status(401)
        let display = try await runtime(store, directory, transport).refresh()
        XCTAssertEqual(transport.sentWithoutSession, [], "The signed-in read already has the counts")
        XCTAssertEqual(display.bigAnswer, "Sign in")
        XCTAssertEqual(display.floors, Self.floors)
        XCTAssertEqual(display.plugsFree, "3 of 4 free")
    }

    func testSignedInSendsNoPublicRead() async throws {
        let (store, directory) = try configured(.signedIn)
        let transport = transport()
        let display = try await runtime(store, directory, transport).refresh()
        XCTAssertEqual(transport.sentWithoutSession, [])
        XCTAssertEqual(display.actionLabel, "Join")
        XCTAssertEqual(display.floors, Self.floors)
    }

    func testAFailedPublicReadLeavesJustTheSignIn() async throws {
        for failure in [CpScriptedFailure.offline, .status(500)] {
            let (store, directory) = try configured(.expired)
            let transport = transport()
            transport.failures["status"] = .status(401)
            transport.failures["stations"] = failure
            let display = try await runtime(store, directory, transport).refresh()
            XCTAssertEqual(display.bigAnswer, "Sign in", "\(failure)")
            XCTAssertEqual(display.floors, [], "\(failure)")
            XCTAssertNil(display.plugsFree, "\(failure)")
        }
    }

    func testAReplyWithoutTheSitesChargersIsNotShown() async throws {
        let (store, directory) = try configured(.expired)
        let transport = CpScriptedTransport()
        transport.failures["status"] = .status(401)
        transport.stationsBody = #"{"map_data":{"stations":[{"device_id":9,"lat":0.7,"lon":0.7,"name2":"EL-9 P1","ports":[{"status":"available"}]}]}}"#
        let display = try await runtime(store, directory, transport).refresh()
        XCTAssertEqual(display.floors, [])
        XCTAssertNil(display.plugsFree)
    }

    func testOldCountsAreNotShownAsCurrent() async throws {
        let (store, directory) = try configured(.expired)
        let transport = transport()
        transport.failures["status"] = .status(401)
        _ = try await runtime(store, directory, transport).refresh()
        let later = now.addingTimeInterval(CP_PLACE_STALE_SECONDS + 1)
        let display = try store.snapshot(now: later).displaySnapshot(now: later)
        XCTAssertEqual(display.floors, [])
        XCTAssertNil(display.plugsFree)
        XCTAssertEqual(display.bigAnswer, "Sign in")
    }

    func testCountsForAnotherSiteAreNeverShown() throws {
        let (store, _) = try configured(.expired)
        let stale = CpPublicAvailability(observedAt: now, selectionRevision: UUID().uuidString,
                                         floors: Self.floors, free: 3, inUse: 1, offline: 0, stations: 2)
        XCTAssertEqual(try store.recordPublicAvailability(stale), .siteChanged)
        XCTAssertNil(try store.snapshot(now: now).publicAvailability)
        let current = CpPublicAvailability(observedAt: now, selectionRevision: try store.snapshot(now: now).context.selectionRevision,
                                           floors: Self.floors, free: 3, inUse: 1, offline: 0, stations: 2)
        XCTAssertEqual(try store.recordPublicAvailability(current), .kept)
        XCTAssertEqual(try store.snapshot(now: now).publicAvailability, current)
    }

    // MARK: - Overlapping reads (app, widget, background refresh)

    /// The app and the widget read the public map at once, outside the request gate. The read that
    /// was asked first answers last; its older counts must not replace the newer ones as if fresh.
    func testAnOlderMapReplyLandingLastKeepsTheNewerCounts() async throws {
        let (store, directory) = try configured(.expired)
        let started = now, later = now.addingTimeInterval(30), landed = now.addingTimeInterval(60)
        // The first read: asked at `started`, it sees every plug in use and answers at `landed`.
        let slow = CpHeldStationsTransport(stations: #"{"map_data":{"stations":[{"device_id":1,"lat":0.5,"lon":0.5,"name2":"MG-1 P2","ports":[{"status":"in_use"},{"status":"in_use"}]},{"device_id":2,"lat":0.5,"lon":0.6,"name2":"MG-2 P3","ports":[{"status":"in_use"},{"status":"in_use"}]}]}}"#)
        let slowClock = CpTestClock(started)
        let slowRuntime = CpOwnedRuntime(store: store, directory: directory, transport: slow, now: { slowClock.value })
        let first = Task { try await slowRuntime.refresh() }
        await slow.waitUntilStationsStarted()
        // The second read: asked and answered at `later`, while the first is still out.
        let fast = transport()
        fast.failures["status"] = .status(401)
        _ = try await runtime(store, directory, fast, at: later).refresh()
        slowClock.value = landed
        slow.releaseStations()
        _ = try await first.value

        let kept = try XCTUnwrap(try store.snapshot(now: landed).publicAvailability)
        XCTAssertEqual(kept.observedAt, later, "The newer read's counts stay")
        let display = try store.snapshot(now: landed).displaySnapshot(now: landed)
        XCTAssertEqual(display.plugsFree, "3 of 4 free")
        XCTAssertEqual(display.floors, Self.floors)
        XCTAssertEqual(display.checkedAt, cpClockString(later))
    }

    /// A map read is stamped when it was asked, so a reply that answers late is not dressed as new.
    func testAMapReadIsStampedWhenItWasAsked() async throws {
        let (store, directory) = try configured(.expired)
        let slow = CpHeldStationsTransport(stations: Self.stations)
        let clock = CpTestClock(now)
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: slow, now: { clock.value })
        let read = Task { try await runtime.refresh() }
        await slow.waitUntilStationsStarted()
        clock.value = now.addingTimeInterval(15)
        slow.releaseStations()
        _ = try await read.value
        XCTAssertEqual(try store.snapshot(now: clock.value).publicAvailability?.observedAt, now)
    }

    func testTheStoreKeepsOnlyTheNewestCountsForTheSite() throws {
        let (store, _) = try configured(.expired)
        let site = try store.snapshot(now: now).context.selectionRevision
        func counts(_ at: Date, free: Int) -> CpPublicAvailability { self.counts(at, free: free, site: site) }
        let newer = counts(now, free: 3)
        XCTAssertEqual(try store.recordPublicAvailability(newer, now: now), .kept)
        XCTAssertEqual(try store.recordPublicAvailability(counts(now.addingTimeInterval(-1), free: 0), now: now),
                       .newerKept, "An older read is refused")
        XCTAssertEqual(try store.snapshot(now: now).publicAvailability, newer)
        let same = counts(now, free: 2)
        XCTAssertEqual(try store.recordPublicAvailability(same, now: now), .kept,
                       "A read asked at the same instant may replace it")
        let next = counts(now.addingTimeInterval(1), free: 1)
        XCTAssertEqual(try store.recordPublicAvailability(next, now: now.addingTimeInterval(1)), .kept)
        XCTAssertEqual(try store.snapshot(now: now).publicAvailability, next)
    }

    /// Counts kept for the site before it was changed are never shown, so they never block the new
    /// site's first counts, even ones asked earlier than them.
    func testCountsKeptForAnotherSiteNeverBlockANewRead() throws {
        let (store, _) = try configured(.expired)
        let before = try store.snapshot(now: now)
        let firstSite = before.context.selectionRevision
        let laterAt = now.addingTimeInterval(10), earlierAt = now.addingTimeInterval(5)
        XCTAssertEqual(try store.recordPublicAvailability(counts(laterAt, free: 0, site: firstSite), now: laterAt), .kept)
        let changed = try XCTUnwrap(store.edit(expected: before.settingsOrigin,
                                               edit: .location(CpStoreFixture.otherLocation), now: laterAt))
        let secondSite = changed.context.selectionRevision
        XCTAssertNotEqual(secondSite, firstSite)
        let fresh = counts(earlierAt, free: 3, site: secondSite)
        XCTAssertEqual(try store.recordPublicAvailability(fresh, now: laterAt), .kept,
                       "The other site's counts block nothing")
        XCTAssertEqual(try store.snapshot(now: laterAt).publicAvailability, fresh)
        XCTAssertEqual(try store.snapshot(now: laterAt).displaySnapshot(now: laterAt).plugsFree, "3 of 4 free")
    }

    /// The device clock was set back: kept counts stamped in its future cannot block every new read.
    func testCountsStampedInTheFutureDoNotBlockANewRead() throws {
        let (store, _) = try configured(.expired)
        let site = try store.snapshot(now: now).context.selectionRevision
        let future = CpPublicAvailability(observedAt: now.addingTimeInterval(3600), selectionRevision: site,
                                          floors: [], free: 0, inUse: 4, offline: 0, stations: 2)
        XCTAssertEqual(try store.recordPublicAvailability(future, now: future.observedAt), .kept)
        let current = CpPublicAvailability(observedAt: now, selectionRevision: site, floors: Self.floors,
                                           free: 3, inUse: 1, offline: 0, stations: 2)
        XCTAssertEqual(try store.recordPublicAvailability(current, now: now), .kept)
        XCTAssertEqual(try store.snapshot(now: now).publicAvailability, current)
    }
}

/// A clock a test moves by hand, read by a runtime from any task.
final class CpTestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var instant: Date
    init(_ instant: Date) { self.instant = instant }
    var value: Date { get { lock.withLock { instant } } set { lock.withLock { instant = newValue } } }
}

/// The scripted ChargePoint transport (an expired session: its status read is refused) whose
/// public map reply is held until the test releases it, so replies can land in any order.
final class CpHeldStationsTransport: CpOwnedTransport, @unchecked Sendable {
    private let inner = CpScriptedTransport()
    private let lock = NSLock()
    private var started = false, released = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var releaseWaiters: [CheckedContinuation<Void, Never>] = []

    init(stations: String) {
        inner.stationsBody = stations
        inner.failures["status"] = .status(401)
    }

    func prepare(_ request: URLRequest) throws -> any CpPreparedRequest {
        let prepared = try inner.prepare(request)
        guard CpScriptedTransport.kind(request) == "stations" else { return prepared }
        return Held(inner: prepared, owner: self)
    }

    func waitUntilStationsStarted() async {
        await withCheckedContinuation { continuation in
            let ready = lock.withLock { () -> Bool in
                if !started { startWaiters.append(continuation) }
                return started
            }
            if ready { continuation.resume() }
        }
    }

    func releaseStations() {
        let waiters = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            released = true
            defer { releaseWaiters = [] }
            return releaseWaiters
        }
        waiters.forEach { $0.resume() }
    }

    fileprivate func markStarted() {
        let waiters = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            started = true
            defer { startWaiters = [] }
            return startWaiters
        }
        waiters.forEach { $0.resume() }
    }

    fileprivate func waitForRelease() async {
        await withCheckedContinuation { continuation in
            let ready = lock.withLock { () -> Bool in
                if !released { releaseWaiters.append(continuation) }
                return released
            }
            if ready { continuation.resume() }
        }
    }

    private struct Held: CpPreparedRequest {
        let inner: any CpPreparedRequest
        let owner: CpHeldStationsTransport
        func start() { inner.start(); owner.markStarted() }
        func cancel() { inner.cancel() }
        func response() async throws -> (Data, HTTPURLResponse) {
            await owner.waitForRelease()
            return try await inner.response()
        }
    }
}
