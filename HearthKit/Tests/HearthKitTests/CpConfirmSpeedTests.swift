import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// The second tap on a confirm step leaves the step at once (owner, 2026-12-15: "it should go back
/// once the action is taken … or at least show that it is working"). WidgetKit does not redraw a
/// widget while its App Intent runs, so the answer intent hands the command off once the brain
/// has it (its 202) and returns; the card then draws "Joining…" until the brain's push, a re-read,
/// or the feedback's own deadline settles it.
@Suite("ChargePoint confirm speed")
struct CpConfirmSpeedTests {
    private typealias F = CpBrainFixture
    private static let t0 = CpBrainFixture.t0
    private static let joinId = "1a2b3c4d-0000-4000-8000-0000000000a1"

    // MARK: The command says when the brain has it

    @Test func onSentFiresOnceThePostIsAnsweredLongBeforeTheRowFinishes() async throws {
        let marks = Marks()
        let calls = CpBrainCommandCalls(send: { _, id, _, _ in
            await marks.add("posted")
            return .accepted(requestId: id)
        }, snapshotJson: {
            await marks.add("read")
            // The row finishes on the third read: about 3 s of polling after the 202.
            let finished = await marks.count("read") >= 3
            return try JSONSerialization.data(withJSONObject: ["requests": [
                ["id": Self.joinId, "outcome": finished ? "finished" : "running"]]])
        })
        let result = await CpBrainCommandRun.run(.action("join")!, target: nil, requestId: Self.joinId, calls: calls,
                                                 sleep: { _ in }, onSent: { await marks.add("sent") })
        #expect(result == .done)
        #expect(await marks.all == ["posted", "sent", "read", "read", "read"],
                "sent right after the 202, before any wait on the row")
    }

    @Test func onSentFiresForARefusalToo() async throws {
        let marks = Marks()
        let calls = CpBrainCommandCalls(send: { _, _, _, _ in .watchOnly }, snapshotJson: { Data() })
        let result = await CpBrainCommandRun.run(.action("join")!, target: nil, requestId: Self.joinId, calls: calls,
                                                 sleep: { _ in }, onSent: { await marks.add("sent") })
        #expect(result == .failed(CpBrainCommandText.watchOnly))
        #expect(await marks.all == ["sent"])
    }

    @Test func joinAndAutoSaysSentAtTheJoinsAnswerAndStillSendsAutoOnAfterTheJoinFinished() async throws {
        let marks = Marks()
        let ids = ["1a2b3c4d-0000-4000-8000-0000000000b1", "1a2b3c4d-0000-4000-8000-0000000000b2"]
        let calls = CpBrainCommandCalls(send: { word, id, _, _ in
            await marks.add("post \(word)")
            return .accepted(requestId: id)
        }, snapshotJson: {
            try JSONSerialization.data(withJSONObject: ["requests": ids.map { ["id": $0, "outcome": "finished"] }])
        })
        let next = IdQueue(ids)
        let result = await CpBrainCommandRun.runSteps(try #require(CpBrainCommandRequest.autoSteps("join")), calls: calls,
                                                      requestId: { next.pop() }, sleep: { _ in },
                                                      onSent: { await marks.add("sent") })
        #expect(result == .done)
        let all = await marks.all
        #expect(all.first == "post join")
        #expect(all.dropFirst().first == "sent", "the join's 202 is the hand-off")
        #expect(all.contains("post autoOn"), "autoOn still goes, once the join finished")
    }

    // MARK: The hand-off returns early and the command runs on

    /// Ordering, not wall-clock time (a loaded CI host made `< 1.5 s` flaky): the command holds on
    /// a gate only the test opens, and the bound is an hour, so returning at all is returning at
    /// the sent mark. The time limit only stops a hang.
    @Test(.timeLimit(.minutes(1)))
    func theHandOffReturnsAtTheSentMarkAndTheCommandFinishesAfter() async {
        let marks = Marks()
        let rest = HandOffGate()
        let task = await CpCommandHandoff.start(bound: 3600) { onSent in
            await marks.add("posted")
            await onSent()
            await rest.wait()
            await marks.add("finished")
        }
        #expect(await marks.all == ["posted"], "returned at the hand-off, before the command's end")
        await rest.open()
        await task.value
        #expect(await marks.all == ["posted", "finished"], "the command ran on to its end")
    }

    /// The command never says sent and never ends (an hour), so only the 0.2 s bound can return
    /// it; it never returns before the bound (a lower bound cannot flake on a loaded host).
    @Test(.timeLimit(.minutes(1)))
    func theHandOffNeverWaitsPastItsBound() async {
        let marks = Marks()
        let started = ContinuousClock.now
        let task = await CpCommandHandoff.start(bound: 0.2) { _ in
            try? await Task.sleep(for: .seconds(3600))
            await marks.add("finished")
        }
        #expect(ContinuousClock.now - started >= .milliseconds(200), "not before its bound")
        #expect(await marks.all.isEmpty, "returned at the bound, the command still running")
        task.cancel()
    }

    /// The bound is an hour, so returning at all is returning at the command's own end: the
    /// hand-off never waits for its timeout once the command is done (ordering, no wall clock).
    @Test(.timeLimit(.minutes(1)))
    func aCommandThatEndsWithoutSayingSentEndsTheHandOff() async {
        let marks = Marks()
        let task = await CpCommandHandoff.start(bound: 3600) { _ in await marks.add("ended") }
        #expect(await marks.all == ["ended"], "returned once the command ended, not at its bound")
        await task.value
    }

    @Test func theBoundIsAFewSeconds() {
        #expect(CpCommandHandoff.bound <= 5, "long enough for the 202 (about 0.7 s on the sandbox), never a long wait")
        #expect(CpCommandHandoff.bound >= 2)
    }

    // MARK: The card redraws by itself while a command runs

    private static func feedback(begun at: Date = t0, command: String = "join") throws -> CpBrainCommandFeedback {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("cp-confirm-speed-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CpBrainCommandFeedbackStore(storage: CpBrainModeFileStorage(
            directory: folder, name: CpBrainCommandFeedbackStore.recordName,
            maximumBytes: CpBrainCommandFeedbackStore.maximumBytes))
        try store.begin(scope: F.scope, command: command, requestId: joinId, at: at)
        return try #require(store.current(scope: F.scope))
    }

    @Test func aRunningCommandIsDrawnWorkingThenAsUnansweredAtItsDeadlineWithNoReload() throws {
        let running = try Self.feedback()
        let card = F.iPhoneDisplay(F.state(.notQueued))
        #expect(running.isRunning)
        let dates = running.redrawDates(after: Self.t0)
        let deadline = Self.t0.addingTimeInterval(CpBrainCommandFeedback.pendingFor)
        #expect(dates.first == deadline)
        #expect(running.applied(to: card, now: Self.t0.addingTimeInterval(1)).working, "Joining… at once")
        let atDeadline = running.applied(to: card, now: deadline)
        #expect(!atDeadline.working)
        #expect(atDeadline.sub == cpCardNoAnswerCaption, "no answer, never a frozen Joining… nor a failure nobody knows of")
        #expect(dates.last == deadline.addingTimeInterval(CpBrainCommandFeedback.failureShownFor))
        #expect(running.applied(to: card, now: dates.last!) == card, "then the card as the brain draws it")
    }

    @Test func aRunningCommandAsksForAReadSoonAndAnEndedOneDoesNot() throws {
        let running = try Self.feedback()
        #expect(running.reloadBy(now: Self.t0.addingTimeInterval(2))
                == Self.t0.addingTimeInterval(2 + CpBrainCommandFeedback.recheckAfter))
        #expect(CpBrainCommandFeedback.recheckAfter < CpBrainCommandFeedback.pendingFor)
        let failed = running.ended(.failed("ChargePoint refused"), at: Self.t0.addingTimeInterval(11))
        #expect(!failed.isRunning)
        #expect(failed.reloadBy(now: Self.t0.addingTimeInterval(12)) == nil)
        #expect(failed.redrawDates(after: Self.t0.addingTimeInterval(12))
                == [Self.t0.addingTimeInterval(11 + CpBrainCommandFeedback.failureShownFor)])
    }

    @Test func noRedrawsAreAskedForPastOnes() throws {
        let running = try Self.feedback()
        #expect(running.redrawDates(after: Self.t0.addingTimeInterval(10_000)).isEmpty)
    }

    // MARK: The Live Activity's key row says the command is running

    /// An offer with a snooze left: Accept beside Snooze.
    private static func liveOffer() -> CpLiveContent {
        CpLiveContent(phase: .offer, word: "You're up", deadline: t0.addingTimeInterval(165), charger: "SEA41-29",
                      site: "Work", snoozesLeft: 1, autoOn: false, origin: "origin-a", checkedAt: t0, updatedAt: t0)
    }

    @Test func theWorkingStepTakesTheKeysPlaceWithTheCardsRunningWord() throws {
        let shown = Self.liveOffer()
        #expect(shown.keys.map(\.command) == ["accept", "snooze"])
        let until = Self.t0.addingTimeInterval(CpBrainCommandFeedback.pendingFor)
        let working = try #require(cpLiveWorkingContent(shown: shown, stored: nil, answer: "perform:accept", origin: "origin-a",
                                                        token: "tok", until: until))
        #expect(cpLiveWorkingLabel(working) == "Accepting…")
        #expect(working.stepUntil == until)
        #expect(working.activityStaleDate == min(until, shown.activityStaleDate ?? until),
                "it reverts to the keys by itself if nothing settles it")
        #expect(cpLiveStepButtons(working) == nil, "nothing to tap while it runs")
        #expect(cpLiveWorkingLabel(working.withoutStep) == nil)
        #expect(cpLiveWorkingLabel(shown.showing(CpLiveStep(kind: "accept", token: "tok"), until: until)) == nil,
                "a confirm step is not a working one")
    }

    @Test func aWorkingStepIsNotDrawnWhenTheKeyChangedUnderIt() {
        let shown = Self.liveOffer()
        #expect(cpLiveWorkingContent(shown: shown, stored: nil, answer: "perform:accept", origin: "another-origin",
                                     token: "tok", until: Self.t0) == nil)
        #expect(cpLiveWorkingContent(shown: shown, stored: nil, answer: "perform:leave", origin: "origin-a",
                                     token: "tok", until: Self.t0) == nil, "no Leave key while a snooze is left")
    }

    @Test func aRefreshOfTheSameStateKeepsTheWorkingStepOnlyWhileTheCommandRuns() throws {
        let shown = Self.liveOffer()
        let until = Self.t0.addingTimeInterval(CpBrainCommandFeedback.pendingFor)
        let working = try #require(cpLiveWorkingContent(shown: shown, stored: nil, answer: "perform:accept", origin: "origin-a",
                                                        token: "tok", until: until))
        let now = Self.t0.addingTimeInterval(2)
        #expect(cpLiveKeepingWorking(shown, over: working, running: true, now: now) == working,
                "a widget reload mid-command leaves Accepting…")
        #expect(cpLiveKeepingWorking(shown, over: working, running: false, now: now) == shown,
                "once the command ended (a failure), the keys come back")
        #expect(cpLiveFailedButtons(cpLiveKeepingWorking(shown, over: working, running: true, now: until))?.title
                == cpLiveNoAnswerTitle, "its time ran out: no answer, never the keys (review round 3)")
        var held = shown
        held.phase = .held; held.word = "On hold"; held.updatedAt = Self.t0.addingTimeInterval(9)
        #expect(cpLiveKeepingWorking(held, over: working, running: true, now: now) == held, "a new state replaces it")
        #expect(cpLiveKeepingWorking(shown, over: shown, running: true, now: now) == shown, "no working step: as read")
    }

    @Test func aFailedRunOnTheActivitySaysSoWithTryAgainAndCancelAndARefreshKeepsIt() throws {
        let shown = Self.liveOffer()
        let until = Self.t0.addingTimeInterval(CpBrainCommandFeedback.pendingFor)
        let working = try #require(cpLiveWorkingContent(shown: shown, stored: nil, answer: "perform:accept", origin: "origin-a",
                                                        token: "tok", until: until))
        let failUntil = Self.t0.addingTimeInterval(20 + CpBrainCommandFeedback.failureShownFor)
        let failed = try #require(cpLiveFailedContent(shown: working, answer: "perform:accept", token: "tok",
                                                      until: failUntil))
        let row = try #require(cpLiveFailedButtons(failed))
        #expect(row.title == "Couldn't accept")
        #expect(row.buttons.map(\.title) == ["Try again", "Cancel"])
        #expect(row.buttons.first?.answer == .choose(.perform("accept")))
        #expect(cpLiveWorkingLabel(failed) == nil && cpLiveStepButtons(failed) == nil)
        let now = Self.t0.addingTimeInterval(25)
        #expect(cpLiveKeepingWorking(shown, over: failed, running: false, now: now) == failed,
                "a refresh of the same state never wipes the failure before it is seen")
        #expect(cpLiveKeepingWorking(shown, over: failed, running: false, now: failUntil) == shown)
        #expect(cpLiveFailedContent(shown: working, answer: "perform:accept", token: "other", until: failUntil) == nil,
                "only over its own step")
    }

    @Test func aStaleWorkingStepIsDrawnAsNoAnswerNeverTheKeys() throws {
        let shown = Self.liveOffer()
        let until = Self.t0.addingTimeInterval(CpBrainCommandFeedback.pendingFor)
        let working = try #require(cpLiveWorkingContent(shown: shown, stored: nil, answer: "perform:accept",
                                                        origin: "origin-a", token: "tok", until: until))
        #expect(cpLiveDrawn(working, stale: false) == working)
        let drawn = cpLiveDrawn(working, stale: true)
        let row = try #require(cpLiveFailedButtons(drawn), "no answer, with Try again and Cancel")
        #expect(row.title == cpLiveNoAnswerTitle)
        #expect(row.buttons.map(\.title) == ["Try again", "Cancel"])
        #expect(row.buttons.first?.answer == .choose(.perform("accept")))
        #expect(row.token == "tok")
        #expect(cpLiveDrawn(shown.showing(CpLiveStep(kind: "accept", token: "t"), until: until), stale: true) == shown,
                "a stale confirm step still goes back to the keys")
        #expect(cpLiveWorkingLabel(working) == "Accepting…")
        let snoozing = try #require(cpLiveWorkingContent(shown: shown, stored: nil, answer: "perform:snooze:30",
                                                         origin: "origin-a", token: "tok", until: until))
        #expect(cpLiveWorkingLabel(snoozing) == "Snoozing…")
    }

    @Test func pastItsDeadlineARefreshKeepsNoAnswerNeverTheKeys() throws {
        let shown = Self.liveOffer()
        let until = Self.t0.addingTimeInterval(CpBrainCommandFeedback.pendingFor)
        let working = try #require(cpLiveWorkingContent(shown: shown, stored: nil, answer: "perform:accept",
                                                        origin: "origin-a", token: "tok", until: until))
        let late = until.addingTimeInterval(5)
        let refreshed = cpLiveKeepingWorking(shown, over: working, running: true, now: late)
        let row = try #require(cpLiveFailedButtons(refreshed), "no answer, kept")
        #expect(row.title == cpLiveNoAnswerTitle && row.token == "tok")
        #expect(refreshed.stepUntil == nil, "no time of its own: it never goes stale back to the keys")
        // And again, an hour on: still no answer, until the brain's state changes or Cancel.
        let later = cpLiveKeepingWorking(shown, over: refreshed, running: false, now: late.addingTimeInterval(3600))
        #expect(cpLiveFailedButtons(later)?.title == cpLiveNoAnswerTitle)
        var held = shown
        held.phase = .held; held.word = "On hold"; held.updatedAt = Self.t0.addingTimeInterval(90)
        #expect(cpLiveKeepingWorking(held, over: refreshed, running: true, now: late) == held, "a new state replaces it")
        #expect(cpLiveDrawn(refreshed, stale: true) == refreshed, "stale, it stays no answer")
    }

    @Test func aConfirmStepWhoseChoiceRunsDrawsWorkingFromTheRecordNeverTheKeys() {
        let shown = Self.liveOffer()
        let until = Self.t0.addingTimeInterval(10)
        let confirm = shown.showing(CpLiveStep(kind: "accept", token: "tok"), until: until)
        let running = (token: "tok", answer: "perform:accept")
        #expect(cpLiveWorkingLabel(cpLiveDrawn(confirm, stale: false, sending: running)) == "Accepting…",
                "the working step could not be written: drawn from the record")
        #expect(cpLiveFailedButtons(cpLiveDrawn(confirm, stale: true, sending: running))?.title == cpLiveNoAnswerTitle,
                "stale: no answer, not Accept and Snooze")
        #expect(cpLiveDrawn(confirm, stale: true, sending: nil) == shown, "an unanswered confirm step still reverts")
        #expect(cpLiveDrawn(confirm, stale: false, sending: (token: "other", answer: "perform:accept")) == confirm)
    }

    @Test func theWorkingWordsAreTheCardsOwn() {
        let display = F.iPhoneDisplay(F.offered)
        for command in ["accept", "snooze", "leave"] {
            let running = cpApplyingOperation(display, CpOperation(command: command, startedAt: Self.t0), now: Self.t0)
            let word = running.deadline != nil ? running.statusLine : running.sub
            #expect(cpLiveWorkingWord(command) == word, "\(command): the widget's running word")
        }
    }
}

