import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HearthCore
import Testing
@testable import BrainCore

/// The phone view (ruling R22): for each phase, the snapshot's `phone`, decoded with HearthCore
/// the way the iPhone decodes it, is EQUAL to what the iPhone's own path builds from the same
/// ChargePoint replies — `CpState` from HearthCore's reply functions (`cpWaitlistFrom`,
/// `cpSnoozesFrom`, `cpLocationNow`, `cpFloorsFrom`, as `fetchCpSnapshot` assembles them) and
/// `CpSnapshot` from `fetchCpSnapshot` itself. The golden JSON lives in Fixtures/phone/ for the
/// iPhone lane; `BRAIN_WRITE_PHONE_FIXTURES=1 swift test --filter BrainPhoneViewTests` rewrites it.
@Suite struct BrainPhoneViewTests {
    // MARK: - Phases

    /// One stub phase: the `user_status` reply and the replies that go with it.
    struct Phase: Sendable {
        let fixture: String
        let status: String
        var allowance: String?
        var autoOn = false
    }

    static let start = Int(t0.timeIntervalSince1970) - 60
    /// The waitlist covers the saved site's two chargers (`LocationTests.nearby`).
    static let stations = #""stations":[{"deviceId":101,"name":"MG MG1 P1"},{"deviceId":102,"name":"MG MG1 P2"}]"#
    /// The offer token: never in a snapshot.
    static let token = "offer-token-SECRET"

    static func status(_ state: String) -> String {
        #"{"user_status":{"waitlist":{"state":{\#(state)},\#(stations)}}}"#
    }

