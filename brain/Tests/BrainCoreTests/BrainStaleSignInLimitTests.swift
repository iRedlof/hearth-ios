import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-45's limits. F-67: at most ONE stale-triggered sign-in per account per 12 h, whatever the
/// session ids do (a reading with no session, A → B → A, a restart, a new spell 30 min later), kept
/// in stale-sign-in.json before the sign-in and counted as spent when that file cannot be read.
/// The sign-in never goes while the hourly cap, a DataDome hold or the brain-wide gate holds it,
/// never inside an act (a confirming re-read must not borrow its allowance), and a refusal before
/// it was sent gives the mark back. Short waits keep the usual line.
@Suite struct BrainStaleSignInLimitTests {
    typealias S = BrainStaleChargingSessionTests
    typealias R = BrainLiveReadsTests

    static let sessionB: Int64 = 987_655

    static func chargingStatus(_ session: Int64) -> String {
        #"{"user_status":{"charging":{"state":"in_use","sessionId":\#(session)},"#
            + #""waitlist":{"state":{"state":"CHARGING","deviceId":16235001,"portNo":1},"#
            + #""stations":\#(StubAutoBodies.stations)}}}"#
    }

    /// The status reply chosen per read by `pick(n)` (n: 1-based read count).
    final class Status: @unchecked Sendable {
        private let lock = NSLock()
        private var reads = 0
        func install(on stub: StubChargePoint, _ pick: @escaping @Sendable (Int) -> String) {
            stub.respond(.userStatus) { [self] _ in
                let n = lock.withLock { reads += 1; return reads }
                return .http(200, body: pick(n))
            }
        }
    }

    static let chargingNoSession = #"{"user_status":{"waitlist":{"state":{"state":"CHARGING","#
        + #""deviceId":16235001,"portNo":1},"stations":\#(StubAutoBodies.stations)}}}"#

    static let almostTwelveHours: TimeInterval = 11.5 * 3600

    // MARK: - F-67: one per account per 12 h

    @Test func aReadingWithNoSessionNowAndThenStillMakesOneSignInIn12Hours() async throws {
        let detail = S.Detail()
        detail.set(.emptyObject)
        let h = try await S.charging(detail)
        defer { h.cleanup() }
        // Every 30th read (≈ 15 min) shows the waitlist CHARGING with no session id: the power
        // track ends (`endPowerIfNoSession`) and the count resets, then the same session is back.
        Status().install(on: h.stub) { $0 % 30 == 0 ? Self.chargingNoSession : R.chargingInLine }
        let logins = h.stub.count(.login)
        await h.runFor(Self.almostTwelveHours)
        #expect(await h.runtime.runRecord != nil, "the run went on")
        #expect(h.stub.count(.chargingDetail) > 100, "the numbers were read all along")
        #expect(h.stub.count(.login) == logins + 1, "each stretch goes stale; one stale sign-in in 12 h")
    }

    @Test func sessionsAToBToAMakeOneSignInIn12Hours() async throws {
        let detail = S.Detail()
        detail.set(.emptyObject)
        let h = try await S.charging(detail)
        defer { h.cleanup() }
        // A for 10 min, B for 10 min, A again, ...
        Status().install(on: h.stub) { ($0 / 20) % 2 == 0 ? R.chargingInLine : Self.chargingStatus(Self.sessionB) }
        let logins = h.stub.count(.login)
        await h.runFor(Self.almostTwelveHours)
        #expect(h.stub.count(.login) == logins + 1, "one, then none for either session")
        #expect(try await S.unavailableShown(h))
    }

    @Test func aRestartDoesNotSignInAgainWithin12Hours() async throws {
        let detail = S.Detail()
        let h = try await S.charging(detail)
        defer { h.cleanup() }
        let logins = h.stub.count(.login)
        await S.untilDetailReads(h, 4)
        #expect(h.stub.count(.login) == logins + 1)
        let again = try await h.restarted()
        await again.runFor(Self.almostTwelveHours - 600)
        #expect(h.stub.count(.chargingDetail) >= 4 + 100, "the restarted brain read the empty numbers again")
        #expect(h.stub.count(.login) == logins + 1, "the account's mark survived the restart")
        #expect(try await S.unavailableShown(again))
        let outcomes = await S.watchLines(again).map(\.outcome)
        #expect(outcomes.last == "unavailable", "\(outcomes)")
    }

