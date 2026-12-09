import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// Auto (Phase 2 Task 5) against the stub ChargePoint and a manual clock: the shared engine's
/// steps, run through the action executor as `auto` requests, and its safety rules (Review Focus
/// 1 and 4).
@Suite struct BrainAutoTests {
    // MARK: - The engine's steps

    @Test func autoAcceptsRightAway() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        let times = CallTimes(h)
        let start = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: start, secondsLeft: 600)))

        await h.runFor(120)

        #expect(h.stub.count(.accept) == 1, "accepted once, though ChargePoint kept showing the offer")
        #expect(times.times(.accept) == [start + 30], "at the first reading that shows the offer")
        let rows = try await h.autoRows()
        #expect(rows.map(\.command) == ["accept"])
        let row = try #require(rows.first)
        #expect(row.outcome == "finished")
        #expect(row.note == "Accepted the offer")
        #expect(row.steps.first?.label == "Received from Auto")
        #expect(row.steps.contains { $0.label == "ChargePoint call" })
        #expect(await h.runtime.runRecord?.run.armed == true, "Auto stays on for the next step")
        #expect(await h.runtime.snapshot().alert?.hasPrefix("Accepted the offer at ") == true)
    }

    @Test func autoLastTwoMinutesWaits() async throws {
        let h = try await RuntimeHarness.auto(acceptMode: .lastTwoMinutes)
        defer { h.cleanup() }
        let times = CallTimes(h)
        let start = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: start, secondsLeft: 600)))

        await h.runFor(470)
        #expect(h.stub.count(.accept) == 0, "not before the last two minutes")
        let told = try #require(await h.runtime.snapshot().alert)
        #expect(told.hasPrefix("Your turn: I'll accept"), "the offer is announced once: \(told)")

        await h.runFor(40)
        #expect(h.stub.count(.accept) == 1)
        let at = try #require(times.times(.accept).first)
        #expect(at == start + 480, "at the deadline less two minutes")
        #expect(h.logs.lines.filter { $0.contains("Auto alert: Your turn") }.count == 1)
    }

    /// The iPhone's sequence: accept, snooze the hold once (two minutes before its deadline), and
    /// at the next hold, with the snooze spent, tell the owner to drive now. Never a second snooze.
    @Test func autoSnoozesOnceThenAlertsDriveNow() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        let times = CallTimes(h)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600)))
        await h.runFor(40)
        #expect(h.stub.count(.accept) == 1)

        let held = h.clock.now()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: held, secondsLeft: 600)))
        await h.runFor(470)
        #expect(h.stub.count(.snooze) == 0, "the hold is snoozed only in its last two minutes")
        await h.runFor(60)
        #expect(h.stub.count(.snooze) == 1)
        #expect(times.times(.snooze).first == held + 480)
        let snooze = try #require(h.stub.requests(.snooze).first)
        #expect(snooze.request.httpBody.map { String(decoding: $0, as: UTF8.self) } == "snoozeTime=3600")
        #expect(await h.runtime.runRecord?.run.snoozeUsed == true)

        // Back in line, a second offer, accepted; then the hold again, with no snooze left.
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        await h.runFor(60)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600)))
        await h.runFor(40)
        #expect(h.stub.count(.accept) == 2)
        let detailReads = h.stub.count(.snoozeDetail)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 600)))
        await h.runFor(700)

        #expect(h.stub.count(.snooze) == 1, "never a second snooze")
        // Auto reads none for a spent snooze; the phone view reads the new hold's once (ruling R22).
        #expect(h.stub.count(.snoozeDetail) == detailReads + 1, "a spent snooze needs no Auto snooze-detail read")
        let alert = try #require(await h.runtime.snapshot().alert)
        #expect(alert.contains("Drive now"), "\(alert)")
        #expect(alert.contains("plug in by"))
        #expect(h.logs.lines.filter { $0.contains("Drive now") && $0.contains("Auto alert") }.count == 1, "once")
        #expect(try await h.autoRows().map(\.command) == ["accept", "snooze", "accept"])
        #expect(try await h.autoRows().allSatisfy { $0.outcome == "finished" })
    }

    // MARK: - Gates

    /// Review Focus 1: an offer while watch-only is on gets no accept, no snooze and no
    /// ChargePoint action call; the snapshot shows the offer. Auto acts once watch-only is off.
    @Test func watchOnlyRunTakesNoAutoStep() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        try await h.runtime.setWatchOnly(true)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600)))

        await h.runFor(300)

        #expect(h.stub.actionRequests.map(\.kind) == [.join], "nothing after the owner's join")
        #expect(h.stub.count(.snoozeDetail) == 1, "only the phone view's one read for the offer (ruling R22)")
        #expect(try await h.autoRows().isEmpty)
        let snapshot = await h.runtime.snapshot()
        #expect(snapshot.settings.watchOnly)
        #expect(snapshot.run.active && snapshot.run.auto)
        #expect(snapshot.run.state == "ACCEPT_PENDING")
        #expect(snapshot.run.deadline != nil)
        #expect(h.logs.lines.filter { $0.contains("Auto takes no step: watch-only is on") }.count == 1,
                "said once, not at every reading")

        try await h.runtime.setWatchOnly(false)
        await h.runFor(40)
        #expect(h.stub.count(.accept) == 1)
    }

    @Test func manualCommandPausesAuto() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600)))
        // The owner's accept is received (queued) before Auto's step.
        let manual = BrainCommand(requestId: UUID(), source: .dashboard, kind: .accept)
        #expect(try await h.runtime.acceptCommand(manual))

        await h.runFor(60)
        #expect(h.stub.count(.accept) == 0, "Auto waits while an owner command waits")
        #expect(try await h.autoRows().isEmpty)

        await h.runtime.runCommand(manual)
        #expect(h.stub.count(.accept) == 1)
        #expect(try await h.row(manual.requestId).outcome == "finished")

        await h.runFor(120)
        #expect(h.stub.count(.accept) == 1, "Auto never answers the offer the owner just accepted")
        #expect(try await h.autoRows().isEmpty)
    }

    @Test func autoActsOnlyAtTheSavedLocation() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offerElsewhere(now: h.clock.now(), secondsLeft: 600)))
        await h.runFor(120)
        #expect(h.stub.actionRequests.map(\.kind) == [.join], "nothing after the owner's join")
        #expect(h.logs.lines.contains { $0.contains("Auto takes no step: the queue is not at the saved location") })
    }

    // MARK: - Failures

    /// A step that may have reached ChargePoint and failed is never retried for that offer.
    @Test func anUncertainAutoAcceptIsNotRetried() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        h.stub.setDefault(.accept, .offline(.timedOut))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600)))

        await h.runFor(300)

        #expect(h.stub.count(.accept) == 1)
        let row = try #require(try await h.autoRows().first)
        #expect(row.outcome == "failed")
        #expect(row.note == CP_ACTION_UNCERTAIN)
        #expect(await h.runtime.runRecord?.run.failedReason == AutoNotes.uncertain)
        #expect(await h.runtime.snapshot().alert == "Couldn’t accept — check the ChargePoint app")

        // A new offer is a new chance.
        h.stub.setDefault(.accept, .http(200, body: StubActionBodies.acknowledged))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))
        await h.runFor(40)
        #expect(h.stub.count(.accept) == 2)
        #expect(await h.runtime.runRecord?.run.failedReason == AutoNotes.acted)
    }

    /// A step that never left the brain (the preflight could not read) is tried again at the next
    /// reading, a few times at most.
    @Test func aStepThatSentNothingIsTriedAgainAFewTimes() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        let offer = StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)
        h.stub.setDefault(.userStatus, .http(200, body: offer))
        // Every preflight fails: each reading that decides is followed by one unreadable reply.
        for _ in 0..<5 {
            h.stub.script(.userStatus, [.http(200, body: offer), .http(200, body: "not json")])
        }

        await h.runFor(300)

        #expect(h.stub.count(.accept) == 0)
        let rows = try await h.autoRows()
        #expect(rows.count == RunPolicy.unsentLimit)
        #expect(rows.allSatisfy { $0.note == "Couldn't check ChargePoint first; nothing was sent" })
        #expect(await h.runtime.runRecord?.run.failedReason == AutoNotes.noRetry)
    }

    /// A 401 is a refusal: nothing happened at ChargePoint. When the sign-in after it is refused
    /// too, the step sent nothing, so the offer is not answered: once the session is back and the
    /// offer still open, Auto accepts it, exactly once.
    /// `capped`: the hourly sign-in cap refuses the new sign-in; otherwise ChargePoint fails it.
    @Test(arguments: [false, true]) func anAcceptRefusedWith401IsAcceptedOnceTheSessionIsBack(capped: Bool) async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        if capped {
            // Up to the cap: the boot's sign-in, then one per lapse.
            while h.stub.count(.login) < SignInPolicy.hourlyCap { _ = await h.runtime.lapse(.portal) }
        } else {
            h.stub.script(.login, [.http(500, body: "{}")])
        }
        h.stub.script(.accept, [.http(401, body: "{}")])
        let wait = capped ? SignInPolicy.capWindow + 300 : 300
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(),
                                                                             secondsLeft: Int(wait) + 600)))

        await h.runFor(40)
        #expect(h.stub.count(.accept) == 1, "the refused accept")
        let refused = try #require(try await h.autoRows().first)
        #expect(refused.note == ActionNotes.signInFailed)
        #expect(await h.runtime.runRecord?.run.failedReason != AutoNotes.noRetry, "not parked as sent")

        await h.runFor(wait)
        #expect(h.stub.count(.accept) == 2, "one accept reached ChargePoint, after the refused one")
        #expect(try await h.autoRows().map(\.outcome) == ["failed", "finished"])
        #expect(await h.runtime.runRecord?.run.failedReason == AutoNotes.acted)
    }

    /// The owner's accept refused with a 401 (and no new session) answered nothing: Auto may
    /// still accept that offer once the session is back.
    @Test func aManualAcceptRefusedWith401DoesNotBlockAuto() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        h.stub.script(.accept, [.http(401, body: "{}")])
        h.stub.script(.login, [.http(500, body: "{}")])
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))

        let manual = try await h.command(.accept)
        #expect(manual.outcome == "failed")
        #expect(manual.note == ActionNotes.signInFailed)

        await h.runFor(300)
        #expect(h.stub.count(.accept) == 2, "the owner's refused accept, then Auto's one")
        #expect(try await h.autoRows().map(\.outcome) == ["finished"])
    }

    /// A 401, a new sign-in at once and the retry confirmed: one accept, and no more after it.
    @Test func a401ThenANewSignInIsStillOneAccept() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        h.stub.script(.accept, [.http(401, body: "{}")])
        let logins = h.stub.count(.login)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 900)))

        await h.runFor(300)

        #expect(h.stub.count(.accept) == 2, "the refused accept, then its one retry")
        #expect(h.stub.count(.login) == logins + 1)
        #expect(try await h.autoRows().map(\.outcome) == ["finished"])
        #expect(await h.runtime.runRecord?.run.failedReason == AutoNotes.acted)
    }

    /// A run that ends while an Auto step is in flight stays ended: the step's result is merged
    /// at its turn in the write order and finds no run, so it never brings one back.
    @Test func aRunEndedDuringAStepIsNotBroughtBack() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        let runtime = h.runtime
        await runtime.setActionSendHook { _ = try? await runtime.endRun() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600)))

        await h.runFor(40)

        #expect(h.stub.count(.accept) == 1)
        #expect(try await h.autoRows().map(\.outcome) == ["finished"])
        #expect(await runtime.runRecord == nil, "the ended run is not resurrected")
        #expect(!FileManager.default.fileExists(atPath: h.file("run.json").path))
        #expect(h.logs.lines.contains { $0.contains("Not saved: the run it was for has ended") })
        await runtime.setActionSendHook(nil)
        await h.runFor(120)
        #expect(h.stub.count(.accept) == 1, "no run, no Auto")
    }

    // MARK: - Restart (Review Focus 4)

    @Test func runResumesAfterRestart() async throws {
        let first = try await RuntimeHarness.auto()
        defer { first.cleanup() }
        await first.runFor(31)

        let h = try await first.restarted()
        let times = CallTimes(h)
        let booted = h.clock.now()
        await h.runFor(95)
        #expect(await h.runtime.runRecord?.run.armed == true, "the run and Auto come back from run.json")
        #expect(times.times(.userStatus) == [booted, booted + 30, booted + 60, booted + 90],
                "the run's cadence resumes at once")

        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600)))
        await h.runFor(40)
        #expect(h.stub.count(.accept) == 1)
        #expect(try await h.autoRows().map(\.outcome) == ["finished"])
    }

    /// A brain that stopped mid-accept left the run parked on the offer: the accept is dropped and
    /// not repeated blindly; the next reading decides.
    @Test func anAcceptInFlightAtRestartIsNotRepeated() async throws {
        let first = try await RuntimeHarness.auto()
        defer { first.cleanup() }
        let offer = StubAutoBodies.offer(now: first.clock.now(), secondsLeft: 600)
        let identity = try cpOwnedObservation(statusJson: offer).identity
        let record = try #require(await first.runtime.runRecord)
        let parked = cpRecordAutoFailure(record.run, identity.phase, identity.deadlineMs, AutoNotes.inFlight)
        try await first.runtime.saveRun(RunRecord(run: parked, startedAt: record.startedAt, source: record.source,
                                                  device: record.device))
        let inFlight = BrainCommand(requestId: UUID(), source: .auto, kind: .accept)
        #expect(try await first.runtime.acceptCommand(inFlight))
        first.stub.setDefault(.userStatus, .http(200, body: offer))

        let h = try await first.restarted()
        await h.runFor(300)
        #expect(h.stub.count(.accept) == 0, "not repeated blindly")
        #expect(try await h.row(inFlight.requestId).outcome == "dropped")
        #expect(await h.runtime.runRecord?.run.armed == true)

        // ChargePoint moved on: a new offer is accepted.
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600)))
        await h.runFor(40)
        #expect(h.stub.count(.accept) == 1)
    }

    // MARK: - Property

    /// Whatever ChargePoint answers, whenever the brain restarts, whatever watch-only does, whether
    /// the offer comes back after another phase or without its window, and whatever the owner
    /// sends meanwhile, one offer never gets two accepts (a 401 is a refusal: nothing happened, so
    /// its one retry on a new session is not a second accept).
    @Test(arguments: 0..<12 as Range<UInt64>) func neverTwoAcceptsForOneOffer(seed: UInt64) async throws {
        var rng = SplitMix64(seed: seed)
        let first = try await RuntimeHarness.auto()
        defer { first.cleanup() }
        let tally = AcceptTally()
        first.stub.onRequest { kind in if kind == .accept { tally.sent() } }
        var h = first
        var offer = ""
        let replies: [(StubChargePoint.Reply, Bool)] = [
            (.http(200, body: StubActionBodies.acknowledged), true), (.http(200, body: StubActionBodies.declined), true),
            (.http(500, body: "{}"), true), (.offline(.timedOut), true), (.http(401, body: "{}"), false),
        ]
        // An offer to start with, so every seed accepts at least once.
        offer = StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600)
        h.stub.setDefault(.userStatus, .http(200, body: offer))
        await h.runFor(40)
        #expect(tally.worst == 1)
        for _ in 0..<60 {
            switch rng.next() % 13 {
            case 0...3:
                await h.runFor(TimeInterval(1 + rng.next() % 40))
            case 4:
                tally.newOffer()
                offer = StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 200 + Int(rng.next() % 700))
                h.stub.setDefault(.userStatus, .http(200, body: offer))
            case 5:
                let body = StubAutoBodies.held(now: h.clock.now(), secondsLeft: 200 + Int(rng.next() % 700))
                h.stub.setDefault(.userStatus, .http(200, body: body))
            case 6:
                let (reply, counts) = replies[Int(rng.next() % UInt64(replies.count))]
                tally.setCounts(counts)
                h.stub.setDefault(.accept, reply)
            case 7:
                h = try await h.restarted()
                await h.runtime.tick() // booted, so watch-only can be turned off below
            case 8:
                // Another phase for a while, then the same offer again.
                let between = [StubAutoBodies.unknownPhase, StubActionBodies.waiting, StubAutoBodies.pending]
                h.stub.setDefault(.userStatus, .http(200, body: between[Int(rng.next() % 3)]))
                await h.runFor(TimeInterval(5 + rng.next() % 40))
                h.stub.setDefault(.userStatus, .http(200, body: offer))
            case 9:
                // The same offer without its window (same charger and port, no start).
                h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offerWithoutWindow))
            case 10:
                // The owner accepts, but only an offer nothing was sent for yet (else it would be
                // the owner's own second accept, which is theirs to make).
                if tally.current == 0, await h.runtime.keptFilesLoaded { _ = try await h.command(.accept) }
            default:
                _ = try await h.runtime.setWatchOnly(rng.next() % 3 == 0)
            }
        }
        await h.runFor(120)
        #expect(tally.worst <= 1, "seed \(seed): \(tally.worst) accepts for one offer")
        print("neverTwoAcceptsForOneOffer seed \(seed): \(tally.offers) offers accepted, \(h.stub.count(.accept)) accept calls")
    }
}

/// Counts the accepts that reached ChargePoint per offer (a 401 is not counted: refused).
private final class AcceptTally: @unchecked Sendable {
    private let lock = NSLock()
    private var offer = 0
    private var counts = true
    private var perOffer: [Int: Int] = [:]

    func newOffer() { lock.withLock { offer += 1 } }
    func setCounts(_ value: Bool) { lock.withLock { counts = value } }
    func sent() { lock.withLock { if counts { perOffer[offer, default: 0] += 1 } } }
    var worst: Int { lock.withLock { perOffer.values.max() ?? 0 } }
    var offers: Int { lock.withLock { perOffer.count } }
    var current: Int { lock.withLock { perOffer[offer] ?? 0 } }
}
