import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// The step stays while its choice runs (owner, 2026-12-15): loading at once, the card back only on
/// Hearth Brain's acknowledgement, and a failure (or no answer by the deadline) shown on the step
/// with Try again and Cancel. A tap while it loads sends nothing; Try again after no answer is the
/// same request, sent only if the brain has no row of it (review, 2026-12-15: exactly once).
@Suite("ChargePoint confirm step while its choice runs")
struct CpConfirmSendingTests {
    private typealias F = CpBrainFixture
    private static let opened = CpPendingConfirmTests.opened
    private static let origin = CpPendingConfirmTests.origin
    private static let token = CpPendingConfirmTests.token
    private static let join = CpConfirmAnswer.choose(.perform("join"))
    private static let requestId = "1a2b3c4d-0000-4000-8000-0000000000c1"

    private static func at(_ seconds: TimeInterval) -> Date { opened.addingTimeInterval(seconds) }

    /// The brain's feedback as `CpBrainCommands.send` writes it for `requestId`: begun, then `result`.
    private static func feedback(_ command: String = "join", requestId: String = requestId, begun: TimeInterval,
                                 result: CpBrainCommandResult? = nil, ended: TimeInterval = 0) throws -> CpBrainCommandFeedback {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("cp-confirm-sending-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CpBrainCommandFeedbackStore(storage: CpBrainModeFileStorage(
            directory: folder, name: CpBrainCommandFeedbackStore.recordName,
            maximumBytes: CpBrainCommandFeedbackStore.maximumBytes))
        try store.begin(scope: F.scope, command: command, requestId: requestId, at: at(begun))
        if let result { try store.finish(requestId: requestId, result: result, at: at(ended)) }
        return try #require(store.latest(scope: F.scope))
    }

    /// The join step opened at 0 s and answered Join at 2 s, as run-1 with `requestId`.
    private static func answeredJoin(_ book: MemoryBook) throws {
        book.records[.widget] = try CpPendingConfirmTests.open(.join)
        let outcome = book.book.answer(.widget, token: token, answer: join, now: at(2), runId: "run-1",
                                       requestIds: [requestId])
        #expect(outcome == .send(.perform("join"), origin: origin))
    }

    // MARK: Loading, then the acknowledgement

    @Test func theChoiceTurnsTheStepIntoItsLoadingLookBeforeAnythingIsSent() throws {
        let book = MemoryBook()
        try Self.answeredJoin(book)
        let record = try #require(book.records[.widget])
        #expect(record.sending?.runId == "run-1")
        #expect(record.sending?.requestIds == [Self.requestId], "the request id is made before the send")
        #expect(cpPendingConfirmPhase(record, feedback: nil, now: Self.at(2.2)) == .loading)
        let keys = cpPendingConfirmSendingButtons(record, phase: .loading)
        #expect(keys.map(\.title) == ["Auto-run", "Joining…", "Cancel"], "the tapped key reads its running word")
        #expect(book.book.shown(.widget, now: Self.at(12)) != nil, "past the asking step's 10 s, it still shows")
    }

    @Test func aTapWhileLoadingIsIgnoredAndSendsNothing() throws {
        let book = MemoryBook()
        try Self.answeredJoin(book)
        let before = book.records[.widget]
        for answer in [Self.join, .choose(.setAuto(.join)), .cancel] {
            #expect(book.book.answer(.widget, token: Self.token, answer: answer, now: Self.at(3)) == .busy)
        }
        #expect(book.records[.widget] == before, "the step keeps loading")
    }

    @Test func loadingThenTheBrainsAcknowledgementThenTheCard() throws {
        let book = MemoryBook()
        try Self.answeredJoin(book)
        let running = try Self.feedback(begun: 2.1)
        #expect(book.book.shown(.widget, now: Self.at(5), feedback: running) != nil, "loading while it runs")
        let done = try Self.feedback(begun: 2.1, result: .done, ended: 13)
        #expect(book.book.shown(.widget, now: Self.at(13.5), feedback: done) == nil, "back to the card")
        #expect(book.records[.widget] == nil)
    }

    @Test func theRunsOwnDoneClosesTheStep() throws {
        let book = MemoryBook()
        try Self.answeredJoin(book)
        #expect(cpConfirmSendEnd(result: .done) == .done)
        let kept = try #require(book.book.finish(.widget, token: Self.token, runId: "run-1", end: .done, now: Self.at(13)),
                                "kept as done (0.3.12): it may say Finding your place…")
        #expect(kept.sending?.doneAt == Self.at(13))
        let requestId = try #require(kept.sending?.requestId)
        #expect(cpPendingConfirmPhase(kept, feedback: nil, now: Self.at(14), readingAfter: requestId) == .finding)
        #expect(book.book.shown(.widget, now: Self.at(14), readingAfter: requestId) != nil, "still the step while the brain reads")
        #expect(book.book.shown(.widget, now: Self.at(14)) == nil, "then the card")
        #expect(book.records[.widget] == nil)
    }

    @Test func anotherRequestsFeedbackIsNeverThisRunsAcknowledgement() throws {
        let book = MemoryBook()
        try Self.answeredJoin(book)
        let record = try #require(book.records[.widget])
        let other = try Self.feedback(requestId: "1a2b3c4d-0000-4000-8000-0000000000ff", begun: 2.5, result: .done, ended: 3)
        #expect(cpPendingConfirmPhase(record, feedback: other, now: Self.at(4)) == .loading)
    }

    // MARK: Failures stay on the step

    @Test func loadingThenAFailureShownOnTheStepWithTryAgainAndCancel() throws {
        let book = MemoryBook()
        try Self.answeredJoin(book)
        let end = cpConfirmSendEnd(result: .failed("ChargePoint refused the join"))
        #expect(end == .failed("ChargePoint refused the join"))
        let record = try #require(book.book.finish(.widget, token: Self.token, runId: "run-1", end: end, now: Self.at(8)))
        let phase = try #require(cpPendingConfirmPhase(record, feedback: nil, now: Self.at(9)))
        #expect(phase == .failed("ChargePoint refused the join"))
        #expect(cpConfirmFailedTitle(.perform("join")) == "Couldn't join")
        let keys = cpPendingConfirmSendingButtons(record, phase: phase)
        #expect(keys.map(\.title) == ["Try again", "Cancel"])
        #expect(keys.first?.answer == Self.join, "Try again sends the same choice")
        #expect(book.book.shown(.widget, now: Self.at(60)) != nil, "the failure stays on the step")
    }

    @Test func aFailureTheRunNeverSawIsReadFromTheBrainsFeedback() throws {
        let book = MemoryBook()
        try Self.answeredJoin(book)
        let record = try #require(book.records[.widget])
        let failed = try Self.feedback(begun: 2.1, result: .failed("Not in line"), ended: 9)
        #expect(cpPendingConfirmPhase(record, feedback: failed, now: Self.at(20)) == .failed("Not in line"))
    }

    @Test func noHomeAssistantOrARefusalIsAFailureOnTheStepNeverTheCard() {
        #expect(cpConfirmSendEnd(result: .failed(CpBrainText.unreachable)) == .failed(CpBrainText.unreachable))
        #expect(cpConfirmSendEnd(result: .failed(CpBrainCommandText.cardChanged)) == .failed(CpBrainCommandText.cardChanged))
    }

    // MARK: A timeout is no answer, never the card (review item 1)

    @Test func aLostAcceptedOrARowNotSeenInTimeKeepsLoadingThenShowsNoAnswerAtTheDeadline() throws {
        let book = MemoryBook()
        try Self.answeredJoin(book)
        // The phone's wait ended with the brain never seen: CpBrainCommandRun's timeout.
        let end = cpConfirmSendEnd(result: .failed(CpBrainCommandText.timeout))
        #expect(end == .unsettled, "not known is not done")
        let record = try #require(book.book.finish(.widget, token: Self.token, runId: "run-1", end: end, now: Self.at(17)))
        let sending = try #require(record.sending)
        let timedOut = try Self.feedback(begun: 2.1, result: .failed(CpBrainCommandText.timeout), ended: 17)
        #expect(cpPendingConfirmPhase(record, feedback: timedOut, now: Self.at(20)) == .loading)
        #expect(cpPendingConfirmPhase(record, feedback: timedOut, now: sending.deadline) == .noAnswer)
        let keys = cpPendingConfirmSendingButtons(record, phase: .noAnswer)
        #expect(keys.map(\.title) == ["Try again", "Cancel"])
        #expect(book.book.shown(.widget, now: sending.deadline.addingTimeInterval(60), feedback: timedOut) != nil,
                "no answer stays on the step")
        #expect(cpConfirmNoAnswerTitle == "No answer from ChargePoint")
    }

    @Test func aRunWhoseProcessTimeRanOutKeepsLoadingThenShowsNoAnswer() throws {
        let book = MemoryBook()
        try Self.answeredJoin(book)
        // The expiring activity cancelled the command: no result, or the run's stillRunning.
        #expect(cpConfirmSendEnd(result: nil) == .unsettled)
        #expect(cpConfirmSendEnd(result: .stillRunning) == .unsettled)
        let record = try #require(book.book.finish(.widget, token: Self.token, runId: "run-1", end: .unsettled,
                                                   now: Self.at(30)))
        let deadline = try #require(record.sending?.deadline)
        #expect(cpPendingConfirmPhase(record, feedback: nil, now: Self.at(31)) == .loading)
        #expect(cpPendingConfirmPhase(record, feedback: nil, now: deadline) == .noAnswer)
        let late = try Self.feedback(begun: 2.1, result: .done, ended: 80)
        #expect(cpPendingConfirmPhase(record, feedback: late, now: Self.at(81)) == .done,
                "the brain finished it after all: the card")
    }

    // MARK: Try again (review item 2)

    @Test func tryAgainAfterNoAnswerIsTheSameRequestCheckedFirst() throws {
        let book = MemoryBook()
        try Self.answeredJoin(book)
        let deadline = try #require(book.records[.widget]?.sending?.deadline)
        let outcome = book.book.answer(.widget, token: Self.token, answer: Self.join, now: deadline, runId: "run-2",
                                       requestIds: ["a-new-id-never-used"])
        #expect(outcome == .retry(.perform("join"), origin: Self.origin))
        let retried = try #require(book.records[.widget]?.sending)
        #expect(retried.requestIds == [Self.requestId], "the original request id, so the brain refuses a repeat")
        #expect(retried.runId == "run-2" && retried.startedAt == deadline)
        #expect(cpPendingConfirmPhase(try #require(book.records[.widget]), feedback: nil, now: deadline.addingTimeInterval(1))
                == .loading, "loading again, so Try again can't be tapped twice")
        #expect(book.book.answer(.widget, token: Self.token, answer: Self.join, now: deadline.addingTimeInterval(2)) == .busy)
    }

    @Test func theBrainsRowDecidesWhatTryAgainDoes() {
        #expect(cpConfirmRetryStep(.running) == .wait, "still running: send nothing")
        #expect(cpConfirmRetryStep(.finished) == .settled(.done))
        #expect(cpConfirmRetryStep(.ended("Not in line")) == .settled(.failed("Not in line")))
        #expect(cpConfirmRetryStep(nil) == .resend, "no row: the same request again")
    }

    @Test func aLostPostThenTryAgainReachesTheBrainExactlyOnce() async throws {
        let brain = DedupBrain(losesFirstPost: true)
        let request = try #require(CpBrainCommandRequest.action("join"))
        // The first POST never reached the brain: no row; the phone's wait ends without one.
        let first = await CpBrainCommandRun.run(request, target: nil, requestId: Self.requestId, calls: brain.calls,
                                                window: 0.2, sleep: { _ in try? await Task.sleep(for: .milliseconds(20)) })
        #expect(cpConfirmSendEnd(result: first) == .unsettled)
        // Try again: the row is read first (none), then the SAME request goes again.
        #expect(cpConfirmRetryStep(brain.row(Self.requestId)) == .resend)
        let second = await CpBrainCommandRun.run(request, target: nil, requestId: Self.requestId, calls: brain.calls,
                                                 sleep: { _ in })
        #expect(second == .done)
        #expect(brain.ran == [Self.requestId], "one command at the brain")
    }

    @Test func aRunningRowThenTryAgainSendsNothing() async throws {
        let brain = DedupBrain(losesFirstPost: false, finishes: false)
        let request = try #require(CpBrainCommandRequest.action("join"))
        // The brain took it (its 202 arrived) and is still running it when the phone stops waiting.
        _ = await CpBrainCommandRun.run(request, target: nil, requestId: Self.requestId, calls: brain.calls,
                                        window: 0.2, sleep: { _ in try? await Task.sleep(for: .milliseconds(20)) })
        let posts = brain.posts
        #expect(cpConfirmRetryStep(brain.row(Self.requestId)) == .wait)
        #expect(brain.posts == posts, "Try again while it runs sends nothing")
        #expect(brain.ran == [Self.requestId])
    }

    @Test func tryAgainAfterAFailureIsANewRequestAndCancelCloses() throws {
        let book = MemoryBook()
        try Self.answeredJoin(book)
        book.book.finish(.widget, token: Self.token, runId: "run-1", end: .failed("No connection"), now: Self.at(8))
        #expect(book.book.answer(.widget, token: Self.token, answer: .choose(.setAuto(.join)), now: Self.at(9))
                == .notCurrent, "only Try again's choice")
        #expect(book.book.answer(.widget, token: Self.token, answer: Self.join, now: Self.at(9), runId: "run-2",
                                 requestIds: ["1a2b3c4d-0000-4000-8000-0000000000c2"])
                == .send(.perform("join"), origin: Self.origin), "it failed at the brain: a new attempt")
        let retried = try #require(book.records[.widget]?.sending)
        #expect(retried.runId == "run-2" && retried.failure == nil && retried.requestIds == ["1a2b3c4d-0000-4000-8000-0000000000c2"])
        // The first run's late end leaves the new run alone.
        book.book.finish(.widget, token: Self.token, runId: "run-1", end: .done, now: Self.at(10))
        #expect(book.records[.widget]?.sending?.runId == "run-2")
        book.book.finish(.widget, token: Self.token, runId: "run-2", end: .failed("No connection"), now: Self.at(12))
        #expect(book.book.answer(.widget, token: Self.token, answer: .cancel, now: Self.at(13)) == .cancelled)
        #expect(book.records[.widget] == nil)
    }

    /// QA-416: the brain sent it and ChargePoint never confirmed. Not known, so the step says no answer at once; but that
    /// request is over at the brain, so Try again is a new one (the same id would only read the same end again).
    @Test(arguments: [true, false])
    func whenChargePointNeverConfirmedTheStepSaysNoAnswerAndTryAgainIsANewRequest(runSawIt: Bool) throws {
        let book = MemoryBook()
        try Self.answeredJoin(book)
        let feedback = runSawIt ? nil : try Self.feedback(begun: 2.1, result: .failed(CP_ACTION_UNCERTAIN), ended: 8)
        if runSawIt {
            let end = cpConfirmSendEnd(result: .failed(CP_ACTION_UNCERTAIN))
            book.book.finish(.widget, token: Self.token, runId: "run-1", end: end, now: Self.at(8))
        }
        let record = try #require(book.records[.widget])
        #expect(cpPendingConfirmPhase(record, feedback: feedback, now: Self.at(9)) == .noAnswer)
        #expect(book.book.answer(.widget, token: Self.token, answer: Self.join, now: Self.at(9), feedback: feedback, runId: "run-2",
                                 requestIds: ["1a2b3c4d-0000-4000-8000-0000000000c2"]) == .send(.perform("join"), origin: Self.origin))
        #expect(book.records[.widget]?.sending?.requestIds == ["1a2b3c4d-0000-4000-8000-0000000000c2"])
    }

    @Test func theLiveActivitysStepSaysNoAnswerWhenChargePointNeverConfirmed() throws {
        let shown = try #require(cpLiveContent(CpCardSurfaceParityTests.state("ACCEPT_PENDING"), origin: "fixture", checkedAt: CpCardModelTests.now))
        let until = CpCardModelTests.now.addingTimeInterval(300)
        let working = try #require(cpLiveWorkingContent(shown: shown, stored: nil, answer: "perform:accept", origin: "fixture", token: "t", until: until))
        for (line, words) in [(CP_ACTION_UNCERTAIN, cpCardNoAnswerCaption), ("Offer expired", "Couldn't accept · try again")] {
            let ended = try #require(cpLiveFailedContent(shown: working, answer: "perform:accept", token: "t", until: until, line: line))
            #expect(CpCardModel.live(ended, account: nil, now: CpCardModelTests.now).caption?.text == words)
        }
    }

    /// QA-416: Stop, and Join + Auto as one request: a new id after an end ChargePoint never confirmed, the same after no answer.
    @Test(arguments: [(CpConfirmKind.stop, CpConfirmAnswer.choose(.perform("stop"))), (.join, .choose(.setAuto(.join)))])
    func tryAgainAfterAnUnconfirmedEndIsNewForStopAndJoinWithAuto(kind: CpConfirmKind, answer: CpConfirmAnswer) throws {
        guard case .choose(let step) = answer else { return }
        for (end, retry) in [(CpConfirmSendEnd.failed(CP_ACTION_UNCERTAIN), false), (.unsettled, true)] {
            let book = MemoryBook()
            book.records[.widget] = try CpPendingConfirmTests.open(kind)
            #expect(book.book.answer(.widget, token: Self.token, answer: answer, now: Self.at(2), runId: "run-1",
                                     requestIds: [Self.requestId]) == .send(step, origin: Self.origin))
            book.book.finish(.widget, token: Self.token, runId: "run-1", end: end, now: Self.at(8))
            let deadline = try #require(book.records[.widget]?.sending?.deadline)
            let again = book.book.answer(.widget, token: Self.token, answer: answer, now: deadline, runId: "run-2", requestIds: ["new"])
            #expect(again == (retry ? .retry(step, origin: Self.origin) : .send(step, origin: Self.origin)))
            #expect(book.records[.widget]?.sending?.requestIds == [retry ? Self.requestId : "new"])
        }
    }

    /// The written no-answer step stays as it is once stale and over a refresh of the same state; a new state replaces it.
    @Test func theLiveActivitysWrittenNoAnswerStepStandsUntilTheStateChanges() throws {
        let now = CpCardModelTests.now, until = now.addingTimeInterval(300)
        let shown = try #require(cpLiveContent(CpCardSurfaceParityTests.state("ACCEPT_PENDING"), origin: "fixture", checkedAt: now))
        let working = try #require(cpLiveWorkingContent(shown: shown, stored: nil, answer: "perform:accept", origin: "fixture", token: "t", until: until))
        let ended = try #require(cpLiveFailedContent(shown: working, answer: "perform:accept", token: "t", until: until, line: CP_ACTION_UNCERTAIN))
        for stale in [false, true] {
            #expect(cpLiveDrawn(ended, stale: stale) == ended)
        }
        for at in [now.addingTimeInterval(20), until.addingTimeInterval(20)] {
            let kept = cpLiveKeepingWorking(shown, over: ended, running: false, now: at)
            #expect(kept.pendingStep == ended.pendingStep)
            #expect(CpCardModel.live(kept, account: nil, now: now).caption?.text == cpCardNoAnswerCaption)
        }
        let held = try #require(cpLiveContent(CpCardSurfaceParityTests.state("PENDING_PLUG_IN"), origin: "fixture", checkedAt: now))
        #expect(cpLiveKeepingWorking(held, over: ended, running: false, now: now).pendingStep == nil)
    }

    @Test func tryAgainOnACardThatChangedSendsNothing() throws {
        let book = MemoryBook()
        try Self.answeredJoin(book)
        book.book.finish(.widget, token: Self.token, runId: "run-1", end: .failed("No connection"), now: Self.at(8))
        #expect(book.book.answer(.widget, token: Self.token, answer: Self.join, now: Self.at(9),
                                 shownOrigin: "another-card") == .cardChanged)
    }

    // MARK: Join + Auto (review item 3)

    @Test func joinAndAutoIsOneBrainCommandOnABrainThatTakesIt() throws {
        let one = try #require(CpBrainCommandRequest.autoSteps("join", joinAuto: true))
        #expect(one.map(\.word) == ["joinAuto"], "one command: the brain joins and arms Auto itself")
        #expect(one.first?.feedbackName == "join", "the card reads Joining…")
        #expect(cpConfirmRequestCount(.setAuto(.join), joinAuto: true) == 1)
        let older = try #require(CpBrainCommandRequest.autoSteps("join"))
        #expect(older.map(\.word) == ["join", "autoOn"], "a brain before 0.3.11 refuses joinAuto")
        #expect(cpConfirmRequestCount(.setAuto(.join), joinAuto: false) == 2)
        #expect(cpConfirmRequestCount(.perform("leave"), joinAuto: true) == 1)
        #expect(CpBrainViewDecoder.takesJoinAuto(Data(#"{"capabilities":{"joinAuto":true}}"#.utf8)))
        #expect(!CpBrainViewDecoder.takesJoinAuto(Data(#"{"capabilities":{"stop":true}}"#.utf8)))
    }

    @Test func joinAndAutoWaitsForItsLastRequest() throws {
        let book = MemoryBook()
        book.records[.widget] = try CpPendingConfirmTests.open(.join)
        let ids = ["1a2b3c4d-0000-4000-8000-0000000000d1", "1a2b3c4d-0000-4000-8000-0000000000d2"]
        _ = book.book.answer(.widget, token: Self.token, answer: .choose(.setAuto(.join)), now: Self.at(2), runId: "r",
                             requestIds: ids)
        let record = try #require(book.records[.widget])
        let joinDone = try Self.feedback(requestId: ids[0], begun: 2.1, result: .done, ended: 13)
        #expect(cpPendingConfirmPhase(record, feedback: joinDone, now: Self.at(13.2)) == .loading, "Auto is still to go")
        let autoDone = try Self.feedback("auto", requestId: ids[1], begun: 13.3, result: .done, ended: 14.5)
        #expect(cpPendingConfirmPhase(record, feedback: autoDone, now: Self.at(15)) == .done)
        #expect(cpPendingConfirmSendingButtons(record, phase: .loading).first?.title == "Joining…")
    }

    // MARK: Round 3

    @Test func joinAndAutosPlanIsTheTapsWhateverTheBrainSaysLater() {
        #expect(cpConfirmJoinAuto(.setAuto(.join), requestIds: ["a"]), "one id: joinAuto")
        #expect(!cpConfirmJoinAuto(.setAuto(.join), requestIds: ["a", "b"]), "two ids: join then autoOn")
        #expect(!cpConfirmJoinAuto(.perform("join"), requestIds: ["a"]))
        #expect(CpBrainCommandText.line(for: .refused(CP_REQUEST_ID_REUSED)) == CpBrainCommandText.requestIdReused,
                "the brain's refusal of a reused id is said plainly")
    }

    @Test func joinedButAutoNotStartedIsItsOwnStepWithTurnAutoOn() throws {
        let book = MemoryBook()
        book.records[.widget] = try CpPendingConfirmTests.open(.join)
        _ = book.book.answer(.widget, token: Self.token, answer: .choose(.setAuto(.join)), now: Self.at(2), runId: "r",
                             requestIds: [Self.requestId])
        let line = CP_JOIN_AUTO_NOT_STARTED + ": Auto couldn't be saved; nothing changed"
        let record = try #require(book.book.finish(.widget, token: Self.token, runId: "r",
                                                   end: cpConfirmSendEnd(result: .failed(line)), now: Self.at(13)))
        let phase = try #require(cpPendingConfirmPhase(record, feedback: nil, now: Self.at(14)))
        #expect(phase == .joinedWithoutAuto("Auto couldn't be saved; nothing changed"), "never Couldn't join")
        #expect(cpConfirmJoinedNoAutoTitle == "Joined · Auto didn't start")
        let keys = cpPendingConfirmSendingButtons(record, phase: phase)
        #expect(keys.map(\.title) == ["Turn Auto on", "Cancel"])
        #expect(keys.first?.answer == .choose(.setAuto(.resume)))
        // Turn Auto on: Auto only, a new request, on the card as it is now (the join moved it).
        #expect(book.book.answer(.widget, token: Self.token, answer: .choose(.setAuto(.join)), now: Self.at(15))
                == .notCurrent, "never the join again")
        let outcome = book.book.answer(.widget, token: Self.token, answer: .choose(.setAuto(.resume)), now: Self.at(15),
                                       shownOrigin: "the-card-now", runId: "r2",
                                       requestIds: ["1a2b3c4d-0000-4000-8000-0000000000e1"])
        #expect(outcome == .send(.setAuto(.resume), origin: "the-card-now"))
        let auto = try #require(book.records[.widget]?.sending)
        #expect(auto.requestIds == ["1a2b3c4d-0000-4000-8000-0000000000e1"] && auto.answer == "auto:resume")
        let loading = cpPendingConfirmSendingButtons(try #require(book.records[.widget]), phase: .loading)
        #expect(loading.map(\.title) == ["Enabling Auto…"])
        #expect(CpBrainCommandRequest.autoSteps("resume")?.map(\.word) == ["autoOn"], "Auto only")
    }

    @Test func cancelOnJoinedWithoutAutoCloses() throws {
        let book = MemoryBook()
        book.records[.widget] = try CpPendingConfirmTests.open(.join)
        _ = book.book.answer(.widget, token: Self.token, answer: .choose(.setAuto(.join)), now: Self.at(2), runId: "r")
        book.book.finish(.widget, token: Self.token, runId: "r", end: .failed(CP_JOIN_AUTO_NOT_STARTED), now: Self.at(13))
        #expect(cpPendingConfirmPhase(try #require(book.records[.widget]), feedback: nil, now: Self.at(14))
                == .joinedWithoutAuto(CpBrainCommandText.autoNotStartedLine))
        #expect(book.book.answer(.widget, token: Self.token, answer: .cancel, now: Self.at(14)) == .cancelled)
        #expect(book.records[.widget] == nil)
    }

    // MARK: The rest

    @Test func cancelOnTheAskingStepStillClosesAtOnce() throws {
        let book = MemoryBook()
        book.records[.widget] = try CpPendingConfirmTests.open(.join)
        #expect(book.book.answer(.widget, token: Self.token, answer: .cancel, now: Self.at(1)) == .cancelled)
        #expect(book.records[.widget] == nil)
    }

    @Test func thePhonesOwnChargePointClosesTheStepAsBefore() throws {
        let book = MemoryBook()
        book.records[.widget] = try CpPendingConfirmTests.open(.join)
        #expect(book.book.answer(.widget, token: Self.token, answer: Self.join, now: Self.at(2), keepsStep: false)
                == .send(.perform("join"), origin: Self.origin))
        #expect(book.records[.widget] == nil, "no brain row to wait on: the card shows the phone's own run")
    }

    @Test func aStepSavedBeforeSendingExistedStillReads() throws {
        let record = try CpPendingConfirmTests.open(.leave)
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        object["sending"] = nil
        let decoded = try JSONDecoder().decode(CpPendingConfirm.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded == record && decoded.sending == nil)
    }

    /// QA-209: "Stop auto" said "Enabling Auto…", and "Couldn't start Auto" when it failed, so Auto could
    /// be taken for off while it was still on. Every mode, on every surface that draws these words.
    @Test(arguments: [(CpDesiredAutoAction.join, "Joining…", "Couldn't join", "Joined · Auto on"),
                      (.resume, "Enabling Auto…", "Couldn't start Auto", "Auto on"),
                      (.pause, "Stopping Auto…", "Couldn't stop Auto", "Auto off")])
    func everyAutoChangeSaysWhatItDoes(mode: CpDesiredAutoAction, working: String, failed: String, done: String) throws {
        let step = CpConfirmStep.setAuto(mode)
        #expect(cpConfirmWorkingLabel(step) == working)
        #expect(cpConfirmFailedTitle(step) == failed)
        #expect(cpConfirmDoneTitle(step) == done)
        #expect(cpCardFailedCaption(step) == "\(failed) · try again", "the card's line over Try again")
        // The step as the Live Activity and the island read it.
        let answer = CpConfirmAnswer.choose(step).wire
        var live = CpLiveContent(phase: .inLine, word: "In line", site: "Work", autoOn: true)
        live.pendingStep = cpLiveWorkingStep(answer: answer, token: "t")
        #expect(cpLiveWorkingLabel(live) == working)
        live.pendingStep = cpLiveFailedStep(answer: answer, token: "t")
        #expect(cpLiveIslandFailure(live) == failed)
    }

    @Test func theWorkingAndFailedWordsForEveryChoice() {
        let words: [(CpConfirmStep, String, String)] = [
            (.perform("join"), "Joining…", "Couldn't join"), (.setAuto(.join), "Joining…", "Couldn't join"),
            (.perform("leave"), "Leaving…", "Couldn't leave"), (.perform("accept"), "Accepting…", "Couldn't accept"),
            (.perform("snooze", snoozeMinutes: 30), "Snoozing…", "Couldn't snooze"),
            (.perform("unsnooze"), "Rejoining…", "Couldn't rejoin"), (.perform("stop"), "Stopping…", "Couldn't stop")]
        for (step, working, failed) in words {
            #expect(cpConfirmWorkingLabel(step) == working)
            #expect(cpConfirmFailedTitle(step) == failed)
        }
    }
}

