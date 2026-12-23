import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore
import Testing
@testable import BrainCore

// The phone view's stub phases, the brain's side (the runtime driven end to end) and the
// iPhone's side (HearthCore's own store: `CpStateStore` → `CpStoreSnapshot.displaySnapshot`).

enum PhoneTestError: Error { case noLocation, noRead }

/// One stub phase: the `user_status` reply and the replies that go with it.
struct PhonePhase: Sendable {
    let fixture: String
    let status: String
    var allowance: String?
    var charging: String?
    var autoOn = false
    /// The run has spent its pass: the brain's run sees the `PASS` reading (`cpTrackPhase`), as
    /// the iPhone's own run has after its snooze, so both show 0 snoozes left (`cpViewState`).
    var passSpent = false
}

enum PhoneStub {
    static let start = Int(t0.timeIntervalSince1970) - 60
    /// The waitlist covers the saved site's two chargers (`LocationTests.nearby`).
    static let stations = #""stations":[{"deviceId":101,"name":"MG MG1 P1"},{"deviceId":102,"name":"MG MG1 P2"}]"#
    /// The offer token: never in a snapshot.
    static let token = "offer-token-SECRET"
    static let sessionId: Int64 = 5_550_001

    static func status(_ state: String) -> String {
        #"{"user_status":{"waitlist":{"state":{\#(state)},\#(stations)}}}"#
    }

