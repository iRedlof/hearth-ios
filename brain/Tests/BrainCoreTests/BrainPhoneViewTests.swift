import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// The phone view (ruling R22): for each phase, the snapshot's `phone`, decoded with HearthCore
/// the way the iPhone decodes it, is EQUAL to what the app itself renders from the same
/// ChargePoint replies — `viewState` and `displaySnapshot` of HearthCore's own store. The golden
/// JSON lives in Fixtures/phone/ for the iPhone lane;
/// `BRAIN_WRITE_PHONE_FIXTURES=1 swift test --package-path brain --filter BrainPhoneViewTests`
/// rewrites it.
@Suite struct BrainPhoneViewTests {
    typealias S = PhoneStub

    @Test(arguments: S.phases.map(\.fixture))
    func thePhoneViewIsWhatTheAppRendersFromTheSameReplies(_ name: String) async throws {
        let phase = try S.phase(name)
        let served = try await S.serve(phase)
        let phone = try S.decode(JSONSerialization.data(withJSONObject: served.phone))
        #expect(phone.version == BrainPhoneView.version)
        // 0.3.9: a live session also carries its power (`charging`), and its card the session's line.
        let charging = phase.charging != nil
        let keys: Set<String> = ["version", "state", "display", "observedAt", "updatedAt"]
        #expect(Set(served.phone.keys) == keys.union(charging ? ["charging"] : []))
        #expect(phone.observedAt == served.observedAt)
        let stationsRead = try S.stationsRead(phase)
        let app = try S.iPhonePath(phase, location: served.location, stationsRead: stationsRead, at: served.observedAt)
        #expect(phone.state == app.state)
        // The brain's own line (0.3.9) is the one addition to what the app draws.
        var drawn = phone.display
        #expect(drawn.portNote == (charging ? CpPortNote("Charging · 6.6 kW", slowed: false) : nil))
        drawn.portNote = nil
        #expect(drawn == app.display)
        // The brain made the iPhone's reads: the snoozes left only while offered or held, the
        // session's numbers while charging, the plug counts only where the card shows them.
        #expect(served.stub.count(.snoozeDetail) == (phase.allowance == nil ? 0 : 1), "once per offer")
        #expect(served.stub.count(.chargingDetail) == (phase.charging == nil ? 0 : 2))
        #expect(served.stub.count(.stations) == (stationsRead ? 2 : 1), "the search, then the plug counts if shown")
    }