    static func held(_ phase: String, token: Bool = true) -> String {
        status(#""state":"\#(phase)","startTimeUTC":\#(start),"duration":1200,"deviceId":102,"portNo":1"#
            + (token ? #","token":"\#(Self.token)""# : ""))
    }

    static func allowance(_ left: Int) -> String {
        #"{"response":{"remainingSnoozeCount":\#(left),"token":"\#(token)"}}"#
    }

    static let phases: [Phase] = [
        Phase(fixture: "not-queued", status: StubBodies.idle),
        Phase(fixture: "waiting-3", status: status(#""state":"WAITING","autoSnooze":false"#), autoOn: true),
        Phase(fixture: "accept-pending", status: held("ACCEPT_PENDING"), allowance: allowance(1)),
        Phase(fixture: "pending-plug-in", status: held("PENDING_PLUG_IN"), allowance: allowance(0)),
        Phase(fixture: "pass", status: status(#""state":"PASS","startTimeUTC":\#(start),"duration":900,"autoSnooze":false"#)),
        Phase(fixture: "charging-fault", status: held("CHARGING_FAULT", token: false)),
    ]

    // MARK: - The brain's side

    /// What the brain served for a phase: the snapshot JSON and the runtime's saved location.
    struct Served {
        let json: String
        let phone: [String: Any]
        let location: CpLocation
        let observedAt: Date
        let stub: StubChargePoint
    }

    static func stub(_ phase: Phase) -> StubChargePoint {
        let stub = StubChargePoint()
        stub.setDefault(.stations, .http(200, body: LocationTests.nearby))
        stub.setDefault(.userStatus, .http(200, body: phase.status))
        if let allowance = phase.allowance { stub.setDefault(.snoozeDetail, .http(200, body: allowance)) }
        return stub
    }

    /// Boots, saves the first site a search offers, starts a run and lets the next map read go.
    /// The caller cleans the harness up.
    static func prepare(_ phase: Phase, stub: StubChargePoint) async throws -> RuntimeHarness {
        let h = try await RuntimeHarness.make(stub: stub)
        await h.runtime.tick()
        guard case .found(let offers) = await h.runtime.discoverLocations(lat: 37.4, lon: -122.03),
              let first = offers.first else { throw PhoneTestError.noLocation }
        _ = try await h.runtime.changeSettings(SettingsChange(location: .offered(id: first.id), acceptMode: nil,
                                                              alerts: nil))
        try await h.runtime.saveRun(RunRecord(run: CpRun(armed: phase.autoOn), startedAt: t0, source: "dashboard",
                                              device: "dashboard"))
        h.clock.advance(ReadPolicy.mapEvery)
        await h.runtime.tick()
        return h
    }

    static func serve(_ phase: Phase) async throws -> Served {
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

    /// The state the iPhone builds from these replies, with HearthCore's reply functions in the
    /// order `fetchCpSnapshot` uses them.
    static func iPhoneState(_ phase: Phase, location: CpLocation) -> CpState {
        var waitlist = cpWaitlistFrom(phase.status, nil)
        if case .inLine = waitlist { waitlist = cpWaitlistFrom(phase.status, StubBodies.inline) }
        var snoozesLeft: Int?
        if case let .inLine(_, state, _, _, _) = waitlist, BrainPhone.allowancePhases.contains(state),
           cpOfferToken(phase.status) != nil {
            snoozesLeft = cpSnoozesFrom(phase.allowance)
        }
        let stations = cpStationsFrom(LocationTests.nearby)
        let now = stations.contains(where: { location.deviceIds.contains($0.deviceId) })
            ? cpLocationNow(location, stations) : nil
        return CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false, joinExpired: false),
                       location: location, now: now, waitlist: waitlist, charging: nil, autoOn: phase.autoOn,
                       floors: cpFloorsFrom(location, stations), snoozesLeft: snoozesLeft)
    }

    /// The display the iPhone's own fetch draws from the same replies.
    static func iPhoneDisplay(_ phase: Phase, location: CpLocation, at now: Date) async -> CpSnapshot {
        let stub = stub(phase)
        let session = CpSession(token: "iphone-token-SECRET", userId: StubAccount.userId, email: StubAccount.email)
        return await fetchCpSnapshot(session, location: location, autoOn: phase.autoOn, now: now,
                                     client: CpClient(token: session.token, userId: session.userId,
                                                      transport: stub.transport))
    }

    static func fixtureURL(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("Fixtures/phone/\(name).json")
    }

    // MARK: - Golden

    @Test(arguments: phases.map(\.fixture))
    func thePhoneViewIsWhatTheIPhoneBuildsFromTheSameReplies(_ name: String) async throws {
        let phase = try #require(Self.phases.first { $0.fixture == name })
        let served = try await Self.serve(phase)
        let data = try JSONSerialization.data(withJSONObject: served.phone)
        let phone = try Self.decode(data)
        #expect(phone.version == BrainPhoneView.version)
        #expect(Set(served.phone.keys) == ["version", "state", "display", "observedAt"])
        #expect(phone.observedAt == served.observedAt)
        let state = Self.iPhoneState(phase, location: served.location)
        #expect(phone.state == state)
        let display = await Self.iPhoneDisplay(phase, location: served.location, at: served.observedAt)
        #expect(phone.display == display)
        // The reference state is the one the iPhone's fetch drew.
        #expect(cpSnapshot(state, email: StubAccount.email, checkedAt: display.checkedAt, now: served.observedAt)
            == display)
        // The brain made the iPhone's reads: the snoozes left only while offered or held, and
        // the plug counts at the saved site.
        #expect(served.stub.count(.snoozeDetail) == (phase.allowance == nil ? 0 : 2))
        #expect(served.stub.count(.stations) == 2, "the search, then one plug-count read with the run active")
    }

    /// The phase words and numbers the golden fixtures must show (a guard on the fixtures, so a
    /// stub that maps to nothing cannot pass by being equal on both sides).
    @Test func eachPhaseShowsItsOwnState() async throws {
        var seen: [String: CpSnapshot] = [:]
        for phase in Self.phases {
            let served = try await Self.serve(phase)
            seen[phase.fixture] = try Self.decode(JSONSerialization.data(withJSONObject: served.phone)).display
        }
        #expect(seen["not-queued"]?.plugsFree == "1 of 2 free")
        #expect(seen["not-queued"]?.floors == [CpFloor(level: "P1", free: 1, total: 1),
                                                CpFloor(level: "P2", free: 0, total: 1)])
        #expect(seen["waiting-3"]?.bigAnswer == "#3")
        #expect(seen["waiting-3"]?.autoOn == true)
        #expect(seen["accept-pending"]?.railHeadline == "You're up")
        #expect(seen["accept-pending"]?.goTo == "MG1 P2")
        #expect(seen["accept-pending"]?.deadline == Date(timeIntervalSince1970: TimeInterval(Self.start + 1200)))
        #expect(seen["accept-pending"]?.keys.map(\.command) == ["accept", "snooze"])
        #expect(seen["pending-plug-in"]?.railHeadline == "On hold")
        #expect(seen["pending-plug-in"]?.railNotes == ["No snoozes left"])
        #expect(seen["pass"]?.railHeadline == "Snoozed")
        #expect(seen["charging-fault"]?.railHeadline == "Not charging")
        #expect(seen["charging-fault"]?.keys.map(\.command) == ["still", "done"])
    }

    /// The committed fixtures (what the iPhone lane copies) are the brain's output: they decode
    /// with HearthCore into the iPhone's own state, and — where this process formats times as
    /// the fixtures were written — into its own display too.
    @Test(arguments: phases.map(\.fixture))
    func theCommittedFixtureMatchesTheIPhonePath(_ name: String) async throws {
        let phase = try #require(Self.phases.first { $0.fixture == name })
        if ProcessInfo.processInfo.environment["BRAIN_WRITE_PHONE_FIXTURES"] == "1" {
            try await Self.writeFixture(phase)
        }
        let fixture = try Self.decode(Data(contentsOf: Self.fixtureURL(name)))
        #expect(fixture.version == 1)
        let location = try #require(fixture.state.location)
        #expect(fixture.state == Self.iPhoneState(phase, location: location))
        guard fixture.display.checkedAt == HearthTimeFormatter.shortTime(fixture.observedAt) else { return }
        let display = await Self.iPhoneDisplay(phase, location: location, at: fixture.observedAt)
        #expect(fixture.display == display)
    }

    static func writeFixture(_ phase: Phase) async throws {
        let h = try await prepare(phase, stub: stub(phase))
        defer { h.cleanup() }
        let url = fixtureURL(phase.fixture)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (try await phoneJSON(h) + Data("\n".utf8)).write(to: url)
    }

    // MARK: - Lifecycle and secrets

    @Test func phoneIsNullUntilTheFirstReadAndTheSnapshotCarriesNoSecret() async throws {
        let phase = Self.phases[2]
        let h = try await RuntimeHarness.make(stub: Self.stub(phase))
        defer { h.cleanup() }
        let empty = try await Self.snapshotJSON(h)
        let before = try #require(try JSONSerialization.jsonObject(with: Data(empty.utf8)) as? [String: Any])
        #expect(before["phone"] is NSNull)
        #expect(before["target"] is NSNull)
        let served = try await Self.serve(phase)
        for secret in [StubAccount.password, StubAccount.email, Self.token, "SECRET"] {
            #expect(!served.json.contains(secret), "\(secret)")
        }
        #expect(served.json.contains(#""accountName":"person""#), "only the email's local part names the account")
    }

    @Test func aFailedMapReadKeepsTheLastViewMarkedStale() async throws {
        let phase = Self.phases[1]
        let stub = Self.stub(phase)
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }
        await h.runtime.tick()
        let first = try #require(await h.runtime.snapshot().phone)
        #expect(first.display.stale == false)
        stub.setDefault(.userStatus, .http(500, body: "{}"))
        h.clock.advance(ReadPolicy.mapEvery)
        await h.runtime.tick()
        let kept = try #require(await h.runtime.snapshot().phone)
        #expect(kept.display.stale)
        #expect(kept.state == first.state)
        #expect(kept.observedAt == first.observedAt)
    }

    @Test func plugCountsAreReadOnlyWhileARunIsActive() async throws {
        let stub = Self.stub(Self.phases[0])
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }
        await h.runtime.tick()
        guard case .found(let offers) = await h.runtime.discoverLocations(lat: 37.4, lon: -122.03),
              let first = offers.first else { throw PhoneTestError.noLocation }
        _ = try await h.runtime.changeSettings(SettingsChange(location: .offered(id: first.id), acceptMode: nil,
                                                              alerts: nil))
        h.clock.advance(ReadPolicy.mapEvery)
        await h.runtime.tick()
        #expect(stub.count(.stations) == 1, "the search only")
        let phone = try #require(await h.runtime.snapshot().phone)
        #expect(phone.state.now == nil)
        #expect(phone.display.bigAnswer == "—")
    }