actor Marks {
    private(set) var all: [String] = []
    func add(_ mark: String) { all.append(mark) }
    func count(_ mark: String) -> Int { all.filter { $0 == mark }.count }
}

private final class IdQueue: @unchecked Sendable {
    private let lock = NSLock()
    private var ids: [String]
    init(_ ids: [String]) { self.ids = ids }
    func pop() -> String { lock.withLock { ids.isEmpty ? UUID().uuidString.lowercased() : ids.removeFirst() } }
}

/// Review of #202 (critical): an early tap on the Live Activity's step gets the same feedback as
/// the widget's: the step's choices keep their titles and the step carries "Tap again".
@Suite struct CpLiveEarlyTapTests {
    private static let t0 = CpBrainFixture.t0

    private static func stepShown(revision: Int? = 0) -> CpLiveContent {
        var content = CpLiveContent(phase: .offer, word: "You're up", deadline: t0.addingTimeInterval(165),
                                    charger: "SEA41-29", site: "Work", snoozesLeft: 1, autoOn: false,
                                    origin: "origin-a", checkedAt: t0, updatedAt: t0)
            .showing(CpLiveStep(kind: "accept", token: "tok"), until: t0.addingTimeInterval(10))
        content.stepRevision = revision
        return content
    }

    @Test func cpLiveDrawnCarriesTheEarlyTapAsACaptionAndKeepsTheTitles() throws {
        let shown = Self.stepShown()
        let plain = try #require(cpLiveStepButtons(shown))
        #expect(cpLiveStepCaption(shown) == nil)
        let drawn = cpLiveDrawn(shown, stale: false, earlyTap: (token: "tok", at: Self.t0.addingTimeInterval(0.4)))
        #expect(cpLiveStepCaption(drawn) == cpConfirmTapAgainTitle)
        let buttons = try #require(cpLiveStepButtons(drawn))
        #expect(buttons.buttons == plain.buttons, "titles unchanged: Not yet, Accept")
        #expect(buttons.token == "tok")
        // Another step's early tap draws nothing; a stale step draws the keys.
        #expect(cpLiveStepCaption(cpLiveDrawn(shown, stale: false, earlyTap: (token: "other", at: Self.t0))) == nil)
        #expect(cpLiveDrawn(shown, stale: true, earlyTap: (token: "tok", at: Self.t0)).pendingStep == nil)
    }