    /// The phase words and numbers the golden fixtures must show (a guard on the fixtures, so a
    /// stub that maps to nothing cannot pass by being equal on both sides).
    @Test func eachPhaseShowsItsOwnState() async throws {
        var seen: [String: CpSnapshot] = [:]
        for phase in S.phases {
            let served = try await S.serve(phase)
            seen[phase.fixture] = try S.decode(JSONSerialization.data(withJSONObject: served.phone)).display
        }
        // Not in line, a run reads no plugs (0.2.12): the counts come from an owner's check only.
        #expect(seen["not-queued"]?.plugsFree == nil)
        #expect(seen["not-queued"]?.floors == [])
        #expect(seen["waiting-3"]?.floors == [CpFloor(level: "P1", free: 1, total: 1),
                                               CpFloor(level: "P2", free: 0, total: 1)])
        #expect(seen["waiting-3"]?.bigAnswer == "#3")
        #expect(seen["waiting-3"]?.autoOn == true)
        #expect(seen["accept-pending"]?.railHeadline == "You're up")
        #expect(seen["accept-pending"]?.goTo == "MG1 P2")
        #expect(seen["accept-pending"]?.deadline == Date(timeIntervalSince1970: TimeInterval(S.start + 1200)))
        #expect(seen["accept-pending"]?.keys.map(\.command) == ["accept", "snooze"])
        #expect(seen["pending-plug-in"]?.railHeadline == "On hold")
        #expect(seen["pending-plug-in"]?.railNotes == ["No snoozes left"])
        #expect(seen["pass"]?.railHeadline == "Snoozed")
        #expect(seen["charging-fault"]?.railHeadline == "Not charging")
        #expect(seen["charging-fault"]?.keys.map(\.command) == ["still", "done"])
        #expect(seen["charging"]?.bigAnswer == "4.5")
        #expect(seen["charging"]?.sub == "6.6 kW now")
        #expect(seen["charging"]?.keys.map(\.command) == ["stop"])
        #expect(seen["charging"]?.stats.map(\.label) == ["Est. distance", "Time elapsed", "Charger"])
    }

    /// An offer whose deadline has passed reads "Time elapsed", as on the app: the shared overlay.
    @Test func anElapsedOfferIsHiddenAsTheAppHidesIt() async throws {
        let phase = try S.phase("accept-pending")
        let stub = S.stub(phase)
        let h = try await S.prepare(phase, stub: stub)
        defer { h.cleanup() }
        let location = try #require(await h.runtime.settings.location)
        let read = h.clock.now()
        h.clock.advance(1200) // past the deadline, with no new read
        let view = try #require(await h.runtime.snapshot().phone)
        #expect(view.display.sub == "Time elapsed")
        // Android's elapsed card: Open app and Leave (parity review A3).
        #expect(view.display.keys == cpElapsedKeys)
        #expect(view.display.deadline == nil)
        // The same kept reading drawn later: only `now` moves.
        let app = try Self.appLater(phase, location: location, read: read, now: h.clock.now())
        #expect(view.display == app.display)
    }

    /// The app's store with a reading committed at `read`, drawn at `now`.
    static func appLater(_ phase: PhonePhase, location: CpLocation, read: Date, now: Date) throws
        -> (state: CpState, display: CpSnapshot) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("phone-later-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = CpStateStore(directory: dir)
        let session = CpSession(token: "iphone-token-SECRET", userId: StubAccount.userId, email: StubAccount.email,
                                renewedAt: 1)
        let boot = try store.bootstrap(legacy: CpLegacyState(session: session, location: location), now: read)
        guard let owner = try store.beginRead(expected: boot.context, now: read) else { throw PhoneTestError.noRead }
        let observation = try S.iPhoneObservation(phase, location: location, stationsRead: false)
        _ = try store.commitObservation(owner: owner, observation: observation, observedAt: read, now: read)
        let snapshot = try store.snapshot(now: now)
        var display = try snapshot.displaySnapshot(now: now)
        display.origin = nil
        return (try snapshot.viewState, display)
    }

    /// The committed fixtures (what the iPhone lane copies) are the brain's output: they decode
    /// with HearthCore into the app's own state, and — where this process formats times as the
    /// fixtures were written — into its own display too.
    @Test(arguments: S.phases.map(\.fixture))
    func theCommittedFixtureMatchesTheAppPath(_ name: String) async throws {
        let phase = try S.phase(name)
        if ProcessInfo.processInfo.environment["BRAIN_WRITE_PHONE_FIXTURES"] == "1" {
            try await Self.writeFixture(phase)
        }
        let fixture = try S.decode(Data(contentsOf: S.fixtureURL(name)))
        #expect(fixture.version == 1)
        let location = try #require(fixture.state.location)
        let app = try S.iPhonePath(phase, location: location, stationsRead: try S.stationsRead(phase),
                                   at: fixture.observedAt)
        #expect(fixture.state == app.state)
        guard fixture.display.checkedAt == HearthTimeFormatter.shortTime(fixture.observedAt) else { return }
        #expect(fixture.display == app.display)
    }

    static func writeFixture(_ phase: PhonePhase) async throws {
        let h = try await S.prepare(phase, stub: S.stub(phase))
        defer { h.cleanup() }
        let url = S.fixtureURL(phase.fixture)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try (try await S.phoneJSON(h) + Data("\n".utf8)).write(to: url)
    }

    // MARK: - Lifecycle and secrets

    @Test func phoneIsNullUntilTheFirstReadAndTheSnapshotCarriesNoSecret() async throws {
        let phase = try S.phase("accept-pending")
        let h = try await RuntimeHarness.make(stub: S.stub(phase))
        defer { h.cleanup() }
        let before = try await S.snapshotObject(h)
        #expect(before["phone"] is NSNull)
        #expect(before["target"] is NSNull)
        let served = try await S.serve(phase)
        for secret in [StubAccount.password, StubAccount.email, S.token, "SECRET"] {
            #expect(!served.json.contains(secret), "\(secret)")
        }
        #expect(served.json.contains(#""accountName":"person""#), "only the email's local part names the account")
    }

    /// The view is the account's own (Codex P2 on #87): after new credentials sign in, the old
    /// account's reading is not shown as this one's; the view is "not read yet" until the new
    /// account's first map read.
    @Test func newCredentialsForgetTheOldAccountsView() async throws {
        let phase = try S.phase("accept-pending")
        let stub = S.stub(phase)
        let h = try await RuntimeHarness.make(stub: stub)
        defer { h.cleanup() }
        await h.runtime.tick()
        #expect(await h.runtime.snapshot().phone != nil)
        try await h.runtime.saveCredentials(CpCredentials(email: "other@example.invalid", password: "other-pass-SECRET"))
        await h.runtime.tick() // applies them and signs in; the next map read is not due yet
        #expect(stub.count(.login) == 2)
        #expect(stub.count(.userStatus) == 1)
        let object = try await S.snapshotObject(h)
        #expect(object["phone"] is NSNull)
        #expect(object["target"] is NSNull)
        h.clock.advance(ReadPolicy.mapEvery)
        await h.runtime.tick()
        let view = try #require(await h.runtime.snapshot().phone)
        #expect(view.display.accountName == "other")
    }

    @Test func forgottenCredentialsForgetTheView() async throws {
        let phase = try S.phase("waiting-3")
        let h = try await RuntimeHarness.make(stub: S.stub(phase))
        defer { h.cleanup() }
        await h.runtime.tick()
        #expect(await h.runtime.snapshot().phone != nil)
        try await h.runtime.forgetCredentials()
        #expect(await h.runtime.snapshot().phone == nil)
        #expect(await h.runtime.snapshot().target == nil)
    }

    @Test func aFailedMapReadKeepsTheLastViewMarkedStale() async throws {
        let phase = try S.phase("waiting-3")
        let stub = S.stub(phase)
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
}