    // MARK: - Target

    /// The snapshot's `target` names the entry the preflight reads, and the command validator takes it.
    @Test(arguments: ["accept-pending", "pending-plug-in", "pass", "charging-fault", "waiting-3"])
    func theTargetRoundTripsThroughTheCommandValidator(_ name: String) async throws {
        let phase = try #require(Self.phases.first { $0.fixture == name })
        let served = try await Self.serve(phase)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(served.json.utf8)) as? [String: Any])
        let raw = try #require(object["target"] as? [String: Any])
        #expect(Set(raw.keys) == ["phase", "stationIds", "deviceId"])
        let (target, problem) = APIInput.commandTarget(raw, kind: .accept)
        #expect(problem == nil)
        let parsed = try #require(target)
        let preflight = try cpOwnedObservation(statusJson: phase.status)
        #expect(parsed.matches(preflight.identity))
        #expect(parsed.phase == preflight.identity.phase)
        #expect(parsed.stationIds == [101, 102])
        #expect(parsed.deviceId == (name == "waiting-3" || name == "pass" ? nil : 102))
        if parsed.deviceId == nil { #expect(raw["deviceId"] is NSNull) }
        // Another offer does not match it.
        let other = try cpOwnedObservation(statusJson: Self.held("ACCEPT_PENDING").replacingOccurrences(
            of: #""deviceId":102,"portNo""#, with: #""deviceId":101,"portNo""#))
        if name != "waiting-3", name != "pass" { #expect(!parsed.matches(other.identity)) }
    }

    @Test func nothingActionableHasNoTarget() async throws {
        let served = try await Self.serve(Self.phases[0])
        let object = try #require(try JSONSerialization.jsonObject(with: Data(served.json.utf8)) as? [String: Any])
        #expect(object["target"] is NSNull)
    }

    @Test func aTargetNamingNoPartIsStillRefused() {
        let both: [String: Any] = ["phase": "ACCEPT_PENDING", "stationIds": NSNull(), "deviceId": NSNull()]
        #expect(APIInput.commandTarget(both, kind: .accept).problem == APIInput.targetRule)
        let device: [String: Any] = ["phase": "ACCEPT_PENDING", "stationIds": NSNull(), "deviceId": 102]
        #expect(APIInput.commandTarget(device, kind: .accept).value == CommandTarget(phase: "ACCEPT_PENDING",
                                                                                     deviceId: 102))
    }

    @Test func aTargetTooWideForACommandNamesTheChargerOnly() throws {
        let ids = (1...51).map { #"{"deviceId":\#($0),"name":"MG MG\#($0) P1"}"# }.joined(separator: ",")
        let wide = #"{"user_status":{"waitlist":{"state":{"state":"ACCEPT_PENDING","startTimeUTC":\#(Self.start),"#
            + #""duration":1200,"deviceId":7,"portNo":1},"stations":[\#(ids)]}}}"#
        let reading = try BrainPhone.reading(statusJson: wide, replies: .init(), location: nil, at: t0)
        #expect(BrainPhone.target(reading) == CommandTarget(phase: "ACCEPT_PENDING", deviceId: 7))
        let waiting = #"{"user_status":{"waitlist":{"state":{"state":"WAITING"},"stations":[\#(ids)]}}}"#
        #expect(BrainPhone.target(try BrainPhone.reading(statusJson: waiting, replies: .init(), location: nil,
                                                         at: t0)) == nil)
    }
}

enum PhoneTestError: Error { case noLocation }
