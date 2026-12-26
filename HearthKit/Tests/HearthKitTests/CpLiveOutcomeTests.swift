import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// QA-182, QA-428: a command tapped on the Live Activity shows how it ended, also when a newer brain
/// state (the brain's push after every iPhone command, or the phone's own re-read) took its step out
/// of the content; and Leave or Snooze never overtakes an Accept that still runs.
@Suite("The Live Activity shows how each command ended (QA-182, QA-428)")
struct CpLiveOutcomeTests {
    static let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    static let wait = CpBrainCommandFeedback.pendingFor

    static func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    /// An offer read at `time`: `updatedAt` moves with every reading, though nothing else changed.
    static func offer(at time: TimeInterval = 0, deadline: TimeInterval = 900, snoozes: Int = 1,
                      origin: String = "origin-a") -> CpLiveContent {
        CpLiveContent(phase: .offer, word: "You're up", deadline: at(deadline), charger: "SEA41-29", site: "Work",
                      snoozesLeft: snoozes, autoOn: false, origin: origin, checkedAt: at(time), updatedAt: at(time))
    }

    /// A step opened on `content` whose choice was sent at t0; `ends`: its own end, at `endsAt`.
    static func record(_ kind: CpConfirmKind, on content: CpLiveContent, ends: CpConfirmSendEnd? = nil,
                       endsAt: TimeInterval = 4) throws -> CpPendingConfirm {
        let request = try #require(CpConfirmRequest(kind: kind, origin: content.origin, autoMode: nil))
        let context = CpConfirmContext(site: "Work", address: "", chargers: 1, snoozesLeft: 1, autoArmed: false)
        var opened = cpOpenPendingConfirm(request, surface: .liveActivity, context: context, token: "tok", now: at(-2))
        opened.deadline = content.deadline
        let step: CpConfirmStep = kind == .snooze ? .perform("snooze", snoozeMinutes: 30) : .perform(kind.rawValue)
        let box = Box(opened.sending(step, runId: "run", requestIds: ["r1"], now: t0))
        if let ends { box.book.finish(.liveActivity, token: "tok", runId: "run", end: ends, now: at(endsAt)) }
        return try #require(box.record)
    }

    final class Box: @unchecked Sendable {
        var record: CpPendingConfirm?
        init(_ record: CpPendingConfirm?) { self.record = record }
        var book: CpPendingConfirmBook {
            CpPendingConfirmBook(load: { _ in self.record }, save: { self.record = $0 }, clear: { _ in self.record = nil })
        }
    }

