import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// Android's run lifecycle (`cpTrackPhase`, ChargePointAutoLifecycle.kt), ported to the brain with
/// Android's own tests: ChargePointLifecycleTest, ChargePointMissedPassTest, and the tracking cases
/// of ChargePointReviewFixesTest and ChargePointMatrixFixesTest. Android's `CpRun` carries the
/// lifecycle fields itself; here they are the run's `RunTrack` beside HearthCore's `CpRun`.
@Suite struct CpTrackPhaseTests {
    static let now: Int64 = 1_700_000_000_000
    let now = Self.now
    let m = CP_AUTO_MARGIN_MS

    /// Android's `CpRun(...)`, as the engine run and its track.
    struct Run: Equatable {
        var run: CpRun
        var track: RunTrack

        init(armed: Bool = false, snoozeUsed: Bool = false, drivePushed: Bool = false, startedAt: Int64 = 0,
             offerPushed: Bool = false, phase: String = "", phaseUntil: Int64? = nil, outReads: Int = 0,
             lastAct: String = "", notice: String = "", lastReadAt: Int64? = nil) {
            run = CpRun(armed: armed, snoozeUsed: snoozeUsed, drivePushed: drivePushed, startedAt: startedAt,
                        offerPushed: offerPushed)
            track = RunTrack(phase: phase, phaseUntil: phaseUntil, outReads: outReads, lastAct: lastAct, notice: notice,
                             lastReadAt: lastReadAt)
        }

        init(_ run: CpRun, _ track: RunTrack) {
            self.run = run
            self.track = track
        }
    }

    static let armed = Run(armed: true, startedAt: 1_000)
    let armed = Self.armed

    private func track(_ r: Run, _ live: String?, until: Int64? = nil, start: Int64? = nil, out: Bool? = nil,
                       charging: Bool = false, at: Int64? = nil) -> (run: Run, event: CpTrackEvent) {
        let t = cpTrackPhase(r.run, r.track, live: live, liveUntil: until, liveStart: start,
                             outOfQueue: out ?? (live == nil), charging: charging, now: at ?? now)
        return (Run(t.run, t.track), t.event)
    }

    private func with<T>(_ r: T, _ change: (inout T) -> Void) -> T {
        var next = r
        change(&next)
        return next
    }

    // MARK: - ChargePointLifecycleTest

    @Test func noRunStillFollowsThePhaseSilently() {
        let t = track(Run(), "WAITING")
        #expect(t.run == Run(phase: "WAITING", lastReadAt: now))
        #expect(t.event == .none)
        let none = track(Run(), nil)
        #expect(none.run == Run())
        #expect(none.event == .none)
    }

    @Test func aQueuedReadRecordsItsPhaseAndDeadline() {
        let t = track(armed, "ACCEPT_PENDING", until: now + 1_200_000)
        #expect(t.event == .none)
        #expect(t.run.track.phase == "ACCEPT_PENDING")
        #expect(t.run.track.phaseUntil == now + 1_200_000)
    }

    @Test func anyPassSpendsTheSessionsPassKeptAfterTheRejoin() {
        let passed = track(with(armed) { $0.track.phase = "WAITING" }, "PASS", until: now + 600_000).run
        #expect(passed.run.snoozeUsed)
        #expect(track(passed, "WAITING").run.run.snoozeUsed)
    }

    /// Android's case is an open hold; here an open offer (an open hold waits for its plug-in, see
    /// `emptyReadsDuringAnOpenHoldWaitForThePlugIn`).
    @Test func outOfLineEndsTheRunOnlyWhenASecondReadAgrees() {
        let held = with(armed) { $0.track.phase = "ACCEPT_PENDING"; $0.track.phaseUntil = now + 600_000 }
        let first = track(held, nil)
        #expect(first.event == .confirmOut)
        #expect(first.run.run.armed)
        #expect(first.run.track.outReads == 1)
        let second = track(first.run, nil)
        #expect(second.run == Run())
        #expect(second.event == .ended(.removed, alert: true, untilMs: now + 600_000))
    }

    @Test func backInLineAfterOneEmptyReadKeepsTheRun() {
        let first = track(with(armed) { $0.track.phase = "PASS"; $0.track.phaseUntil = now + 60_000 }, nil).run
        let back = track(first, "PASS", until: now + 60_000)
        #expect(back.event == .none)
        #expect(back.run.track.outReads == 0)
        #expect(back.run.run.armed)
    }