@Suite("ChargePoint confirm step's widget timeline")
struct CpConfirmSendTimelineTests {
    @Test func aLoadingStepRedrawsAtItsDeadlineAndReadsTheBrainSoon() throws {
        let book = MemoryBook()
        book.records[.widget] = try CpPendingConfirmTests.open(.join)
        let at = { CpPendingConfirmTests.opened.addingTimeInterval($0) }
        _ = book.book.answer(.widget, token: CpPendingConfirmTests.token, answer: .choose(.perform("join")), now: at(2))
        let record = try #require(book.records[.widget])
        let sending = try #require(record.sending)
        #expect(cpConfirmSendRedrawDates(record, phase: .loading, now: at(3)) ==
                [sending.startedAt.addingTimeInterval(cpConfirmConfirmingAfter),
                 sending.startedAt.addingTimeInterval(cpConfirmElapsedAfter), sending.deadline, record.expiresAt],
                "it says it is confirming, then how long, without waiting for a reload")
        #expect(cpConfirmSendReloadBy(record, phase: .loading, now: at(3)) == sending.startedAt.addingTimeInterval(7),
                "near the brain's usual finish")
        #expect(cpConfirmSendReloadBy(record, phase: .loading, now: sending.startedAt.addingTimeInterval(6.5))
                == sending.startedAt.addingTimeInterval(12), "then the next one")
        #expect(cpConfirmSendReloadBy(record, phase: .loading, now: sending.deadline.addingTimeInterval(-2))
                == sending.deadline, "never past the deadline")
        #expect(cpConfirmSendReloadBy(record, phase: .failed("x"), now: at(3)) == nil)
        #expect(cpConfirmSendRedrawDates(record, phase: nil, now: at(3)).isEmpty)
        #expect(cpConfirmSendFreshSeconds <= 3, "the loading look is drawn without a read first")
    }
}

