import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// The step stays while its choice runs (owner, 2026-12-15): loading at once, the card back only on
/// Hearth Brain's acknowledgement, and a failure or timeout shown on the step with Try again and
/// Cancel. A tap while it loads sends nothing.
@Suite("ChargePoint confirm step while its choice runs")
struct CpConfirmSendingTests {
    private typealias F = CpBrainFixture
    private static let opened = CpPendingConfirmTests.opened
    private static let origin = CpPendingConfirmTests.origin
    private static let token = CpPendingConfirmTests.token
    private static let join = CpConfirmAnswer.choose(.perform("join"))

    private static func at(_ seconds: TimeInterval) -> Date { opened.addingTimeInterval(seconds) }

    /// The brain's feedback as `CpBrainCommands.send` writes it: begun at `begun`, then `result`.
    private static func feedback(_ command: String, begun: TimeInterval, result: CpBrainCommandResult? = nil,
                                 ended: TimeInterval = 0) throws -> CpBrainCommandFeedback {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("cp-confirm-sending-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CpBrainCommandFeedbackStore(storage: CpBrainModeFileStorage(
            directory: folder, name: CpBrainCommandFeedbackStore.recordName,
            maximumBytes: CpBrainCommandFeedbackStore.maximumBytes))
        let id = UUID().uuidString.lowercased()
        try store.begin(scope: F.scope, command: command, requestId: id, at: at(begun))
        if let result { try store.finish(requestId: id, result: result, at: at(ended)) }
        return try #require(store.latest(scope: F.scope))
    }

    /// The join step opened at 0 s and answered Join at 2 s.
    private static func answeredJoin(_ book: MemoryBook) throws {
        book.records[.widget] = try CpPendingConfirmTests.open(.join)
        let outcome = book.book.answer(.widget, token: token, answer: join, now: at(2), runId: "run-1")
        #expect(outcome == .send(.perform("join"), origin: origin))
    }

    @Test func theChoiceTurnsTheStepIntoItsLoadingLookBeforeAnythingIsSent() throws {
        let book = MemoryBook()
        try Self.answeredJoin(book)
        let record = try #require(book.records[.widget])
        #expect(record.sending?.runId == "run-1")
        #expect(record.sending?.command == "join")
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
        let running = try Self.feedback("join", begun: 2.1)
        #expect(book.book.shown(.widget, now: Self.at(5), feedback: running) != nil, "loading while it runs")
        // The brain's push or the phone's read settles it: done.
        let done = try Self.feedback("join", begun: 2.1, result: .done, ended: 13)
        #expect(book.book.shown(.widget, now: Self.at(13.5), feedback: done) == nil, "back to the card")
        #expect(book.records[.widget] == nil)
    }

    @Test func theRunsOwnEndClosesTheStepOnDone() throws {
        let book = MemoryBook()
        try Self.answeredJoin(book)
        let sending = try #require(book.records[.widget]?.sending)
        let done = try Self.feedback("join", begun: 2.1, result: .done, ended: 13)
        #expect(cpConfirmSendEnd(sending, feedback: done, now: Self.at(13)) == .done)
        #expect(book.book.finish(.widget, token: Self.token, runId: "run-1", end: .done, now: Self.at(13)) == nil)
        #expect(book.records[.widget] == nil)
    }

    @Test func loadingThenAFailureShownOnTheStepWithTryAgainAndCancel() throws {
        let book = MemoryBook()
        try Self.answeredJoin(book)
        let sending = try #require(book.records[.widget]?.sending)
        let failed = try Self.feedback("join", begun: 2.1, result: .failed("ChargePoint refused the join"), ended: 8)
        let end = cpConfirmSendEnd(sending, feedback: failed, now: Self.at(8))
        #expect(end == .failed("ChargePoint refused the join"))
        let record = try #require(book.book.finish(.widget, token: Self.token, runId: "run-1", end: end, now: Self.at(8)))
        let phase = try #require(cpPendingConfirmPhase(record, feedback: failed, now: Self.at(9)))
        #expect(phase == .failed("ChargePoint refused the join"))
        #expect(cpConfirmFailedTitle(.perform("join")) == "Couldn't join")
        let keys = cpPendingConfirmSendingButtons(record, phase: phase)
        #expect(keys.map(\.title) == ["Try again", "Cancel"])
        #expect(keys.first?.answer == Self.join, "Try again sends the same choice")
        #expect(book.book.shown(.widget, now: Self.at(60), feedback: failed) != nil, "the failure stays on the step")
    }

    @Test func aFailureTheRunNeverSawIsReadFromTheBrainsFeedback() throws {
        let book = MemoryBook()
        try Self.answeredJoin(book)
        let record = try #require(book.records[.widget])
        let failed = try Self.feedback("join", begun: 2.1, result: .failed("Not in line"), ended: 9)
        #expect(cpPendingConfirmPhase(record, feedback: failed, now: Self.at(20)) == .failed("Not in line"))
    }

    @Test func loadingThenNoAnswerWithinTheWaitIsTheTimeoutOnTheStep() throws {
        let book = MemoryBook()
        try Self.answeredJoin(book)
        let record = try #require(book.records[.widget])
        let running = try Self.feedback("join", begun: 2.1)
        let deadline = try #require(record.sending?.deadline)
        #expect(deadline == Self.at(2 + CpBrainCommandFeedback.pendingFor))
        #expect(cpPendingConfirmPhase(record, feedback: running, now: deadline.addingTimeInterval(-1)) == .loading)
        #expect(cpPendingConfirmPhase(record, feedback: running, now: deadline) == .failed(CpBrainCommandText.timeout))
        #expect(cpPendingConfirmPhase(record, feedback: nil, now: deadline) == .failed(CpBrainCommandText.timeout),
                "no feedback at all times out too")
        #expect(book.book.shown(.widget, now: deadline.addingTimeInterval(60), feedback: running) != nil,
                "the timeout is shown on the step, never a silent return")
        #expect(record.expiresAt == deadline.addingTimeInterval(CpBrainCommandFeedback.failureShownFor))
    }

    @Test func stillRunningAtTheBrainPastTheDeadlineIsTheTimeoutAndALaterDoneStillCloses() throws {
        let book = MemoryBook()
        try Self.answeredJoin(book)
        let sending = try #require(book.records[.widget]?.sending)
        // The phone's own wait (60 s) ends with the brain still running it.
        let still = try Self.feedback("join", begun: 2.1, result: .stillRunning, ended: 62)
        #expect(cpConfirmSendEnd(sending, feedback: still, now: Self.at(62)) == .unsettled)
        let record = try #require(book.book.finish(.widget, token: Self.token, runId: "run-1", end: .unsettled,
                                                   now: Self.at(62)))
        #expect(cpPendingConfirmPhase(record, feedback: still, now: Self.at(63)) == .loading)
        #expect(cpPendingConfirmPhase(record, feedback: still, now: sending.deadline)
                == .failed(CpBrainCommandText.timeout), "no acknowledgement in the wait: the timeout, on the step")
        let late = try Self.feedback("join", begun: 2.1, result: .done, ended: 80)
        #expect(cpPendingConfirmPhase(record, feedback: late, now: Self.at(81)) == .done,
                "the brain finished it after all: the card, never a stale failure")
    }

    @Test func tryAgainSendsTheSameChoiceAsANewRunAndCancelCloses() throws {
        let book = MemoryBook()
        try Self.answeredJoin(book)
        book.book.finish(.widget, token: Self.token, runId: "run-1", end: .failed("No connection"), now: Self.at(8))
        #expect(book.book.answer(.widget, token: Self.token, answer: .choose(.setAuto(.join)), now: Self.at(9))
                == .notCurrent, "only Try again's choice")
        #expect(book.book.answer(.widget, token: Self.token, answer: Self.join, now: Self.at(9), runId: "run-2")
                == .send(.perform("join"), origin: Self.origin))
        let retried = try #require(book.records[.widget]?.sending)
        #expect(retried.runId == "run-2" && retried.failure == nil && retried.startedAt == Self.at(9))
        // The first run's late end leaves the new run alone.
        book.book.finish(.widget, token: Self.token, runId: "run-1", end: .done, now: Self.at(10))
        #expect(book.records[.widget]?.sending?.runId == "run-2")
        book.book.finish(.widget, token: Self.token, runId: "run-2", end: .failed("No connection"), now: Self.at(12))
        #expect(book.book.answer(.widget, token: Self.token, answer: .cancel, now: Self.at(13)) == .cancelled)
        #expect(book.records[.widget] == nil)
    }

    @Test func tryAgainOnACardThatChangedSendsNothing() throws {
        let book = MemoryBook()
        try Self.answeredJoin(book)
        book.book.finish(.widget, token: Self.token, runId: "run-1", end: .failed("No connection"), now: Self.at(8))
        #expect(book.book.answer(.widget, token: Self.token, answer: Self.join, now: Self.at(9),
                                 shownOrigin: "another-card") == .cardChanged)
    }

    @Test func joinAndAutoWaitsForAutoNotTheJoin() throws {
        let book = MemoryBook()
        book.records[.widget] = try CpPendingConfirmTests.open(.join)
        _ = book.book.answer(.widget, token: Self.token, answer: .choose(.setAuto(.join)), now: Self.at(2), runId: "r")
        let record = try #require(book.records[.widget])
        #expect(record.sending?.command == "auto")
        let joinDone = try Self.feedback("join", begun: 2.1, result: .done, ended: 13)
        #expect(cpPendingConfirmPhase(record, feedback: joinDone, now: Self.at(13.2)) == .loading, "Auto is still to go")
        let autoDone = try Self.feedback("auto", begun: 13.3, result: .done, ended: 14.5)
        #expect(cpPendingConfirmPhase(record, feedback: autoDone, now: Self.at(15)) == .done)
        #expect(cpPendingConfirmSendingButtons(record, phase: .loading).first?.title == "Joining…")
    }

    @Test func cancelOnTheAskingStepStillClosesAtOnce() throws {
        let book = MemoryBook()
        book.records[.widget] = try CpPendingConfirmTests.open(.join)
        #expect(book.book.answer(.widget, token: Self.token, answer: .cancel, now: Self.at(1)) == .cancelled)
        #expect(book.records[.widget] == nil)
    }

    @Test func anOlderFeedbackIsNotThisRunsAcknowledgement() throws {
        let book = MemoryBook()
        try Self.answeredJoin(book)
        let record = try #require(book.records[.widget])
        let earlier = try Self.feedback("join", begun: -30, result: .done, ended: -20)
        #expect(cpPendingConfirmPhase(record, feedback: earlier, now: Self.at(3)) == .loading)
    }

    @Test func aStepSavedBeforeSendingExistedStillReads() throws {
        let record = try CpPendingConfirmTests.open(.leave)
        var object = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        object["sending"] = nil
        let decoded = try JSONDecoder().decode(CpPendingConfirm.self, from: JSONSerialization.data(withJSONObject: object))
        #expect(decoded == record && decoded.sending == nil)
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

@Suite("ChargePoint confirm step's widget timeline")
struct CpConfirmSendTimelineTests {
    @Test func aLoadingStepRedrawsAtItsDeadlineAndReadsTheBrainSoon() throws {
        let book = MemoryBook()
        book.records[.widget] = try CpPendingConfirmTests.open(.join)
        let at = { CpPendingConfirmTests.opened.addingTimeInterval($0) }
        _ = book.book.answer(.widget, token: CpPendingConfirmTests.token, answer: .choose(.perform("join")), now: at(2))
        let record = try #require(book.records[.widget])
        let sending = try #require(record.sending)
        #expect(cpConfirmSendRedrawDates(record, phase: .loading, now: at(3)) == [sending.deadline, record.expiresAt])
        #expect(cpConfirmSendReloadBy(record, phase: .loading, now: at(3)) == at(3 + CpBrainCommandFeedback.recheckAfter))
        #expect(cpConfirmSendReloadBy(record, phase: .loading, now: sending.deadline.addingTimeInterval(-2))
                == sending.deadline, "never past the deadline")
        #expect(cpConfirmSendReloadBy(record, phase: .failed("x"), now: at(3)) == nil)
        #expect(cpConfirmSendRedrawDates(record, phase: nil, now: at(3)).isEmpty)
        #expect(cpConfirmSendFreshSeconds <= 3, "the loading look is drawn without a read first")
    }
}
