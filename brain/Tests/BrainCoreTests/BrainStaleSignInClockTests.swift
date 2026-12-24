import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// QA-45's account mark (F-67) against the clock and the files:
/// - a mark ahead of the clock counts from now (it neither holds for ever nor ends early);
/// - a wall clock that jumps 12 h or more forward never allows an early second sign-in while the
///   system's uptime says less has passed, across a brain restart too;
/// - the mark is given back only when nothing was sent, and kept when a sent sign-in failed;
/// - each account has its own.
@Suite struct BrainStaleSignInClockTests {
    typealias S = BrainStaleChargingSessionTests
    typealias R = BrainLiveReadsTests

    static func markFile(_ h: RuntimeHarness) -> URL { h.file("stale-sign-in.json") }

    /// `count` empty replies handed to the watch directly (as the loop's next reads would), the wall
    /// clock moved `gap` after each (the uptime left alone).
    static func emptyReplies(_ h: RuntimeHarness, _ count: Int = 1, gap: TimeInterval = 0) async throws {
        let identity = try #require(await h.runtime.auto.lastIdentity)
        for _ in 0..<count {
            await h.runtime.watchChargingNumbers(S.emptyDetail, sessionId: R.sessionId, identity: identity)
            h.clock.advance(gap)
        }
    }

    // MARK: - The mark and the clock (pure)

    @Test func aMarkAheadOfTheClockCountsFromNow() {
        let ahead = StaleSignInMark(at: t0 + 30 * 86_400, uptime: nil).normalized(at: t0, uptime: 50)
        #expect(ahead.at == t0, "taken as made now")
        #expect(ahead.holds(at: t0 + 11 * 3600, uptime: 50))
        #expect(!ahead.holds(at: t0 + 12 * 3600 + 1, uptime: 50), "and never for ever")
    }

    @Test func aWallClockJumpForwardDoesNotEndTheMarkEarly() {
        let mark = StaleSignInMark(at: t0, uptime: 1000)
        #expect(mark.holds(at: t0 + 13 * 3600, uptime: 1000 + 600), "13 h on the wall, 10 min of uptime")
        #expect(!mark.holds(at: t0 + 13 * 3600, uptime: 1000 + 12 * 3600 + 1), "12 h of both")
        // A reboot (the uptime started again) leaves the wall clock alone to judge.
        let rebooted = mark.normalized(at: t0 + 13 * 3600, uptime: 30)
        #expect(rebooted.uptime == nil)
        #expect(!rebooted.holds(at: t0 + 13 * 3600, uptime: 30))
    }

    // MARK: - On the runtime