@Suite("ChargePoint confirm step's loading look")
struct CpConfirmLoadingLookTests {
    private let start = Date(timeIntervalSince1970: 1_000_000)
    private var sending: CpConfirmSending {
        CpConfirmSending(answer: "join", requestIds: ["r1"], runId: "run", startedAt: start)
    }

    @Test func justSentItKeepsTheQuestionsLine() {
        #expect(cpConfirmLoadingLine(sending, now: start.addingTimeInterval(0.4)) == .sent)
    }

    @Test func pastThreeSecondsItSaysItIsConfirmingWithChargePoint() {
        #expect(cpConfirmLoadingLine(sending, now: start.addingTimeInterval(cpConfirmConfirmingAfter)) == .confirming)
        #expect(cpConfirmLoadingLine(sending, now: start.addingTimeInterval(9.9)) == .confirming)
    }

    @Test func pastTenSecondsItAlsoShowsHowLongSinceTheTap() {
        #expect(cpConfirmLoadingLine(sending, now: start.addingTimeInterval(cpConfirmElapsedAfter)) == .confirmingSince(start))
        #expect(cpConfirmLoadingLine(sending, now: start.addingTimeInterval(40)) == .confirmingSince(start))
    }

    @Test func theThresholdsMatchTheOwnersBudget() {
        #expect(cpConfirmConfirmingAfter == 3)
        #expect(cpConfirmElapsedAfter == 10)
        #expect(cpConfirmConfirmingLine == "Confirming with ChargePoint…")
    }