    @Test func anUnreadableReplyIsNotProofOfAnything() {
        let held = with(armed) { $0.track.phase = "PENDING_PLUG_IN" }
        let t = track(held, nil, out: false)
        #expect(t.run == held)
        #expect(t.event == .none)
    }

    @Test func anArmedRunWhoseJoinHasNotLandedYetIsNotEnded() {
        let t = track(armed, nil)
        #expect(t.run == armed)
        #expect(t.event == .none)
    }

    @Test func aPausedRunEndsSilently() {
        let paused = Run(cpPauseRun(armed.run), RunTrack(phase: "WAITING", outReads: 1))
        #expect(track(paused, nil).event == .ended(.removed, alert: false, untilMs: nil))
    }

    @Test func theEndsCause() {
        func cause(_ r: Run) -> CpRunEnd? {
            guard case .ended(let cause, _, _) = track(with(r) { $0.track.outReads = 1 }, nil).event else { return nil }
            return cause
        }
        #expect(cause(with(armed) {
            $0.track.phase = "PENDING_PLUG_IN"; $0.track.phaseUntil = now + 60_000; $0.track.lastAct = CP_ACT_SNOOZE
        }) == .lostAfterSnooze)
        #expect(cause(with(armed) { $0.track.phase = "PENDING_PLUG_IN"; $0.track.phaseUntil = now - 1 }) == .holdRanOut)
        #expect(cause(with(armed) { $0.track.phase = "ACCEPT_PENDING"; $0.track.phaseUntil = now }) == .offerRanOut)
        #expect(cause(with(armed) { $0.track.phase = "WAITING" }) == .removed)
        #expect(cause(with(armed) { $0.track.phase = "ACCEPT_PENDING"; $0.track.phaseUntil = now + 60_000 }) == .removed)
    }

    @Test func anOfferThatRanOutIntoChargePointsPassIsReportedOnceAndSpendsThePass() {
        let offer = with(armed) { $0.track.phase = "ACCEPT_PENDING"; $0.track.phaseUntil = now - 10_000 }
        let t = track(offer, "PASS", until: now + 1_790_000, start: now - 10_000)
        #expect(t.event == .missed(.missedOffer, untilMs: now - 10_000))
        #expect(t.run.run.snoozeUsed)
        let again = track(with(offer) { $0.track.notice = t.run.track.notice }, "PASS", until: now + 1_790_000,
                          start: now - 10_000)
        #expect(again.event == .none)
    }

    @Test func aPassThatBeganBeforeTheDeadlineWasASnoozeNotAMiss() {
        let offer = with(armed) { $0.track.phase = "ACCEPT_PENDING"; $0.track.phaseUntil = now - 1_000 }
        #expect(track(offer, "PASS", until: now + 3_000_000, start: now - 600_000).event == .none)
    }

    @Test func acceptingChargingOrOurOwnSnoozeIsNeverAMiss() {
        let offer = with(armed) { $0.track.phase = "ACCEPT_PENDING"; $0.track.phaseUntil = now - 1 }
        #expect(track(offer, "PENDING_PLUG_IN", until: now + 1_800_000).event == .none)
        #expect(track(offer, "CHARGING").event == .none)
        let snoozed = with(armed) {
            $0.track.phase = "PENDING_PLUG_IN"; $0.track.phaseUntil = now - 1; $0.track.lastAct = CP_ACT_SNOOZE
        }
        let t = track(snoozed, "PASS", until: now + 3_600_000, start: now)
        #expect(t.event == .none)
        #expect(t.run.track.lastAct == "", "a new phase clears it")
    }

    @Test func aHoldThatRanOutWhileYouStayInLineIsReported() {
        let held = with(armed) { $0.track.phase = "PENDING_PLUG_IN"; $0.track.phaseUntil = now - 1 }
        #expect(track(held, "WAITING").event == .missed(.missedHold, untilMs: now - 1))
        #expect(track(Run(cpPauseRun(held.run), held.track), "WAITING").event == .none, "paused: not ours to report")
    }

    @Test func leavingTheOfferClearsItsAnnouncementANewOfferIsAnnouncedAgain() {
        let announced = with(armed) {
            $0.track.phase = "ACCEPT_PENDING"; $0.track.phaseUntil = now + 600_000; $0.run.offerPushed = true
        }
        #expect(track(announced, "ACCEPT_PENDING", until: now + 600_000).run.run.offerPushed)
        #expect(!track(announced, "PENDING_PLUG_IN", until: now + 1_800_000).run.run.offerPushed)
        #expect(!track(announced, "ACCEPT_PENDING", until: now + 900_000).run.run.offerPushed)
    }

    @Test func aHeldSnoozeThatDropsYouOutOfLineEndsTheRunWithLostYourPlace() {
        let held = with(armed) { $0.track.phase = "PENDING_PLUG_IN"; $0.track.phaseUntil = now + 120_000 }
        let snoozed = Run(cpAfterAct(held.run, .snooze(with(held) { $0.run.snoozeUsed = true }.run), true),
                          with(held.track) { $0.lastAct = CP_ACT_SNOOZE })
        let first = track(snoozed, nil, at: now + 5_000)
        #expect(first.event == .confirmOut)
        let second = track(first.run, nil, at: now + 25_000)
        #expect(second.event == .ended(.lostAfterSnooze, alert: true, untilMs: now + 120_000))
        #expect(BrainLineAlert.ended(.lostAfterSnooze) == .lostPlace)
    }

    // MARK: - ChargePointMissedPassTest

    private func pass(_ lengthS: Int64, start: Int64? = nil) -> (run: Run, event: CpTrackEvent) {
        let start = start ?? now - 30_000
        return track(with(armed) { $0.track.phase = "WAITING" }, "PASS", until: start + lengthS * 1000, start: start)
    }

    @Test func chargePointsThirtyMinuteTimeoutPassIsAnOfferMissed() {
        guard case .missed(let kind, _) = pass(CP_TIMEOUT_PASS_S).event else {
            Issue.record("no miss")
            return
        }
        #expect(kind == .missedOffer)
    }

    @Test func someoneElsesSnoozeOfTheUnseenOfferIsNotAnOfferMissedButStillSpendsThePass() {
        for length: Int64 in [601, 1801, 3601] {
            let t = pass(length)
            #expect(t.event == .none, "length \(length)")
            #expect(t.run.run.snoozeUsed)
        }
    }

    @Test func aPassOfUnknownLengthStillAlerts() {
        let t = track(with(armed) { $0.track.phase = "WAITING" }, "PASS")
        guard case .missed = t.event else {
            Issue.record("no miss: \(t.event)")
            return
        }
    }

    // MARK: - ChargePointReviewFixesTest

    @Test func aHoldThatRanOutIntoWaitingSpendsThePass() {
        let held = with(armed) { $0.track.phase = "PENDING_PLUG_IN"; $0.track.phaseUntil = now - 1 }
        let t = track(held, "WAITING", out: false)
        #expect(t.event == .missed(.missedHold, untilMs: now - 1))
        #expect(t.run.run.snoozeUsed)
    }

    @Test func aNewOfferStraightAfterAHoldImpliesAPassEvenBeforeTheHoldsDeadline() {
        let held = with(armed) { $0.track.phase = "PENDING_PLUG_IN"; $0.track.phaseUntil = now + 600_000 }
        #expect(track(held, "ACCEPT_PENDING", until: now + 1_200_000).run.run.snoozeUsed)
        let offerToOffer = with(armed) { $0.track.phase = "ACCEPT_PENDING"; $0.track.phaseUntil = now - 1 }
        #expect(track(offerToOffer, "ACCEPT_PENDING", until: now + 1_200_000).run.run.snoozeUsed)
        // The first offer, from WAITING, spends nothing; neither does accepting it.
        #expect(!track(with(armed) { $0.track.phase = "WAITING" }, "ACCEPT_PENDING", until: now + 1_200_000)
            .run.run.snoozeUsed)
        let open = with(armed) { $0.track.phase = "ACCEPT_PENDING"; $0.track.phaseUntil = now + 60_000 }
        #expect(!track(open, "PENDING_PLUG_IN", until: now + 1_800_000).run.run.snoozeUsed)
    }

    /// 2026-12-17: Auto off, the missed offer is told in the shared words (`missedWithAutoOff`); it
    /// was silent before.
    @Test func anUnarmedRunsMissedOfferSpendsThePassAndIsTold() {
        let t = track(Run(phase: "ACCEPT_PENDING", phaseUntil: now - 1), "WAITING", out: false)
        #expect(t.event == .missedWithAutoOff(untilMs: now - 1))
        #expect(t.run.run.snoozeUsed)
        #expect(!t.run.run.armed)
    }

    // MARK: - ChargePointMatrixFixesTest

    @Test func bug2AHoldThatGoesStraightBackToWaitingSpendsThePass() {
        let held = track(armed, "PENDING_PLUG_IN", until: now + 1_800_000).run
        let back = track(held, "WAITING").run
        #expect(back.run.snoozeUsed)
        #expect(track(held, "WAITING").event == .none, "the hold's deadline is still ahead: no miss")
        // Offer 2's hold then never snoozes on the spent pass, whatever the stale count says.
        let hold2 = track(track(back, "ACCEPT_PENDING", until: now + 1_200_000).run, "PENDING_PLUG_IN",
                          until: now + 60_000).run
        var told = hold2.run
        told.drivePushed = true
        #expect(cpAutoDecide(hold2.run, state: "PENDING_PLUG_IN", untilMs: now + 60_000, snoozesLeft: 1,
                             charging: false, now: now, marginMs: m) == .alert(.driveNow, told))
    }

    @Test func bug2WhichTransitionsMeanAnUnseenPass() {
        #expect(cpPassedUnseen("PENDING_PLUG_IN", "WAITING"))
        #expect(cpPassedUnseen("DIB_PENDING_PLUG_IN", "WAITING"))
        #expect(cpPassedUnseen("ACCEPT_PENDING", "WAITING"))
        #expect(cpPassedUnseen("PENDING_PLUG_IN", "ACCEPT_PENDING"))
        #expect(!cpPassedUnseen("ACCEPT_PENDING", "PENDING_PLUG_IN"), "the accept")
        #expect(!cpPassedUnseen("WAITING", "ACCEPT_PENDING"), "the offer")
        #expect(!cpPassedUnseen("PASS", "WAITING"), "the PASS was seen (and already spent it)")
        #expect(!cpPassedUnseen("", "WAITING"), "the first read after Join")
    }

    @Test func bug5WaitingToPassAlertsOfferMissedOnceAndSpendsThePass() {
        let waiting = track(armed, "WAITING").run
        let passStart = now - 10_000
        let t = track(waiting, "PASS", until: passStart + 1_800_000, start: passStart)
        #expect(t.run.run.snoozeUsed)
        #expect(t.event == .missed(.missedOffer, untilMs: passStart))
        #expect(track(t.run, "PASS", until: passStart + 1_800_000, start: passStart).event == .none)
        // The same pass read again after a blip is not told twice; a new pass later is its own alert.
        let again = with(t.run) { $0.track.phase = "WAITING"; $0.track.phaseUntil = nil }
        #expect(track(again, "PASS", start: passStart).event == .none)
        #expect(track(again, "PASS", start: now).event == .missed(.missedOffer, untilMs: now))
    }

    /// Bug 5, revised 2026-12-17: a paused (Auto off) run's unseen offer that became the pass is
    /// told once in the shared words; our own snooze is still never a miss.
    @Test func bug5APausedRunsMissedPassIsToldOurOwnSnoozeIsNotAMiss() {
        let t = track(Run(phase: "WAITING"), "PASS", until: now + 1_800_000, start: now)
        #expect(t.run.run.snoozeUsed)
        #expect(t.event == .missedWithAutoOff(untilMs: now))
        let ours = track(with(armed) { $0.track.phase = "WAITING"; $0.track.lastAct = CP_ACT_SNOOZE }, "PASS",
                         until: now + 1_800_000, start: now)
        #expect(ours.event == .none)
        let snoozed = track(with(armed) {
            $0.track.phase = "PENDING_PLUG_IN"; $0.track.phaseUntil = now + 60_000; $0.track.lastAct = CP_ACT_SNOOZE
        }, "PASS", until: now + 3_600_000, start: now)
        #expect(snoozed.event == .none)
    }

    // MARK: - The review fixes (PR #117)

    /// The tracking fields are compared without `lastReadAt` (each read stamps it).
    private func unstamped(_ r: Run) -> Run {
        with(r) { $0.track.lastReadAt = nil }
    }

    @Test func aLiveSessionIsNeverAMissedHold() {
        let held = with(armed) { $0.track.phase = "PENDING_PLUG_IN"; $0.track.phaseUntil = now - 60_000 }
        #expect(track(held, "CHARGING_FAULT", until: now + 600_000, charging: true).event == .none)
        #expect(track(held, "WAITING", charging: true).event == .none)
    }

    /// Plugged in at 5:07 for a 5:08 deadline, and a fault keeps the session from starting: the
    /// 5:09 reading is CHARGING_FAULT with no session. Any plugged-in phase is no missed hold.
    @Test func aPluggedInPhaseIsNeverAMissedHoldEvenWithNoSession() {
        let held = with(armed) { $0.track.phase = "PENDING_PLUG_IN"; $0.track.phaseUntil = now - 60_000 }
        for phase in ["CHARGING", "CHARGING_FAULT", "PENDING_PLUG_OUT", "DIB_PLUG_OUT", "OVER_STAYED"] {
            #expect(track(held, phase, until: now + 600_000).event == .none, "\(phase)")
        }
        #expect(track(held, "WAITING").event == .missed(.missedHold, untilMs: now - 60_000), "back in line: a miss")
    }

    @Test func emptyReadsDuringAnOpenHoldWaitForThePlugIn() {
        let held = with(armed) { $0.track.phase = "PENDING_PLUG_IN"; $0.track.phaseUntil = now + 120_000 }
        let waiting = track(held, nil)
        #expect(waiting.event == .awaitPlugIn(untilMs: now + 120_000))
        #expect(unstamped(waiting.run) == held, "nothing counted toward the end")
        #expect(track(waiting.run, nil).event == .awaitPlugIn(untilMs: now + 120_000))
        // The deadline passed: Android's two readings, then "Hold ran out".
        let first = track(waiting.run, nil, at: now + 121_000)
        #expect(first.event == .confirmOut)
        #expect(track(first.run, nil, at: now + 141_000).event == .ended(.holdRanOut, alert: true, untilMs: now + 120_000))
        // A Leave or our snooze sent during the hold: the empty readings are its doing, no wait.
        #expect(track(with(held) { $0.track.lastAct = CP_ACT_LEAVE }, nil).event == .confirmOut)
        #expect(track(with(held) { $0.track.lastAct = CP_ACT_SNOOZE }, nil).event == .confirmOut)
    }

    @Test func aRunWhoseLeaveWasSentEndsSilently() {
        let left = with(armed) { $0.track.phase = "WAITING"; $0.track.lastAct = CP_ACT_LEAVE; $0.track.outReads = 1 }
        #expect(track(left, nil).event == .ended(.removed, alert: false, untilMs: nil))
    }

    /// With Auto off, an unanswered offer ChargePoint turns into its pass (you stay in line) is
    /// told once; a missed hold stays silent, and Auto on keeps Android's note (2026-12-17).
    @Test func anOfferMissedInLineWithAutoOffIsToldOnce() {
        let offer = Run(cpPauseRun(armed.run), RunTrack(phase: "ACCEPT_PENDING", phaseUntil: now - 1_000))
        let passed = track(offer, "PASS", until: now + 1_799_000, start: now - 1_000)
        #expect(passed.event == .missedWithAutoOff(untilMs: now - 1_000))
        #expect(passed.run.run.snoozeUsed, "the pass is spent")
        #expect(track(passed.run, "PASS", until: now + 1_799_000, start: now - 1_000).event == .none, "once")
        let held = Run(cpPauseRun(armed.run), RunTrack(phase: "PENDING_PLUG_IN", phaseUntil: now - 1_000))
        #expect(track(held, "WAITING").event == .none, "a hold missed with Auto off stays silent")
        #expect(track(with(armed) { $0.track = offer.track }, "PASS", until: now + 1_799_000, start: now - 1_000).event
            == .missed(.missedOffer, untilMs: now - 1_000))
    }

    /// QA-10: with Auto off, an offer that ran out and emptied the line is told; a Leave the
    /// owner sent, or a line emptied another way, still ends the run in silence.
    @Test func anOfferThatRanOutWithAutoOffIsTold() {
        let paused = Run(cpPauseRun(armed.run), RunTrack(phase: "ACCEPT_PENDING", phaseUntil: now - 1_000, outReads: 1))
        let lost = track(paused, nil)
        #expect(lost.event == .ranOutWithAutoOff(untilMs: now - 1_000))
        #expect(lost.run == Run(), "the run is over")
        #expect(track(with(paused) { $0.track.lastAct = CP_ACT_LEAVE }, nil).event
            == .ended(.offerRanOut, alert: false, untilMs: now - 1_000))
        #expect(track(with(paused) { $0.track.phaseUntil = now + 60_000 }, nil).event
            == .ended(.removed, alert: false, untilMs: now + 60_000), "before its deadline: removed, not ran out")
        #expect(track(with(armed) { $0.track = paused.track }, nil).event
            == .ended(.offerRanOut, alert: true, untilMs: now - 1_000), "Auto on keeps its own note")
    }

    @Test func aTrackRestoredFromBefore0216KeepsTheOneShotFlags() {
        let restored = Run(armed: true, drivePushed: true, startedAt: 1_000, offerPushed: true)
        let offer = track(restored, "ACCEPT_PENDING", until: now + 600_000).run
        #expect(offer.run.offerPushed, "the offer was announced before the upgrade")
        #expect(track(restored, "PENDING_PLUG_IN", until: now + 600_000).run.run.drivePushed)
        // Once the track has a phase, the flags are per offer and per hold again.
        #expect(!track(offer, "ACCEPT_PENDING", until: now + 900_000).run.run.offerPushed)
    }

    @Test func aStaleTrackIsNoMissButStillSpendsThePass() {
        let offer = with(armed) {
            $0.track.phase = "ACCEPT_PENDING"; $0.track.phaseUntil = now - 60_000
            $0.track.lastReadAt = now - CP_TRACK_STALE_MS - 1
        }
        let stale = track(offer, "WAITING")
        #expect(stale.event == .none)
        #expect(stale.run.run.snoozeUsed)
        #expect(stale.run.track.lastReadAt == now)
        let fresh = with(offer) { $0.track.lastReadAt = now - 30_000 }
        #expect(track(fresh, "WAITING").event == .missed(.missedOffer, untilMs: now - 60_000))
    }

    @Test func parsedReadsStampTheTrackAtMostOnceAMinute() {
        #expect(track(armed, "WAITING").run.track.lastReadAt == now)
        let inLine = with(armed) { $0.track.phase = "WAITING"; $0.track.lastReadAt = now - CP_TRACK_READ_STEP_MS }
        #expect(track(inLine, "WAITING").run.track.lastReadAt == now)
        #expect(track(inLine, nil).run.track.lastReadAt == now)
        #expect(track(inLine, nil, out: false).run.track.lastReadAt == inLine.track.lastReadAt, "an unreadable reply is no read")
        let recent = with(inLine) { $0.track.lastReadAt = now - 5_000 }
        #expect(track(recent, "WAITING").run == recent, "a read 5 s later rewrites nothing")
    }

    // MARK: - The notes (ChargePointNotify.kt `cpAutoNote`, as posted with no Join button)

    @Test func theNotesAreAndroidsWords() {
        let notes = BrainLineAlert.allCases.map { $0.content(by: "5:08 AM") }
        #expect(notes.map(\.title) == ["Offer missed", "Hold missed", "You lost your place", "Out of the waitlist",
                                       "Offer missed", "Hold ran out"])
        #expect(notes.map(\.body) == [
            "The offer ran out at 5:08 AM without an answer. ChargePoint kept your place on a pass, which uses your one snooze.",
            "The hold ran out at 5:08 AM. Check ChargePoint for where you are now.",
            "ChargePoint took you out of the line after the snooze. Join again from the widget.",
            "ChargePoint no longer has you in line. Auto-run ended. Join again from the widget.",
            "The offer for your charger ran out at 5:08 AM and you're out of line. Auto-run ended. Join again from the widget.",
            "your charger wasn't plugged in by 5:08 AM, so ChargePoint let it go. Auto-run ended. Join again from the widget.",
        ])
        #expect(notes.map(\.id) == ["cp.missedOffer", "cp.missedHold", "cp.lostPlace", "cp.outOfLine",
                                    "cp.offerRanOut", "cp.holdRanOut"])
        #expect(BrainLineAlert.ended(.removed) == .outOfLine)
        #expect(BrainLineAlert.ended(.offerRanOut) == .offerRanOut)
        #expect(BrainLineAlert.ended(.holdRanOut) == .holdRanOut)
    }

    @Test func runEndNamesAreSpelledOut() {
        #expect([CpRunEnd.lostAfterSnooze, .offerRanOut, .holdRanOut, .removed].map(cpRunEndName)
            == ["lost after snooze", "offer ran out", "hold ran out", "removed"])
    }
}
