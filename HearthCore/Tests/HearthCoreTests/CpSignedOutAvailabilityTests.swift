import Foundation
import XCTest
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
        XCTAssertFalse(try store.recordPublicAvailability(stale))
        XCTAssertNil(try store.snapshot(now: now).publicAvailability)
        let current = CpPublicAvailability(observedAt: now, selectionRevision: try store.snapshot(now: now).context.selectionRevision,
                                           floors: Self.floors, free: 3, inUse: 1, offline: 0, stations: 2)
        XCTAssertTrue(try store.recordPublicAvailability(current))
        XCTAssertEqual(try store.snapshot(now: now).publicAvailability, current)
    }
}