    @Test func theRingRunsOverTheWholeWait() {
        #expect(cpConfirmLoadingRing(sending) == start...sending.deadline)
        #expect(cpConfirmLoadingRing(until: sending.deadline) == start...sending.deadline)
    }
}

@Suite("ChargePoint confirm step after the brain's done (brain 0.3.12)")
struct CpConfirmFindingTests {
    private let start = Date(timeIntervalSince1970: 2_000_000)
    private var sending: CpConfirmSending {
        CpConfirmSending(answer: "join", requestIds: ["r1"], runId: "run", startedAt: start)
    }

    @Test func doneWhileTheBrainStillReadsThePlaceIsFinding() {
        let done = sending.done(at: start.addingTimeInterval(4))
        #expect(cpConfirmSendPhase(done, feedback: nil, now: start.addingTimeInterval(5), readingAfter: "R1") == .finding)
    }

    @Test func onceTheBrainHasReadItIsDone() {
        let done = sending.done(at: start.addingTimeInterval(4))
        #expect(cpConfirmSendPhase(done, feedback: nil, now: start.addingTimeInterval(5), readingAfter: nil) == .done)
        #expect(cpConfirmSendPhase(done, feedback: nil, now: start.addingTimeInterval(5), readingAfter: "other") == .done)
    }