    @Test func aNewSpellOnANewSession30MinutesLaterSignsInNoMore() async throws {
        let detail = S.Detail()
        let h = try await S.charging(detail)
        defer { h.cleanup() }
        let logins = h.stub.count(.login)
        await S.untilDetailReads(h, 4)
        detail.set(.numbers(5))
        await h.runFor(1800)
        #expect(h.stub.count(.login) == logins + 1)
        // A new charging session (session B), its numbers empty from the start.
        h.stub.setDefault(.userStatus, .http(200, body: Self.chargingStatus(Self.sessionB)))
        detail.set(.emptyObject)
        await h.runFor(3600)
        #expect(h.stub.count(.login) == logins + 1, "one stale sign-in per account, not per session")
        #expect(try await S.unavailableShown(h))
        #expect(await S.watchLines(h).last?.outcome == "unavailable")
    }

    @Test(arguments: ["garbage", "newer"]) func aMarkFileThatCannotBeReadCountsAsSpent(_ content: String) async throws {
        let detail = S.Detail()
        let first = try await S.charging(detail)
        defer { first.cleanup() }
        let body = content == "garbage" ? "not json" : #"{"version":99,"at":0}"#
        try Data(body.utf8).write(to: first.file("stale-sign-in.json"))
        let h = try await first.restarted()
        let logins = first.stub.count(.login)
        await h.runFor(3600)
        #expect(first.stub.count(.login) == logins, "fail safe: no stale sign-in")
        #expect(try await S.unavailableShown(h))
    }

    // MARK: - The cap, DataDome, the gate and acts

    @Test func atTheHourlyCapItWaitsAndSignsInOnceTheHourAllows() async throws {
        let detail = S.Detail()
        let h = try await S.charging(detail)
        defer { h.cleanup() }
        await h.runFor(31)
        while h.stub.count(.login) < SignInPolicy.hourlyCap { _ = await h.runtime.lapse(.portal) }
        let logins = h.stub.count(.login)
        let capStart = h.clock.now()
        await S.untilDetailReads(h, 6)
        #expect(h.stub.count(.login) == logins, "capped: no sign-in")
        #expect(try await S.unavailableShown(h), "the honest line while it cannot sign in")
        #expect(await S.watchLines(h).contains { $0.outcome == "held" && $0.note?.contains("hourly") == true })
        while h.clock.now() < capStart + SignInPolicy.capWindow + 200 { await h.runFor(30) }
        #expect(h.stub.count(.login) == logins + 1)
        await h.runFor(3600)
        #expect(h.stub.count(.login) == logins + 1, "and only one")
    }

    @Test func noSignInDuringADataDomeHold() async throws {
        let detail = S.Detail()
        let h = try await S.charging(detail)
        defer { h.cleanup() }
        await h.runFor(31)
        // The account host lapses; its sign-in is blocked by DataDome: an hour's hold, the map
        // host's session still live.
        h.stub.script(.login, [.http(403, body: StubBodies.dataDomeBlock)])
        _ = await h.runtime.lapse(.account)
        for _ in 0..<60 where await h.runtime.snapshot().signInHeldUntil == nil { await h.runFor(10) }
        let held = try #require(await h.runtime.snapshot().signInHeldUntil)
        let logins = h.stub.count(.login)
        let reads = h.stub.count(.chargingDetail)
        while h.clock.now() < held - 60 { await h.runFor(30) }
        #expect(h.stub.count(.chargingDetail) >= reads + 4, "the numbers were read, empty, during the hold")
        #expect(h.stub.count(.login) == logins, "no sign-in while DataDome holds")
        #expect(try await S.unavailableShown(h))
    }

