import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// The safety paths of Auto and the run from the Task 5 strict review (I1 to I5 and the safety
/// minors): each is a way the brain could answer one offer twice, act on a stale run, or stall.
@Suite struct BrainAutoSafetyTests {
    // MARK: - I1: only the offer decided on

    /// The decision reading shows offer A, the preflight offer B (same charger, another start):
    /// nothing is sent for A, and B, once decided on, is accepted once.
    @Test func autoSendsOnlyToTheOfferItDecidedOn() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        let offerA = StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600)
        let offerB = StubAutoBodies.offer(now: h.clock.now() + 7, secondsLeft: 600)
        h.stub.setDefault(.userStatus, .http(200, body: offerB))
        h.stub.script(.userStatus, [.http(200, body: offerA), .http(200, body: offerB)])

        await h.runFor(300)

        #expect(h.stub.count(.accept) == 1, "B accepted once, never A and never B twice")
        let rows = try await h.autoRows()
        #expect(rows.first?.outcome == "failed", "the step for A sent nothing")
        #expect(rows.first?.note == "The offer changed — check again")
        #expect(rows.filter { $0.outcome == "finished" }.count == 1)
    }

    // MARK: - I2: a flicker does not clear an answered offer

    @Test func anOfferBackAfterAnotherPhaseIsNotAnsweredAgain() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        h.stub.setDefault(.accept, .offline(.timedOut))
        let offer = StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)
        h.stub.setDefault(.userStatus, .http(200, body: offer))
        await h.runFor(40)
        #expect(h.stub.count(.accept) == 1)

        for between in [StubAutoBodies.unknownPhase, StubActionBodies.waiting, StubAutoBodies.pending] {
            h.stub.setDefault(.userStatus, .http(200, body: between))
            await h.runFor(31)
            h.stub.setDefault(.userStatus, .http(200, body: offer))
            await h.runFor(31)
        }
        #expect(h.stub.count(.accept) == 1, "an uncertain accept is never retried automatically")
    }

    @Test func anOfferShownWithoutItsWindowIsNotAnsweredAgain() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(40)
        #expect(h.stub.count(.accept) == 1)

        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offerWithoutWindow))
        await h.runFor(120)
        #expect(h.stub.count(.accept) == 1, "the same charger and port with no window may be the same offer")
    }

    // MARK: - I3: the owner's unconfirmed accept

    @Test func anUnconfirmedManualAcceptIsNotRepeatedByAuto() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        h.stub.setDefault(.accept, .offline(.timedOut))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))

        let manual = try await h.command(.accept)
        #expect(manual.outcome == "failed")
        h.stub.setDefault(.accept, .http(200, body: StubActionBodies.acknowledged))
        await h.runFor(120)

        #expect(h.stub.count(.accept) == 1, "Auto never re-sends what the owner sent")
        #expect(try await h.autoRows().isEmpty)
    }

    // MARK: - I4: stale restored runs

    @Test func anUnknownPhaseNeitherBearsOutNorEndsARestoredRun() async throws {
        let first = try await RuntimeHarness.auto()
        defer { first.cleanup() }
        first.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.unknownPhase))

        let h = try await first.restarted()
        await h.runFor(60)
        #expect(await h.runtime.runRecord != nil, "an unknown phase does not end it")

        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(31)
        #expect(await h.runtime.runRecord == nil, "nor bear it out: the next real reading ends it")
    }

    @Test func aJoinReplacesARestoredRunNotYetBorneOut() async throws {
        let first = try await RuntimeHarness.auto()
        defer { first.cleanup() }
        let restored = try #require(await first.runtime.runRecord)
        first.stub.setDefault(.userStatus, .http(500, body: "{}")) // no reading bears it out

        let h = try await first.restarted()
        await h.runFor(60)
        h.clock.advance(1)
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle), .http(200, body: StubActionBodies.waiting)])
        let join = try await h.command(.join)

        #expect(join.outcome == "finished")
        let record = try #require(await h.runtime.runRecord)
        #expect(record.startedAt != restored.startedAt, "a fresh run")
        #expect(record.run.armed == false, "with Auto off, not the restored run's")
    }

    // MARK: - I5: an unread snooze allowance

    /// An unread count is unknown, not 0 (Android `cpAutoDecide`): nothing is said early, and the
    /// snooze is still tried two minutes before the deadline. Its own re-read failing too sends
    /// nothing; it is tried again (an unread check, as on Android), and once Auto stops trying,
    /// before the deadline, the owner is told to drive now (Android `postFailedNote`).
    @Test func aFailedSnoozeDetailReadStillDecides() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        h.stub.setDefault(.snoozeDetail, .http(500, body: "{}"))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 900)))

        await h.runFor(300)
        #expect(h.stub.count(.snoozeDetail) == 1, "read once for the hold, not at every reading")
        #expect(await h.runtime.snapshot().alert?.contains("Drive now") != true, "unknown is not 0: no Drive now yet")

        await h.runFor(550)

        #expect(h.stub.count(.snoozeDetail) > 1, "the snooze re-reads it")
        #expect(h.stub.count(.snooze) == 0, "an unproven count sends nothing")
        let alert = try #require(await h.runtime.snapshot().alert)
        #expect(alert.contains("Drive now"), "Drive now, as on Android, not Couldn't snooze: \(alert)")
        #expect(h.logs.lines.contains { $0.contains("Auto stops trying this offer") })
        #expect(h.logs.lines.filter { $0.contains("Auto alert:") && $0.contains("Drive now") }.count == 1, "once")
    }

    /// An offer Auto may not answer again (it may be one already answered) is still the owner's
    /// turn: they are told once, and nothing is sent.
    @Test func anOfferAutoMayNotAnswerAgainTellsTheOwnerOnce() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(40)
        #expect(h.stub.count(.accept) == 1)
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        await h.runFor(31)

        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offerWithoutWindow))
        await h.runFor(120)

        #expect(h.stub.count(.accept) == 1, "nothing sent")
        #expect(await h.runtime.snapshot().alert == "Your turn — accept in the app")
        #expect(h.logs.lines.filter { $0.contains("Auto alert: Your turn — accept in the app") }.count == 1, "once")
    }

    /// The owner's answer with no run yet still counts once Auto is turned on.
    @Test func anOwnerAnswerBeforeTheRunBlocksAuto() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        h.stub.setDefault(.accept, .offline(.timedOut))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(301)
        #expect(try await h.command(.accept).outcome == "failed")
        h.stub.setDefault(.accept, .http(200, body: StubActionBodies.acknowledged))

        let on = try await h.command(.autoOn)
        #expect(on.outcome == "finished")
        await h.runFor(120)
        #expect(h.stub.count(.accept) == 1, "Auto never re-sends what the owner sent")
    }

    /// An offer the owner snoozed is never accepted by Auto (and one they accepted never snoozed).
    @Test func anOwnerSnoozeBlocksAutoAccept() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        h.stub.setDefault(.snooze, .offline(.timedOut))
        let offer = StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)
        h.stub.setDefault(.userStatus, .http(200, body: offer))
        #expect(try await h.command(.snooze, minutes: 15).outcome == "failed")

        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: offer))
        await h.runFor(120)

        #expect(h.stub.count(.accept) == 0)
        #expect(h.stub.count(.snooze) == 1)
    }

    /// "In the last 2 minutes": an offer Auto may not answer again is never announced as
    /// "I'll accept"; the owner is told it is their turn, and nothing is sent at the deadline.
    @Test func lastTwoMinutesNeverPromisesAnAcceptItWillRefuse() async throws {
        let h = try await RuntimeHarness.auto(acceptMode: .lastTwoMinutes)
        defer { h.cleanup() }
        h.stub.setDefault(.accept, .offline(.timedOut))
        let offer = StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)
        h.stub.setDefault(.userStatus, .http(200, body: offer))
        #expect(try await h.command(.accept).outcome == "failed") // the owner's, unconfirmed
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: offer))

        await h.runFor(900)

        #expect(h.stub.count(.accept) == 1, "only the owner's")
        #expect(!h.logs.lines.contains { $0.contains("Auto alert: Your turn: I'll accept") }, "no false promise")
        #expect(h.logs.lines.filter { $0.contains("Auto alert: Your turn — accept in the app") }.count == 1)
    }

    /// The owner's accept does not stop Auto snoozing the hold that follows it.
    @Test func anOwnerAcceptLeavesTheHoldsSnoozeToAuto() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        let start = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: start, secondsLeft: 900)))
        #expect(try await h.command(.accept).outcome == "finished")
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: start, secondsLeft: 600)))

        await h.runFor(600)

        #expect(h.stub.count(.snooze) == 1, "snoozed two minutes before the hold's deadline")
    }

    /// A hold the owner already snoozed (unconfirmed) is not snoozed again; with no snooze Auto
    /// may send, the owner is told to drive now, once.
    @Test func anOwnerSnoozedHoldGetsTheDriveNowAlertOnce() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        h.stub.setDefault(.snooze, .offline(.timedOut))
        let held = StubAutoBodies.held(now: h.clock.now(), secondsLeft: 100)
        h.stub.setDefault(.userStatus, .http(200, body: held))
        #expect(try await h.command(.snooze, minutes: 30).outcome == "failed")
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: held))

        await h.runFor(60)

        #expect(h.stub.count(.snooze) == 1, "only the owner's")
        #expect(h.logs.lines.filter { $0.contains("Auto alert:") && $0.contains("Drive now") }.count == 1)
    }

    /// The owner's answer before a run survives a restart: Auto turned on after it still does not
    /// answer that offer again. The kept file goes once the run has it.
    @Test func anOwnerAnswerBeforeTheRunSurvivesARestart() async throws {
        let first = try await RuntimeHarness.auto(run: false)
        defer { first.cleanup() }
        first.stub.setDefault(.accept, .offline(.timedOut))
        first.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: first.clock.now(), secondsLeft: 900)))
        await first.runFor(301)
        #expect(try await first.command(.accept).outcome == "failed")
        let kept = first.file("owner-answer.json")
        #expect(try permissions(of: kept.path) == 0o600)

        let h = try await first.restarted()
        h.stub.setDefault(.accept, .http(200, body: StubActionBodies.acknowledged))
        await h.runtime.tick()
        #expect(try await h.command(.autoOn).outcome == "finished")
        await h.runFor(120)

        #expect(h.stub.count(.accept) == 1, "only the owner's, before the restart")
        #expect(!FileManager.default.fileExists(atPath: kept.path), "copied into the run, then dropped")
    }

    // MARK: - owner-answer.json fails closed

    /// The owner's unconfirmed accept with no run, then Auto on: whatever happened to the kept
    /// file, Auto never accepts that offer again.
    private func ownerAcceptThenAutoOn(keptFiles: KeptFileOps? = nil,
                                       spoil: ((RuntimeHarness) throws -> Void)? = nil) async throws -> Int {
        let first = try await RuntimeHarness.auto(run: false, keptFiles: keptFiles)
        defer { first.cleanup() }
        first.stub.setDefault(.accept, .offline(.timedOut))
        first.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: first.clock.now(), secondsLeft: 900)))
        await first.runFor(301)
        #expect(try await first.command(.accept).outcome == "failed")
        var h = first
        if let spoil {
            try spoil(first)
            h = try await first.restarted()
            await h.runtime.tick()
        }
        h.stub.setDefault(.accept, .http(200, body: StubActionBodies.acknowledged))
        #expect(try await h.command(.autoOn).outcome == "finished")
        await h.runFor(120)
        return h.stub.count(.accept)
    }

    @Test func anOwnerAnswerWhoseWriteFailedStillBlocksAuto() async throws {
        let accepts = try await ownerAcceptThenAutoOn(keptFiles: FailOnce.ops(failing: "owner-answer.json"))
        #expect(accepts == 1, "only the owner's")
    }

    @Test func aDamagedOwnerAnswerFileFailsClosed() async throws {
        let accepts = try await ownerAcceptThenAutoOn { h in
            try Data("not json".utf8).write(to: h.file("owner-answer.json"))
        }
        #expect(accepts == 1, "only the owner's")
    }

    @Test func anUnreadableOwnerAnswerFileFailsClosed() async throws {
        let accepts = try await ownerAcceptThenAutoOn { h in
            try FileManager.default.removeItem(at: h.file("owner-answer.json"))
            try FileManager.default.createDirectory(at: h.file("owner-answer.json"), withIntermediateDirectories: false)
        }
        #expect(accepts == 1, "only the owner's")
    }

    @Test func anExpiredOwnerAnswerIsDroppedAtBoot() async throws {
        let first = try await RuntimeHarness.auto(run: false)
        defer { first.cleanup() }
        let expired = OwnerAnswer(answered: [], until: first.clock.now() - 1)
        try JSONEncoder().encode(expired).write(to: first.file("owner-answer.json"))
        let h = try await first.restarted()
        await h.runtime.tick()
        #expect(!FileManager.default.fileExists(atPath: h.file("owner-answer.json").path))
    }

    /// A copied answer that names no start matches the same charger and port only until it expires.
    @Test func aStartlessCopiedAnswerMatchesOnlyUntilItExpires() throws {
        let identity = try cpOwnedObservation(statusJson: StubAutoBodies.offerWithoutWindow).identity
        let answer = AnsweredOffer(action: "accept", identity: identity, until: t0)
        #expect(answer.matches("accept", identity, at: t0))
        #expect(!answer.matches("accept", identity, at: t0 + 1))
        let started = try cpOwnedObservation(statusJson: StubAutoBodies.offer(now: t0, secondsLeft: 600)).identity
        #expect(AnsweredOffer(action: "accept", identity: started, until: t0).matches("accept", started, at: t0 + 1),
                "an answer with its start is the very offer: no expiry needed")
    }

    /// An owner command received while an Auto step is between its preflight and its send stops
    /// that send (Codex P2): the owner's command goes first, and Auto sends nothing.
    @Test func anOwnerCommandDuringAnAutoPreflightStopsTheSend() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        let runtime = h.runtime
        let manual = BrainCommand(requestId: UUID(), source: .dashboard, kind: .accept)
        await runtime.setActionSendHook {
            _ = try? await runtime.acceptCommand(manual)
            await runtime.setActionSendHook(nil)
        }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))

        await h.runFor(40)
        #expect(h.stub.count(.accept) == 0, "Auto sent nothing")
        #expect(try await h.autoRows().map(\.outcome) == ["failed"])
        #expect(await runtime.runRecord?.run.failedState.isEmpty == true, "no park")

        await runtime.runCommand(manual)
        #expect(h.stub.count(.accept) == 1, "the owner's")
        await h.runFor(120)
        #expect(h.stub.count(.accept) == 1)
    }

    // MARK: - Safety minors

    /// M5: a step refused because watch-only came on never counts toward giving up on the offer.
    @Test func watchOnlyRefusalsDoNotCountTowardTheLimit() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        let runtime = h.runtime
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await runtime.setActionSendHook { _ = try? await runtime.setWatchOnly(true) }
        for _ in 0..<4 {
            try await runtime.setWatchOnly(false)
            await h.runFor(31)
        }
        #expect(h.stub.count(.accept) == 0)

        await runtime.setActionSendHook(nil)
        try await runtime.setWatchOnly(false)
        await h.runFor(31)
        #expect(h.stub.count(.accept) == 1)
    }

    /// M8: Auto off then on keeps the park of an unconfirmed send.
    @Test func autoOnKeepsTheParkOfAnUnconfirmedSend() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        h.stub.setDefault(.accept, .offline(.timedOut))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(40)
        let parked = try #require(await h.runtime.runRecord?.run)
        #expect(!parked.failedState.isEmpty)

        _ = try await h.command(.autoOff)
        _ = try await h.command(.autoOn)
        #expect(await h.runtime.runRecord?.run.failedReason == parked.failedReason, "kept by Auto on")
        h.stub.setDefault(.accept, .http(200, body: StubActionBodies.acknowledged))
        await h.runFor(120)
        #expect(h.stub.count(.accept) == 1)
    }

    /// M2: a location changed while the join was in flight starts no run for it.
    @Test func aLocationChangedDuringAJoinStartsNoRun() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        let runtime = h.runtime
        let other = CpLocation(name: "Elsewhere", address: "2 Side St", deviceIds: [99_000_001],
                               bounds: CpBounds(swLat: 38.0, swLon: -121.1, neLat: 38.1, neLon: -121.0),
                               city: "Davis", state: "CA", label: "Other")
        await runtime.setActionSendHook {
            _ = try? await runtime.updateSettings { var s = $0; s.location = other; return s }
        }
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])

        let join = try await h.command(.join)

        #expect(join.outcome == "finished")
        #expect(await runtime.runRecord == nil, "the run would belong to a site it was not joined at")
    }

    /// M1: Auto on with no run needs a recent reading to say "in line".
    @Test func autoOnRefusesAnOldReading() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        await h.runFor(301) // a reading in line at +300
        h.clock.advance(400) // no reading since
        let row = try await h.command(.autoOn)
        #expect(row.outcome == "failed")
        #expect(await h.runtime.runRecord == nil)
    }

    /// M7: a new run records the device it came from (the source; never a push token).
    @Test func aNewRunRecordsItsSourceDevice() async throws {
        let h = try await RuntimeHarness.auto(auto: false)
        defer { h.cleanup() }
        #expect(await h.runtime.runRecord?.device == "dashboard")
        #expect(await h.runtime.snapshot().runDevice == "dashboard")
    }
}

/// A kept-file write that fails once for one file name, then works.
enum FailOnce {
    static func ops(failing name: String) -> KeptFileOps {
        let failed = LockedFlag()
        let system = KeptFileOps.system
        return KeptFileOps(
            write: { data, url, sync in
                if url.lastPathComponent == name, failed.setOnce() {
                    throw BrainFileError.cannotWrite(path: url.path, errno: ENOSPC)
                }
                return try system.write(data, url, sync)
            },
            remove: system.remove, moveAside: system.moveAside)
    }
}

final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var set = false
    /// True the first time only.
    func setOnce() -> Bool { lock.withLock { defer { set = true }; return !set } }
}