    @Test func aStepTheBrainStillNamesNeverClosesOntoTheOldCard() {
        // A leave whose re-read timed out (Android, 2026-12-16): brain 0.3.14 retries every 5 s.
        let done = sending.done(at: start.addingTimeInterval(4))
        #expect(cpConfirmSendPhase(done, feedback: nil, now: start.addingTimeInterval(4 + 30), readingAfter: "r1") == .finding)
        #expect(cpConfirmFindingFor == CP_REREAD_RETRY_SECONDS, "one cap with the brain's retries (0.3.14)")
    }

    @Test func findingNeverOutlastsItsCap() {
        let done = sending.done(at: start.addingTimeInterval(4))
        let late = start.addingTimeInterval(4 + cpConfirmFindingFor)
        #expect(cpConfirmSendPhase(done, feedback: nil, now: late, readingAfter: "r1") == .done)
    }

    @Test func theWordsSayWhatWentThrough() {
        #expect(cpConfirmDoneTitle(.perform("join")) == "Joined")
        #expect(cpConfirmDoneTitle(.setAuto(.join)) == "Joined · Auto on")
        #expect(cpConfirmDoneTitle(.perform("leave")) == "Left the waitlist")
        #expect(cpConfirmFindingLine(.perform("join")) == "Finding your place…")
        #expect(cpConfirmFindingLine(.perform("leave")) == "Updating…")
    }