    /// Another account's DataDome block holds the brain-wide gate. A stale trigger met inside an
    /// act (a stop's confirming re-read) makes no sign-in, nor does one outside it during the hold;
    /// once the hold is over, the loop's next one does.
    @Test func neverInsideAnActNorThroughTheGatesHold() async throws {
        let clock = ManualClock(t0)
        let gate = GateFixture.gate(clock: clock)
        let detail = S.Detail()
        let h = try await S.charging(detail, clock: clock, admission: gate)
        defer { h.cleanup() }
        await S.untilDetailReads(h, 3)
        let gateStub = GateStub()
        gateStub.answer(.dataDome, for: GateFixture.b)
        _ = try? await gateCall(gate, gateStub, GateFixture.b, lane: .background)
        let hold = try #require(await gate.ipHold?.until)
        let logins = h.stub.count(.login)
        let identity = try #require(await h.runtime.auto.lastIdentity)
        clock.advance(140) // the fourth empty reply, past 7 min from the first
        // As a stop's confirming re-read runs: its act, on its command's lane.
        await GateAct.$current.withValue(GateAct(kind: .stop)) {
            await CpLane.working(CpLane.of(.stop)) {
                await h.runtime.watchChargingNumbers(S.emptyDetail, sessionId: R.sessionId, identity: identity)
            }
        }
        #expect(h.stub.count(.login) == logins, "inside an act: no sign-in")
        clock.advance(10)
        await h.runtime.watchChargingNumbers(S.emptyDetail, sessionId: R.sessionId, identity: identity)
        #expect(h.stub.count(.login) == logins, "outside it, the gate's hold still holds it")
        #expect(try await S.unavailableShown(h))
        clock.set(hold + 1)
        await h.runtime.watchChargingNumbers(S.emptyDetail, sessionId: R.sessionId, identity: identity)
        #expect(h.stub.count(.login) == logins + 1, "the hold over: the one sign-in")
    }

    /// The gate's read-only answer said go, but the sign-in was refused when asked: nothing left,
    /// so the mark is given back and a later empty reply makes the one sign-in.
    @Test func aSignInTheGateRefusedGivesTheMarkBack() async throws {
        let admission = RefuseOnce()
        let detail = S.Detail()
        let h = try await S.charging(detail, admission: admission)
        defer { h.cleanup() }
        await admission.arm(until: t0 + 3600 * 24)
        let logins = h.stub.count(.login)
        await S.untilDetailReads(h, 4)
        #expect(h.stub.count(.login) == logins, "refused before it was sent")
        #expect(await admission.refused == 1)
        #expect(!FileManager.default.fileExists(atPath: h.file("stale-sign-in.json").path), "the mark given back")
        #expect(await S.watchLines(h).map(\.outcome).contains("held"))
        await S.untilDetailReads(h, 5)
        #expect(h.stub.count(.login) == logins + 1, "the next empty reply makes the one sign-in")
        #expect(FileManager.default.fileExists(atPath: h.file("stale-sign-in.json").path))
    }

    /// A sign-in already under way (the account host's retry ladder): no stale sign-in is
    /// added; the numbers are still said to be unavailable (QA-181).
    @Test func aSignInUnderWayAddsNoneAndTheLineStays() async throws {
        let detail = S.Detail()
        let h = try await S.charging(detail)
        defer { h.cleanup() }
        await h.runFor(31)
        h.stub.setDefault(.login, .offline(.timedOut))
        _ = await h.runtime.lapse(.account)
        await S.untilDetailReads(h, 6)
        #expect(try await S.unavailableShown(h))
        let lines = await S.watchLines(h)
        #expect(lines.contains { $0.outcome == "held" && $0.note?.contains("under way") == true }, "\(lines)")
        #expect(!lines.map(\.outcome).contains("stale"))
    }
}

/// Says go when only asked (`peekSignIn`), but refuses the first real ask once armed.
actor RefuseOnce: SignInAdmission {
    private var until: Date?
    private(set) var refused = 0
    func arm(until: Date) { self.until = until }
    func admitSignIn(account: AccountId, background: Bool) -> Date? {
        guard let until else { return nil }
        self.until = nil
        refused += 1
        return until
    }
    func recordSignIn(account: AccountId, at: Date) {}
    func peekSignIn(account: AccountId, background: Bool) -> Date? { nil }
}