    static func held(_ phase: String, token: Bool = true, device: Int = 102) -> String {
        status(#""state":"\#(phase)","startTimeUTC":\#(start),"duration":1200,"deviceId":\#(device),"portNo":1"#
            + (token ? #","token":"\#(Self.token)""# : ""))
    }

    static func allowance(_ left: Int) -> String {
        #"{"response":{"remainingSnoozeCount":\#(left),"token":"\#(token)"}}"#
    }

    static let chargingStatus = #"{"user_status":{"charging":{"state":"in_use","sessionId":\#(sessionId)}}}"#
    static let chargingDetail = #"{"charging_status":{"session_id":\#(sessionId),"power_kw":6.6,"energy_kwh":4.5,"#
        + #""session_time":2460000,"stop_charge_supported":true,"enable_stop_charging":true,"miles_added":15.5,"#
        + #""vehicle_info":{"make":"Kia","model":"EV6"},"device_name":"MG - 29 P3"}}"#

    static let phases: [PhonePhase] = [
        PhonePhase(fixture: "not-queued", status: StubBodies.idle),
        PhonePhase(fixture: "waiting-3", status: status(#""state":"WAITING","autoSnooze":false"#), autoOn: true),
        PhonePhase(fixture: "accept-pending", status: held("ACCEPT_PENDING"), allowance: allowance(1)),
        PhonePhase(fixture: "pending-plug-in", status: held("PENDING_PLUG_IN"), allowance: allowance(0)),
        PhonePhase(fixture: "pass", status: status(#""state":"PASS","startTimeUTC":\#(start),"duration":900,"autoSnooze":false"#),
                   passSpent: true),
        PhonePhase(fixture: "charging-fault", status: held("CHARGING_FAULT", token: false)),
        PhonePhase(fixture: "charging", status: chargingStatus, charging: chargingDetail),
    ]

    /// A live session beside a still-need-to-charge prompt (CHARGING_FAULT): not a golden phase.
    static let chargingPrompt = PhonePhase(
        fixture: "charging-prompt",
        status: #"{"user_status":{"charging":{"state":"in_use","sessionId":\#(sessionId)},"waitlist":{"state":{"#
            + #""state":"CHARGING_FAULT","startTimeUTC":\#(start),"duration":1200,"deviceId":102,"portNo":1,"#
            + #""token":"prompt-token"},\#(stations)}}}"#,
        charging: chargingDetail)

    static func phase(_ name: String) throws -> PhonePhase {
        try #require((phases + [chargingPrompt]).first { $0.fixture == name })
    }

    static func stub(_ phase: PhonePhase) -> StubChargePoint {
        let stub = StubChargePoint()
        stub.setDefault(.stations, .http(200, body: LocationTests.nearby))
        stub.setDefault(.userStatus, .http(200, body: phase.status))
        if let allowance = phase.allowance { stub.setDefault(.snoozeDetail, .http(200, body: allowance)) }
        if let charging = phase.charging { stub.setDefault(.chargingDetail, .http(200, body: charging)) }
        return stub
    }

    // MARK: - The brain's side

    /// What the brain served for a phase.
    struct Served {
        let json: String
        let phone: [String: Any]
        let location: CpLocation
        let observedAt: Date
        let stub: StubChargePoint
    }

    /// Boots, saves the first site a search offers, starts a run and lets the next map read go.
    /// The caller cleans the harness up.
    static func prepare(_ phase: PhonePhase, stub: StubChargePoint, run: Bool = true,
                        record: CpRun? = nil) async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.make(stub: stub)
        await h.runtime.tick()
        guard case .found(let offers) = await h.runtime.discoverLocations(lat: 37.4, lon: -122.03),
              let first = offers.first else { throw PhoneTestError.noLocation }
        _ = try await h.runtime.changeSettings(SettingsChange(location: .offered(id: first.id), acceptMode: nil,
                                                              alerts: nil))
        if run {
            try await h.runtime.saveRun(RunRecord(run: record ?? CpRun(armed: phase.autoOn), startedAt: t0,
                                                  source: "dashboard", device: "dashboard"))
        }
        h.clock.advance(ReadPolicy.mapEvery)
        await h.runtime.tick()
        return h
    }

    static func serve(_ phase: PhonePhase) async throws -> Served {
        let stub = stub(phase)
        let h = try await prepare(phase, stub: stub)
        defer { h.cleanup() }
        let json = try await snapshotJSON(h)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        let location = try #require(await h.runtime.settings.location)
        return Served(json: json, phone: try #require(object["phone"] as? [String: Any]), location: location,
                      observedAt: h.clock.now(), stub: stub)
    }

    static func snapshotJSON(_ h: RuntimeHarness) async throws -> String {
        let data = try BrainJSON.encoder(timeZone: losAngeles).encode(SnapshotJSON(dto: await h.runtime.snapshot()))
        return String(decoding: data, as: UTF8.self)
    }

    static func snapshotObject(_ h: RuntimeHarness) async throws -> [String: Any] {
        try #require(try JSONSerialization.jsonObject(with: Data(try await snapshotJSON(h).utf8)) as? [String: Any])
    }

    /// The `phone` value alone, as the snapshot encodes it (pretty, for the fixture files).
    static func phoneJSON(_ h: RuntimeHarness) async throws -> Data {
        let view = try #require(await h.runtime.snapshot().phone)
        let encoder = BrainJSON.encoder(timeZone: losAngeles)
        encoder.outputFormatting.insert(.prettyPrinted)
        return try encoder.encode(PhoneJSON(view: view))
    }

    // MARK: - The iPhone's side

    /// `phone`, decoded on the iPhone with HearthCore's own types and an ISO-8601 date decoder.
    struct PhoneWire: Decodable {
        let version: Int
        let state: CpState
        let display: CpSnapshot
        let observedAt: Date
    }

    static func decode(_ data: Data) throws -> PhoneWire {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(PhoneWire.self, from: data)
    }

    /// The observation the iPhone's owned read (`CpOwnedRuntime.fetch`) makes from these replies:
    /// the place in line while queued, the snoozes left while offered or held, the charging
    /// detail while a session is live, and the station map when it was read.
    static func iPhoneObservation(_ phase: PhonePhase, location: CpLocation, stationsRead: Bool) throws
        -> CpObservation {
        let initial = try cpOwnedObservation(statusJson: phase.status)
        let inline = initial.identity.queued ? StubBodies.inline : nil
        let token = initial.identity.token
        let allowance = token != nil && BrainPhone.allowancePhases.contains(initial.identity.phase)
            ? phase.allowance : nil
        var available: CpNow?
        var floors: [CpFloor] = []
        if stationsRead {
            let stations = try cpOwnedStations(LocationTests.nearby)
            if stations.contains(where: { location.deviceIds.contains($0.deviceId) }) {
                available = cpLocationNow(location, stations)
            }
            floors = cpFloorsFrom(location, stations)
        }
        return try cpOwnedObservation(statusJson: phase.status, inlineJson: inline,
            details: CpDetailEvidence(allowanceToken: token, allowanceJson: allowance,
                                      chargingSessionID: initial.identity.sessionID, chargingJson: phase.charging),
            availability: available, floors: floors)
    }

    /// What the app renders from that observation: HearthCore's own store, committed the way the
    /// iPhone commits a read, then `viewState` and `displaySnapshot` (the render origin, the
    /// app's own button nonces, is left out).
    static func iPhonePath(_ phase: PhonePhase, location: CpLocation, stationsRead: Bool, at now: Date) throws
        -> (state: CpState, display: CpSnapshot) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("phone-iphone-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = CpStateStore(directory: dir)
        let session = CpSession(token: "iphone-token-SECRET", userId: StubAccount.userId, email: StubAccount.email,
                                renewedAt: 1)
        var run = phase.autoOn ? CpRun(armed: true, startedAt: 1) : CpRun()
        run.snoozeUsed = phase.passSpent
        let boot = try store.bootstrap(legacy: CpLegacyState(session: session, location: location,
                                                             runWire: cpRunToWire(run)), now: now)
        guard let owner = try store.beginRead(expected: boot.context, now: now) else { throw PhoneTestError.noRead }
        let observation = try iPhoneObservation(phase, location: location, stationsRead: stationsRead)
        _ = try store.commitObservation(owner: owner, observation: observation, observedAt: now, now: now)
        let snapshot = try store.snapshot(now: now)
        // A phone at home words its times in the home's zone, the harness's own (QA-90).
        var display = try HearthTimeFormatter.$zone.withValue(losAngeles) { try snapshot.displaySnapshot(now: now) }
        display.origin = nil
        return (try snapshot.viewState, display)
    }

    /// Whether the brain reads the plug counts for this phase (the run is active): only in line,
    /// where the card shows floors (0.2.12: not in line, only an owner's check reads them).
    static func stationsRead(_ phase: PhonePhase) throws -> Bool {
        BrainPhone.runReadsPlugs(try cpOwnedObservation(statusJson: phase.status))
    }

    static func fixtureURL(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone/\(name).json")
    }
}