    @Test func theTimelineRedrawsTheCardAtTheCap() throws {
        let done = sending.done(at: start.addingTimeInterval(4))
        #expect(done.doneAt == start.addingTimeInterval(4))
        #expect(cpConfirmFindingEnds(done) == start.addingTimeInterval(4 + cpConfirmFindingFor))
    }

    @Test func aCorrectionTurnsTheConfirmedStepIntoTheFailure() {
        let done = sending.done(at: start.addingTimeInterval(4))
        let note = "Join didn't take · Try again"
        let mine = CpBrainCorrection(requestId: "R1", note: note)
        #expect(cpConfirmSendPhase(done, feedback: nil, now: start.addingTimeInterval(6), readingAfter: nil,
                                   corrected: mine) == .failed(note))
        #expect(cpConfirmSendPhase(sending, feedback: nil, now: start.addingTimeInterval(6), readingAfter: "r1",
                                   corrected: mine) == .failed(note), "even before this phone saw it done")
        let other = CpBrainCorrection(requestId: "other", note: note)
        #expect(cpConfirmSendPhase(done, feedback: nil, now: start.addingTimeInterval(6), corrected: other) == .done)
    }

    /// QA-416: ChargePoint said yes, and only the brain's read afterwards failed. The step keeps saying what went through,
    /// with nothing to tap, then the card; never "Couldn't join · try again".
    @Test func aConfirmedCommandWhoseCheckFailedNeverSaysItFailed() {
        let unread = CpBrainCorrection(requestId: "R1", note: "Couldn't confirm with ChargePoint · check the card")
        let done = sending.done(at: start.addingTimeInterval(4))
        for (run, ends) in [(done, start.addingTimeInterval(4 + cpConfirmFindingFor)),
                            (sending, start.addingTimeInterval(cpConfirmWaitBound + cpConfirmFindingFor))] {
            #expect(cpConfirmSendPhase(run, feedback: nil, now: start.addingTimeInterval(6), corrected: unread) == .finding)
            #expect(cpConfirmFindingEnds(run) == ends, "the redraw that closes it is planned for then")
            #expect(cpConfirmSendPhase(run, feedback: nil, now: ends, corrected: unread) == .done)
        }
        let other = CpBrainCorrection(requestId: "other", note: unread.note)
        #expect(cpConfirmSendPhase(sending, feedback: nil, now: start.addingTimeInterval(6), corrected: other) == .loading)
    }

    @Test func theSnapshotCarriesTheCorrection() {
        let data = Data(#"{"corrected":{"id":"6c3e2f0a-1111-4222-8333-944455556666","note":"Join didn't take · Try again"}}"#.utf8)
        #expect(CpBrainViewDecoder.corrected(data) == CpBrainCorrection(requestId: "6c3e2f0a-1111-4222-8333-944455556666",
                                                                         note: "Join didn't take · Try again"))
        #expect(CpBrainViewDecoder.corrected(Data(#"{"corrected":null}"#.utf8)) == nil)
    }

    @Test func theSnapshotNamesTheRequestBeingReadAfter() {
        let data = Data(#"{"readingAfter":"6c3e2f0a-1111-4222-8333-944455556666"}"#.utf8)
        #expect(CpBrainViewDecoder.readingAfter(data) == "6c3e2f0a-1111-4222-8333-944455556666")
        #expect(CpBrainViewDecoder.readingAfter(Data(#"{"readingAfter":null}"#.utf8)) == nil)
        #expect(CpBrainViewDecoder.readingAfter(Data("{}".utf8)) == nil)
    }

    @Test func theElapsedHintCountsFromTheTapPastTenSeconds() {
        // The live runs closed before 10 s; the hint's own rule, at and past its moment.
        #expect(cpConfirmLoadingLine(sending, now: start.addingTimeInterval(9.99)) == .confirming)
        #expect(cpConfirmLoadingLine(sending, now: start.addingTimeInterval(10)) == .confirmingSince(start))
    }
}