    static func working(_ kind: CpConfirmKind, on content: CpLiveContent) throws -> CpLiveContent {
        try #require(cpLiveWorkingContent(shown: content, stored: nil, answer: "perform:\(kind.rawValue)", origin: content.origin,
                                          token: "tok", until: at(wait)))
    }

    static func drawn(_ content: CpLiveContent, _ record: CpPendingConfirm?, at time: TimeInterval, stale: Bool = false) -> CpLiveContent {
        cpLiveDrawn(content, stale: stale, record: record, feedback: nil, now: at(time))
    }

    static func refreshed(_ content: CpLiveContent, over shown: CpLiveContent, _ record: CpPendingConfirm?,
                          at time: TimeInterval) -> CpLiveContent {
        cpLiveRefreshed(content, over: shown, record: record, feedback: nil, now: at(time))
    }

    static func keys(_ content: CpLiveContent) -> Bool { content.pendingStep == nil }

    // MARK: The phone's own re-read

    @Test("A re-read of a newer state, before the failure is known, keeps the running step, and then the failure")
    func rereadKeepsTheRunThenTheFailure() throws {
        let running = try Self.record(.accept, on: Self.offer())
        let read = Self.refreshed(Self.offer(at: 4), over: try Self.working(.accept, on: Self.offer()), running, at: 4)
        #expect(cpLiveWorkingLabel(read) == "Accepting…")
        let failed = try Self.record(.accept, on: Self.offer(), ends: .failed("no"))
        let shown = try #require(cpLiveRunShown(failed, on: read.withoutStep, feedback: nil, now: Self.at(5)))
        #expect(cpLiveFailedButtons(shown)?.title == "Couldn't accept")
        let later = Self.refreshed(Self.offer(at: 9), over: shown, failed, at: 9)
        #expect(cpLiveFailedButtons(later)?.title == "Couldn't accept", "the bumped time, with no push at all")
        #expect(later.stepUntil == Self.at(4 + CpBrainCommandFeedback.failureShownFor))
    }

    @Test("A reading that only moved Checked, during a Leave: Leaving stays, then no answer with no further write")
    func aReadingDuringLeave() throws {
        let line = Self.offer(snoozes: 0)
        let leaving = try Self.record(.leave, on: line)
        let read = Self.refreshed(Self.offer(at: 1, snoozes: 0), over: try Self.working(.leave, on: line), leaving, at: 1)
        #expect(cpLiveWorkingLabel(read) == "Leaving…")
        #expect(read.stepUntil == Self.at(Self.wait) && read.activityStaleDate == Self.at(Self.wait))
        #expect(cpLiveFailedButtons(Self.drawn(read, leaving, at: Self.wait, stale: true))?.title == cpLiveNoAnswerTitle)
    }

    @Test("No answer by its deadline is said over a newer state too, for its five minutes")
    func noAnswerOverANewerState() throws {
        let running = try Self.record(.accept, on: Self.offer())
        let late = try #require(cpLiveRunShown(running, on: Self.offer(at: 30), feedback: nil, now: Self.at(Self.wait)))
        #expect(cpLiveFailedButtons(late)?.title == cpLiveNoAnswerTitle)
        let read = Self.refreshed(Self.offer(at: 70), over: Self.offer(at: 30), running, at: 70)
        #expect(cpLiveFailedButtons(read)?.title == cpLiveNoAnswerTitle)
        let over = Self.wait + CpBrainCommandFeedback.failureShownFor
        #expect(cpLiveRunShown(running, on: Self.offer(at: 70), feedback: nil, now: Self.at(over)) == nil)
    }

    @Test("At the 65 s mark: never over a success, a failure, a Try again or a newer offer; a late result replaces no answer")
    func noAnswerNeverCoversAResult() throws {
        let content = Self.offer(at: 6), mark = Self.at(Self.wait + 0.1)
        func shown(_ record: CpPendingConfirm, on content: CpLiveContent) -> CpLiveContent? {
            cpLiveRunShown(record, on: content, feedback: nil, now: mark)
        }
        let running = try Self.record(.accept, on: Self.offer())
        let unanswered = try #require(shown(running, on: content))
        #expect(cpLiveFailedButtons(unanswered)?.title == cpLiveNoAnswerTitle)
        #expect(shown(try Self.record(.accept, on: Self.offer(), ends: .done), on: content) == nil)
        #expect(shown(running, on: Self.offer(at: 6, deadline: 1800)) == nil)
        var again = running
        again.sending = try #require(running.sending).retried(runId: "run2", now: Self.at(60))
        let second = try #require(shown(again, on: content))
        #expect(cpLiveWorkingLabel(second) == "Accepting…" && second.stepUntil == Self.at(60 + Self.wait))
        // Known later: the failure takes no answer's place, and a success the card's.
        let failed = try Self.record(.accept, on: Self.offer(), ends: .failed("no"), endsAt: 70)
        #expect(cpLiveFailedButtons(Self.refreshed(Self.offer(at: 71), over: unanswered, failed, at: 71))?.title == "Couldn't accept")
        let done = try Self.record(.accept, on: Self.offer(), ends: .done, endsAt: 70)
        #expect(Self.keys(Self.refreshed(Self.offer(at: 71), over: unanswered, done, at: 71)))
    }

    // MARK: The brain's push

    @Test("The brain's push after a failed command: the failure is still drawn, with Try again and Cancel")
    func aPushKeepsTheFailure() throws {
        let failed = try Self.record(.accept, on: Self.offer(), ends: .failed("no"))
        let row = try #require(cpLiveFailedButtons(Self.drawn(Self.offer(at: 6), failed, at: 6)))
        #expect(row.title == "Couldn't accept" && row.token == "tok")
        #expect(row.buttons.map(\.title) == ["Try again", "Cancel"])
        #expect(Self.keys(Self.drawn(Self.offer(at: 6), failed, at: 4 + CpBrainCommandFeedback.failureShownFor)))
    }

    @Test("The brain's push after an Accept ChargePoint never confirmed: no answer, never Couldn't accept; Try again is a new request (QA-416)")
    func aPushKeepsNotKnown() throws {
        let ended = try Self.record(.accept, on: Self.offer(), ends: .failed(CP_ACTION_UNCERTAIN))
        let row = try #require(cpLiveFailedButtons(Self.drawn(Self.offer(at: 6), ended, at: 6)))
        #expect(row.title == cpLiveNoAnswerTitle && row.buttons.contains { $0.title == "Try again" })
        let read = Self.refreshed(Self.offer(at: 9), over: Self.offer(at: 6), ended, at: 9)
        #expect(cpLiveFailedButtons(read)?.title == cpLiveNoAnswerTitle)
        let box = Box(ended), accept = CpConfirmStep.perform("accept")
        #expect(box.book.answer(.liveActivity, token: "tok", answer: .choose(accept), now: Self.at(10), shownOrigin: "origin-a",
                                runId: "run2", requestIds: ["r2"]) == .send(accept, origin: "origin-a"))
        #expect(box.record?.sending?.requestIds == ["r2"])
    }

    @Test("A run's end: a failure is drawn, a Stop whose session is over closes, not known is drawn again (QA-182, QA-416)")
    func whatARunsEndDraws() {
        for phase in [CpConfirmSendPhase.failed("no"), .noAnswer, .loading, nil] {
            #expect(cpLiveSettled(.failed("no"), phase: phase) == .failed("no"))
        }
        #expect(cpLiveSettled(.failed(CpBrainCommandText.sessionChanged), phase: .done) == .close)
        for phase in [CpConfirmSendPhase.done, .loading, nil] {
            #expect(cpLiveSettled(.unsettled, phase: phase) == .redraw)
            #expect(cpLiveSettled(.done, phase: phase) == .nothing)
            #expect(cpLiveSettled(nil, phase: phase) == .nothing, "another run owns the step now")
        }
    }

    @Test("A push while the record says running: the keys, never Accepting for the push's whole life; no answer once its wait is over")
    func aPushNeverDrawsRunning() throws {
        let running = try Self.record(.accept, on: Self.offer())
        #expect(Self.keys(Self.drawn(Self.offer(at: 6), running, at: 6)), "Hearth may be gone: nothing would end it")
        #expect(cpLiveFailedButtons(Self.drawn(Self.offer(at: 6), running, at: Self.wait))?.title == cpLiveNoAnswerTitle)
    }

    @Test("Known limit: after a push mid-command the keys show until the app's next write, and a second Leave opens nothing then")
    func keysReturnBrieflyAndLeaveIsNotSentTwice() throws {
        let line = Self.offer(snoozes: 0), pushed = Self.offer(at: 6, snoozes: 0)
        let leaving = try Self.record(.leave, on: line)
        #expect(Self.keys(Self.drawn(pushed, leaving, at: 6)))
        #expect(cpLiveTapWaits(leaving, kind: .leave, on: pushed, feedback: nil, now: Self.at(6)))
        #expect(cpLiveWaitingTap(.running) == .wait && cpLiveWaitingTap(nil) == .wait, "not known is not proof of nothing sent")
        // That tap's own redraw brings the running step back, with its end.
        let again = try #require(cpLiveRunShown(leaving, on: pushed, feedback: nil, now: Self.at(6)))
        #expect(cpLiveWorkingLabel(again) == "Leaving…" && again.stepUntil == Self.at(Self.wait))
    }

    // MARK: Never on something else

    @Test("Another target or a newer offer of the same charger is never covered and never held back")
    func neverANewerOffer() throws {
        let failed = try Self.record(.accept, on: Self.offer(), ends: .failed("no"))
        let running = try Self.record(.accept, on: Self.offer())
        for other in [Self.offer(at: 6, deadline: 1800), Self.offer(at: 6, origin: "origin-b")] {
            #expect(Self.keys(Self.drawn(other, failed, at: 6)))
            #expect(Self.keys(Self.refreshed(other, over: try Self.working(.accept, on: Self.offer()), running, at: 6)))
            #expect(!cpLiveTapWaits(running, kind: .leave, on: other, feedback: nil, now: Self.at(6)))
        }
    }

    @Test("Its key gone, its offer run out, or the command confirmed: the card")
    func goesWithItsKey() throws {
        let failed = try Self.record(.accept, on: Self.offer(), ends: .failed("no"))
        var held = Self.offer(at: 6)
        held.phase = .held; held.word = "On hold"
        #expect(Self.keys(Self.drawn(held, failed, at: 6)))
        let short = Self.offer(deadline: 60)
        #expect(Self.keys(Self.drawn(Self.offer(at: 6, deadline: 60), try Self.record(.accept, on: short, ends: .failed("no")), at: 61)))
        let done = try Self.record(.accept, on: Self.offer(), ends: .done)
        #expect(Self.keys(Self.drawn(Self.offer(at: 6), done, at: 6)))
        #expect(Self.keys(Self.refreshed(Self.offer(at: 6), over: try Self.working(.accept, on: Self.offer()), done, at: 6)))
    }

    @Test("A record kept before its deadline was still reads, and never covers an offer that has one")
    func oldRecords() throws {
        var old = try Self.record(.accept, on: Self.offer(), ends: .failed("no"))
        old.deadline = nil
        let data = try JSONEncoder().encode(old)
        #expect(!String(decoding: data, as: UTF8.self).contains("deadline"))
        let read = try JSONDecoder().decode(CpPendingConfirm.self, from: data)
        #expect(read == old)
        #expect(Self.keys(Self.drawn(Self.offer(at: 6), read, at: 6)))
    }

    // MARK: A tap while a command runs

    @Test("While an Accept runs, Leave and Snooze wait; other keys don't")
    func leaveAndSnoozeWaitForAccept() throws {
        let running = try Self.record(.accept, on: Self.offer())
        func waits(_ kind: CpConfirmKind, at time: TimeInterval = 3) -> Bool {
            cpLiveTapWaits(running, kind: kind, on: Self.offer(at: 2), feedback: nil, now: Self.at(time))
        }
        #expect(waits(.leave) && waits(.snooze))
        #expect(!waits(.stop) && !waits(.done) && !waits(.unsnooze))
        #expect(waits(.leave, at: Self.wait - 1) && !waits(.leave, at: Self.wait), "its own wait at most")
        #expect(!cpLiveTapWaits(nil, kind: .leave, on: Self.offer(), feedback: nil, now: Self.at(3)))
        let failed = try Self.record(.accept, on: Self.offer(), ends: .failed("no"))
        #expect(!cpLiveTapWaits(failed, kind: .leave, on: Self.offer(at: 6), feedback: nil, now: Self.at(6)))
        #expect(!cpLiveTapWaits(failed, kind: .snooze, on: Self.offer(at: 6), feedback: nil, now: Self.at(6)))
        #expect(cpLiveWaitingTap(.ended("no")) == .open)
        #expect(cpLiveWaitingTap(.finished) == .readCard, "the offer it was tapped on has been accepted")
    }

    @Test("An Accept that went through holds Leave and Snooze until the card is read, for its own wait at most")
    func leaveAndSnoozeWaitAfterAccept() throws {
        let done = try Self.record(.accept, on: Self.offer(), ends: .done), pushed = Self.offer(at: 6)
        let undone = CpBrainCorrection(requestId: "r1", note: "It didn't take")
        for kind in [CpConfirmKind.leave, .snooze] {
            #expect(cpLiveTapWaits(done, kind: kind, on: pushed, feedback: nil, now: Self.at(6)), "\(kind): the charger is taken")
            #expect(!cpLiveTapWaits(done, kind: kind, on: pushed, feedback: nil, corrected: undone, now: Self.at(6)))
            #expect(!cpLiveTapWaits(done, kind: kind, on: pushed, feedback: nil, now: Self.at(Self.wait)), "never locked up")
            #expect(!cpLiveTapWaits(done, kind: kind, on: Self.offer(at: 6, deadline: 1800), feedback: nil, now: Self.at(6)))
        }
    }

    @Test("A done the brain takes back is drawn as failed, with Try again; another command's changes nothing",
          arguments: [(CpConfirmKind.accept, "Couldn't accept"), (.snooze, "Couldn't snooze")])
    func takenBackDoneIsDrawnAsFailed(_ kind: CpConfirmKind, _ title: String) throws {
        let done = try Self.record(kind, on: Self.offer(), ends: .done), pushed = Self.offer(at: 6)
        func drawn(_ corrected: CpBrainCorrection?) -> CpLiveContent {
            cpLiveDrawn(pushed, stale: false, record: done, feedback: nil, corrected: corrected, now: Self.at(7))
        }
        let own = CpBrainCorrection(requestId: "r1", note: "It didn't take · Try again")
        let failed = try #require(cpLiveFailedButtons(drawn(own)))
        #expect(failed.title == title)
        #expect(failed.token == "tok")
        #expect(failed.buttons.map(\.title) == [cpConfirmTryAgainTitle, "Cancel"])
        #expect(cpLiveRunShown(done, on: pushed, feedback: nil, corrected: own, now: Self.at(7)) == drawn(own))
        let other = CpBrainCorrection(requestId: "r2", note: "It didn't take · Try again")
        #expect(drawn(other) == pushed, "another command's correction")
        #expect(drawn(nil) == pushed, "no correction: done draws the card")
        #expect(cpLiveRunShown(done, on: pushed, feedback: nil, corrected: other, now: Self.at(7)) == nil)
    }

    @Test("A tap held after a success draws the step again; without a tap a success draws nothing")
    func heldTapIsAnswered() throws {
        let done = try Self.record(.accept, on: Self.offer(), ends: .done), pushed = Self.offer(at: 6)
        let held = cpLiveRunShown(done, on: pushed, feedback: nil, held: true, now: Self.at(6))
        #expect(held.flatMap(cpLiveWorkingLabel) == "Accepting…" && held?.stepUntil == Self.at(Self.wait))
        #expect(cpLiveRunShown(done, on: pushed, feedback: nil, now: Self.at(6)) == nil)
        #expect(cpLiveRunShown(done, on: pushed, feedback: nil, held: true, now: Self.at(Self.wait)) == nil)
    }

    @Test("Accept never waits: whatever runs, failed, ended, was never answered or is stuck in the record")
    func acceptNeverWaits() throws {
        for kind in [CpConfirmKind.leave, .snooze, .accept] {
            let content = Self.offer(snoozes: kind == .leave ? 0 : 1)
            let running = try Self.record(kind, on: content)
            var asking = running, old = running
            asking.sending = nil
            old.deadline = nil
            let failed = try Self.record(kind, on: content, ends: .failed("no")), done = try Self.record(kind, on: content, ends: .done)
            let states: [(String, CpPendingConfirm, TimeInterval)] = [
                ("just sent", running, 1), ("stuck, its process gone", running, Self.wait - 1), ("no answer", running, Self.wait),
                ("asking", asking, 1), ("from an older build", old, 3), ("failed", failed, 6), ("done", done, 6)]
            for (name, record, time) in states {
                #expect(!cpLiveTapWaits(record, kind: .accept, on: content, feedback: nil, now: Self.at(time)), "\(kind), \(name)")
            }
        }
    }

    // MARK: Buttons of a failure only its record draws

    @Test("Cancel, or Try again after its five minutes, on a failure only the record draws: the activity is drawn again, as the keys")
    func anEndedFailureLeavesAtOnce() throws {
        let pushed = Self.offer(at: 6)
        let write = cpLiveRedraw(pushed)
        guard case .step(let next, let stamp) = write else { Issue.record("no write ActivityKit would take: \(write)"); return }
        #expect(next != pushed && next.withoutStep == next, "a new content, with the keys")
        #expect(stamp > Self.at(6) && stamp < Self.at(7), "after the push, before the brain's next one")
        guard case .step(let more, let after) = cpLiveRedraw(next) else { Issue.record("no second write"); return }
        #expect(more != next && after > stamp)
        let box = Box(try Self.record(.accept, on: Self.offer(), ends: .failed("no")))
        let late = Self.at(4 + CpBrainCommandFeedback.failureShownFor)
        #expect(box.book.answer(.liveActivity, token: "tok", answer: .choose(.perform("accept")), now: late,
                                shownOrigin: "origin-a") == .expired)
        #expect(box.record == nil && Self.keys(Self.drawn(next, box.record, at: 310)))
    }

    // MARK: Without the brain

    @Test("Without the brain nothing changes: no step from a record, no tap held back")
    func withoutTheBrain() throws {
        var phone = Self.offer(), later = Self.offer(at: 6)
        phone.updatedAt = nil; later.updatedAt = nil
        let failed = try Self.record(.accept, on: phone, ends: .failed("no"))
        let running = try Self.record(.accept, on: phone)
        #expect(Self.drawn(later, failed, at: 6) == later)
        #expect(!cpLiveTapWaits(running, kind: .leave, on: later, feedback: nil, now: Self.at(3)))
        let shown = try Self.working(.accept, on: phone)
        #expect(Self.refreshed(later, over: shown, running, at: 6)
                == cpLiveKeepingWorking(later, over: shown, running: true, now: Self.at(6)))
        guard case .plain = cpLiveRedraw(later) else { Issue.record("a step write without the brain's time"); return }
    }

    // MARK: Wiring (the app's side, read from its source)

    private static func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    @Test("The app keeps the step on every refresh, ends it itself, and holds a tap back before it opens")
    func wiring() throws {
        let controller = try Self.source("Shared/CpLiveActivityController.swift")
        #expect(controller.contains("cpLiveRefreshed(content, over: shown"))
        #expect(controller.components(separatedBy: "endAtDeadline(token: token, until: until)").count == 3)
        #expect(controller.contains("shown.pendingStep == nil, shown.updatedAt != nil {"))
        #expect(controller.contains("redraws: true)"))
        let widget = try Self.source("HearthWidgets/CpLiveActivityWidget.swift")
        #expect(widget.contains("record: record, feedback:"))
        let intents = try Self.source("Shared/CpConfirmIntents.swift")
        let open = try #require(intents.components(separatedBy: "struct CpLiveConfirmOpenIntent").dropFirst().first)
        let held = try #require(open.range(of: "await cpLiveTapHeld("))
        let opens = try #require(open.range(of: "CpPendingConfirmStore.open("))
        #expect(held.lowerBound < opens.lowerBound)
        let wait = try #require(intents.components(separatedBy: "func cpLiveTapHeld(").dropFirst().first)
        let redraw = try #require(wait.range(of: "drawRun(token: record.token, held: true)"))
        let asks = try #require(wait.range(of: "cpLiveRunningRow("))
        let again = try #require(wait.range(of: "now.sending?.runId == sending.runId"))
        let acts = try #require(wait.range(of: "switch cpLiveWaitingTap("))
        #expect(wait.contains("if done { .finished } else { await cpLiveRunningRow("), "known to have gone through: only the card is read")
        #expect(redraw.lowerBound < asks.lowerBound, "the tap is answered before the brain is asked")
        #expect(asks.lowerBound < again.lowerBound && again.lowerBound < acts.lowerBound, "the same run, checked after the answer")
        #expect(controller.contains("base.updatedAt != shown.updatedAt"), "never the taken offer's keys")
        #expect(wait.prefix(200).contains("CpBrainModeCache.runsChargePoint"))
        #expect(try Self.source("Shared/CpPendingConfirmStore.swift").contains("record.deadline = CpLiveActivityController.shownContent?.deadline"))
    }
}