    /// The redraw is one local write of the same content in the step's band, and only while the
    /// writes the step still needs (its working step, its failure, its close) keep their room.
    @Test func theEarlyTapRedrawNeverTakesTheStepsOwnWrites() throws {
        let shown = Self.stepShown(revision: 3)
        let next = try #require(cpLiveEarlyTapContent(shown: shown, token: "tok"))
        #expect(cpLiveStepCaption(next) == cpConfirmTapAgainTitle)
        guard case .step(let written, _) = cpLiveLocalWrite(next, over: shown) else {
            Issue.record("not a step write in the band")
            return
        }
        #expect(written.stepRevision == 4)
        #expect(4 + CP_LIVE_EARLY_TAP_RESERVE <= CP_LIVE_STEP_MAX_REVISION)
        // Once per step: a second early tap writes nothing more.
        #expect(cpLiveEarlyTapContent(shown: written, token: "tok") == nil)
        // Near the band's end the redraw is skipped, so the answer and the close still fit.
        let full = Self.stepShown(revision: CP_LIVE_STEP_MAX_REVISION - CP_LIVE_EARLY_TAP_RESERVE)
        #expect(cpLiveEarlyTapContent(shown: full, token: "tok") == nil)
        // Not this step's tap: nothing.
        #expect(cpLiveEarlyTapContent(shown: shown, token: "other") == nil)
    }
}

/// Opens once, from the test: a command held on it ends only when the test lets it.
private actor HandOffGate {
    private var opened = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiting.append($0) }
    }

    func open() {
        opened = true
        waiting.forEach { $0.resume() }
        waiting = []
    }
}