/// The step records in memory, as `CpPendingConfirmStore` keeps them in the App Group.
final class MemoryBook: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [CpConfirmSurface: CpPendingConfirm] = [:]

    var records: [CpConfirmSurface: CpPendingConfirm] {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }

    var book: CpPendingConfirmBook {
        CpPendingConfirmBook(load: { [self] in records[$0] }, save: { [self] in records[$0.surface] = $0 },
                             clear: { [self] in records[$0] = nil })
    }
}

/// A brain that runs a request id at most once (its replay guard), and can lose the first POST
/// before it arrives (no row at all) or keep a request running.
final class DedupBrain: @unchecked Sendable {
    private let lock = NSLock()
    private var losesNextPost: Bool
    private let finishes: Bool
    private var rows: [String: String] = [:]
    private(set) var ran: [String] = []
    private(set) var posts = 0

    init(losesFirstPost: Bool, finishes: Bool = true) {
        losesNextPost = losesFirstPost
        self.finishes = finishes
    }

    func row(_ id: String) -> CpBrainRequestRow.Outcome? {
        lock.withLock { rows[id] }.map { $0 == "finished" ? .finished : .running }
    }

    var calls: CpBrainCommandCalls {
        CpBrainCommandCalls(send: { [self] _, id, _, _ in
            let lost: Bool = lock.withLock {
                posts += 1
                if losesNextPost { losesNextPost = false; return true }
                if rows[id] == nil { rows[id] = finishes ? "finished" : "running"; ran.append(id) }
                return false
            }
            if lost { throw URLError(.timedOut) }
            return .accepted(requestId: id)
        }, snapshotJson: { [self] in
            let all = lock.withLock { rows }.map { ["id": $0.key, "outcome": $0.value] }
            return try JSONSerialization.data(withJSONObject: ["requests": all])
        })
    }
}