    /// (a) The clock is set back below the mark: the mark counts from the new now, no sign-in.
    @Test func theClockSetBackWithAFutureMarkSignsInNoMore() async throws {
        let detail = S.Detail()
        let h = try await S.charging(detail)
        defer { h.cleanup() }
        let logins = h.stub.count(.login)
        await S.untilDetailReads(h, 4)
        #expect(h.stub.count(.login) == logins + 1)
        let stepBack = h.clock.now() - 6 * 3600
        h.clock.set(stepBack)
        h.uptime.advance(13 * 3600) // the uptime alone would allow one: the wall clock decides here
        try await Self.emptyReplies(h, 4, gap: 225)
        #expect(h.stub.count(.login) == logins + 1, "the mark is ahead of the clock: taken as now")
        h.clock.set(stepBack + 11 * 3600)
        try await Self.emptyReplies(h)
        #expect(h.stub.count(.login) == logins + 1, "11 h after the step back: still held")
        // 12 h after the step back (6 h before the mark's own time + 12 h): it is over.
        h.clock.set(stepBack + 12 * 3600 + 600) // the mark was taken as made at its first check, stepBack + 450 s
        try await Self.emptyReplies(h)
        let notes = await S.watchLines(h).map(\.note)
        #expect(h.stub.count(.login) == logins + 2,
                "not held past 12 h from the step back: \(notes) \(h.logs.lines.suffix(6))")
    }

    @Test func aWallClockJump13HoursForwardDoesNotAllowASecondSignIn() async throws {
        let detail = S.Detail()
        let h = try await S.charging(detail)
        defer { h.cleanup() }
        let logins = h.stub.count(.login)
        await S.untilDetailReads(h, 4)
        #expect(h.stub.count(.login) == logins + 1)
        h.clock.set(h.clock.now() + 13 * 3600) // the wall clock only
        await h.runFor(1200)
        #expect(h.stub.count(.login) == logins + 1, "the uptime says 20 min: no second sign-in")
        let again = try await h.restarted()
        await again.runFor(1200)
        #expect(h.stub.count(.login) == logins + 1, "nor after a restart in the same boot")
        #expect(try await S.unavailableShown(again))
    }

    @Test func aFarFutureMarkFileDoesNotBlockForEver() async throws {
        let detail = S.Detail()
        let first = try await S.charging(detail)
        defer { first.cleanup() }
        let mark = StaleSignInMark(at: t0 + 10 * 365 * 86_400, uptime: nil)
        try JSONEncoder().encode(mark).write(to: Self.markFile(first))
        let h = try await first.restarted()
        let logins = first.stub.count(.login)
        await h.runFor(11 * 3600)
        #expect(first.stub.count(.login) == logins, "taken as made at boot: held 12 h")
        await h.runFor(2 * 3600)
        #expect(first.stub.count(.login) == logins + 1, "then the one sign-in")
    }

    /// (b) The sign-in state could not be saved, so the sign-in was never sent: the mark is given
    /// back, and the next empty reply makes the one sign-in.
    @Test func aSaveFailureThatSendsNothingGivesTheMarkBack() async throws {
        let detail = S.Detail()
        let h = try await S.charging(detail)
        defer { h.cleanup() }
        await S.untilDetailReads(h, 3)
        let logins = h.stub.count(.login)
        // signin.json cannot be replaced: a directory with a file in it stands in its place.
        let signIn = h.file("signin.json"), kept = h.file("signin.json.kept")
        try FileManager.default.moveItem(at: signIn, to: kept)
        try FileManager.default.createDirectory(at: signIn, withIntermediateDirectories: false)
        try Data("x".utf8).write(to: signIn.appendingPathComponent("x"))
        h.clock.advance(140)
        try await Self.emptyReplies(h)
        #expect(h.stub.count(.login) == logins, "nothing was sent")
        #expect(!FileManager.default.fileExists(atPath: Self.markFile(h).path), "the mark given back")
        #expect(await S.watchLines(h).map(\.outcome).contains("held"))
        try FileManager.default.removeItem(at: signIn)
        try FileManager.default.moveItem(at: kept, to: signIn)
        h.clock.advance(150)
        try await Self.emptyReplies(h)
        #expect(h.stub.count(.login) == logins + 1, "the next empty reply: the one sign-in")
    }

    /// (c) The sign-in was sent and failed (timed out): the mark is kept, nothing more for 12 h.
    @Test func aSentSignInThatFailedKeepsTheMark() async throws {
        let detail = S.Detail()
        let h = try await S.charging(detail)
        defer { h.cleanup() }
        await S.untilDetailReads(h, 3)
        let logins = h.stub.count(.login)
        h.stub.setDefault(.login, .offline(.timedOut))
        await S.untilDetailReads(h, 4)
        #expect(h.stub.count(.login) == logins + 1, "sent")
        #expect(FileManager.default.fileExists(atPath: Self.markFile(h).path), "the mark kept")
        #expect(await S.watchLines(h).map(\.outcome).contains("notSignedIn"))
        await h.runFor(11 * 3600)
        #expect(h.stub.count(.login) == logins + 1, "no other stale sign-in (and no ladder)")
        #expect(try await S.unavailableShown(h))
    }

    /// (d) Two accounts on one brain: A's stale sign-in spends A's mark only.
    @Test func eachAccountHasItsOwnMark() async throws {
        let a = AccountId(rawValue: "acc_QA45AAAA")!, b = AccountId(rawValue: "acc_QA45BBBB")!
        let stubs = [a: StubChargePoint(), b: StubChargePoint()]
        let host = try await HostHarness.make(ids: [a, b], stubs: stubs)
        defer { host.cleanup() }
        _ = try await host.linked(UUID(), nickname: "Main")
        _ = try await host.linked(UUID(), nickname: "Friend")
        let ha = try #require(host.accounts[a]), hb = try #require(host.accounts[b])
        let detailA = S.Detail(), detailB = S.Detail()
        detailB.set(.numbers(3))
        for (h, detail) in [(ha, detailA), (hb, detailB)] {
            try await Self.startPhoneRun(h)
            detail.install(on: h.stub)
            h.stub.setDefault(.userStatus, .http(200, body: R.chargingInLine))
        }
        let loginsA = ha.stub.count(.login), loginsB = hb.stub.count(.login)
        try await Self.runBoth(ha, hb, for: 900)
        #expect(ha.stub.count(.login) == loginsA, "never while B has a run (QA-181)")
        let runB = try #require(await hb.runtime.runRecord)
        #expect(hb.stub.count(.login) == loginsB)
        try await hb.runtime.endRun()
        try await Self.runBoth(ha, hb, for: 900)
        #expect(ha.stub.count(.login) == loginsA + 1, "A went stale: its sign-in")
        #expect(FileManager.default.fileExists(atPath: Self.markFile(ha).path))
        #expect(!FileManager.default.fileExists(atPath: Self.markFile(hb).path), "B's is untouched")
        try await ha.runtime.endRun()
        try await hb.runtime.saveRun(runB)
        detailB.set(.empty)
        try await Self.runBoth(ha, hb, for: 900)
        #expect(hb.stub.count(.login) == loginsB + 1, "B's own stale sign-in")
        #expect(ha.stub.count(.login) == loginsA + 1, "A's still spent")
    }

    /// What `phoneRun` does after the harness is made, for an account of a `HostHarness`.
    static func startPhoneRun(_ h: RuntimeHarness) async throws {
        h.stub.confirmActions()
        await h.runtime.tick()
        try await h.runtime.setWatchOnly(false)
        var settings = await h.runtime.settings
        settings.location = BrainActionsTests.location
        try await h.runtime.saveSettings(settings)
        // As `auto` does: the join's preflight sees no queue; its re-read, the place in line.
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        let join = try await h.command(.join)
        #expect(join.outcome == "finished", "\(join.note) \(h.logs.lines.suffix(8))")
        #expect(await h.runtime.runRecord != nil)
    }

    /// Both accounts' loops on the shared clock, in 10 s steps.
    static func runBoth(_ a: RuntimeHarness, _ b: RuntimeHarness, for seconds: Int) async throws {
        for _ in 0..<(seconds / 10) {
            await a.runFor(10)
            _ = await b.runtime.tick()
        }
    }
}
