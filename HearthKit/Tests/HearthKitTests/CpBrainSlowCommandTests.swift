import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// A brain command that takes longer than the old 15 s window (Simulator QA, 2026-12-11): a join
/// the brain ran in about 18 s (a ChargePoint 401, its own re-sign-in, then the join). The phone
/// waits on the request's row until it is final, sends `autoOn` only once the join `finished`,
/// and never reads "still running" as a failure.
@Suite struct CpBrainSlowCommandTests {
    private typealias F = CpBrainFixture
    private static let t0 = CpBrainFixture.t0
    private static let joinId = "1a2b3c4d-0000-4000-8000-000000000001"
    private static let autoId = "1a2b3c4d-0000-4000-8000-000000000002"

    @Test func aJoinThatFinishesAt18SecondsThenSendsAutoOn() async throws {
        let brain = SlowBrain(joinFinishesAfter: 18)
        let steps = try #require(CpBrainCommandRequest.autoSteps("join"))
        let result = await CpBrainCommandRun.runSteps(steps, calls: brain.calls, requestId: brain.nextId,
                                                      clock: { brain.clock.now },
                                                      sleep: { brain.clock.advance($0) })
        #expect(result == .done)
        let sent = brain.sent
        #expect(sent.map(\.word) == ["join", "autoOn"])
        let autoOnAt = try #require(sent.last?.at)
        #expect(autoOnAt >= 18, "autoOn goes only once the join's row finished")
        #expect(autoOnAt < CpBrainCommandRun.resultWindow)
    }

    @Test func aJoinStillRunningAtTheBoundIsStillWorkingAndNeverArmsAuto() async throws {
        let brain = SlowBrain(joinFinishesAfter: nil)
        let steps = try #require(CpBrainCommandRequest.autoSteps("join"))
        let result = await CpBrainCommandRun.runSteps(steps, calls: brain.calls, requestId: brain.nextId,
                                                      clock: { brain.clock.now },
                                                      sleep: { brain.clock.advance($0) })
        #expect(result == .stillRunning, "still running is never a failure")
        #expect(brain.sent.map(\.word) == ["join"], "autoOn waits for a finished join")
        #expect(brain.clock.now == Self.t0.addingTimeInterval(CpBrainCommandRun.resultWindow))
    }

    /// The bound cancelling a read in flight still says running, not failed, once the brain showed it.
    @Test(.timeLimit(.minutes(1)))
    func aReadInFlightAtTheBoundAfterARunningRowIsStillRunning() async {
        let reads = ReadCount()
        let cut = Marks()
        let calls = CpBrainCommandCalls(send: { _, id, _, _ in .accepted(requestId: id) }, snapshotJson: {
            if await reads.next() == 1 { return CpBrainSlowCommandTests.rows("running", id: Self.joinId) }
            do { try await Task.sleep(for: .seconds(3600)) } catch { await cut.add("cancelled"); throw error }
            return Data()
        })
        let result = await CpBrainCommandRun.run(.action("join")!, target: nil, requestId: Self.joinId,
                                                 calls: calls, window: 0.5, sleep: { _ in })
        #expect(result == .stillRunning)
        #expect(await cut.all.contains("cancelled"), "the bound ended the read in flight (ordering, no wall clock)")
    }

    @Test func theBoundCoversAReSignInAJoinAndItsReads() {
        #expect(CpBrainCommandRun.resultWindow == 60)
        #expect(CpBrainCommandRun.ackWindow == 15, "a command the brain never shows is still given up on at 15 s")
        #expect(CpBrainCommandFeedback.pendingFor > CpBrainCommandRun.resultWindow,
                "the card never calls a command lost while the phone still waits on it")
    }

    /// QA-209: while Hearth Brain turned Auto off the card said only "Working…", and "Didn't work" when it
    /// failed. On a card with a deadline and on one without.
    @Test(arguments: [("auto", "Enabling Auto…", "Didn't start Auto"), ("autoOff", "Stopping Auto…", "Didn't stop Auto")])
    func theCardSaysWhetherAutoIsBeingTurnedOnOrOff(command: String, working: String, failed: String) {
        func record(_ failure: String?) -> CpBrainCommandFeedback {
            CpBrainCommandFeedback(scope: F.scope, command: command, requestId: Self.joinId, startedAt: Self.t0,
                                   endedAt: failure == nil ? nil : Self.t0, failure: failure, done: false)
        }
        let timed = F.iPhoneDisplay(F.offered)
        var plain = timed
        plain.deadline = nil
        let now = Self.t0.addingTimeInterval(2)
        #expect(record(nil).applied(to: timed, now: now).statusLine == working)
        #expect(record(nil).applied(to: plain, now: now).sub == working)
        #expect(record("why").applied(to: timed, now: now).statusLine == failed)
        #expect(record("why").applied(to: timed, now: now).railNotes == ["why"])
        #expect(record("why").applied(to: plain, now: now).sub == "why")
        let late = record(nil).applied(to: timed, now: Self.t0.addingTimeInterval(CpBrainCommandFeedback.pendingFor + 1))
        #expect(late.statusLine == cpCardNoAnswerCaption && late.railNotes == [CpBrainCommandText.timeout], "lost with its process: nobody knows how it ended")
    }

    /// QA-416: "Didn't …" is only for a command known to have failed. After no answer the card says that it may still go
    /// through, on a card with a deadline and on one without, for as long as a failure stays; then a reading settles it.
    @Test(arguments: ["join", "accept", "snooze", "leave", "rejoin", "unsnooze", "stop", "still", "done", "auto", "autoOff"])
    func afterNoAnswerTheCardNeverSaysItFailed(command: String) {
        let gaveUp = Self.t0.addingTimeInterval(15)
        func record(_ failure: String?, stillWorkingSince: Date? = nil) -> CpBrainCommandFeedback {
            CpBrainCommandFeedback(scope: F.scope, command: command, requestId: Self.joinId, startedAt: Self.t0,
                                   endedAt: failure == nil ? nil : gaveUp, failure: failure, done: false,
                                   stillWorkingSince: stillWorkingSince)
        }
        let timed = F.iPhoneDisplay(F.offered)
        var plain = timed
        plain.deadline = nil
        let shown = CpBrainCommandFeedback.failureShownFor
        let lapsed = Self.t0.addingTimeInterval(60 + CpBrainCommandFeedback.stillWorkingShownFor)
        for (unknown, at) in [(record(CpBrainCommandText.timeout), gaveUp), (record(nil), Self.t0.addingTimeInterval(CpBrainCommandFeedback.pendingFor)),
                              (record(nil, stillWorkingSince: Self.t0.addingTimeInterval(60)), lapsed)] {
            for now in [at, at.addingTimeInterval(shown - 1)] {
                let card = unknown.applied(to: timed, now: now), bare = unknown.applied(to: plain, now: now)
                #expect(card.statusLine == cpCardNoAnswerCaption && bare.sub == cpCardNoAnswerCaption, "\(command)")
                #expect(unknown.isUnanswered(now: now), "\(command)")
                #expect(!card.working && card.keys == timed.keys && bare.keys == plain.keys, "its keys stay as they are")
            }
            #expect(unknown.applied(to: timed, now: at.addingTimeInterval(shown)) == timed, "5 minutes, no longer")
            #expect(!unknown.isUnanswered(now: at.addingTimeInterval(shown)), "nor its flag")
        }
        // The brain ended it without knowing either: ChargePoint never confirmed. That end is final: no read moves its time.
        let unconfirmed = record(CpBrainCommandText.timeout).settled(by: Self.rows("failed", note: CP_ACTION_UNCERTAIN, id: Self.joinId), at: gaveUp)
        #expect(unconfirmed.applied(to: timed, now: gaveUp).statusLine == cpCardNoAnswerCaption, "\(command)")
        #expect(unconfirmed.settled(by: Self.rows("failed", note: CP_ACTION_UNCERTAIN, id: Self.joinId), at: gaveUp.addingTimeInterval(60)) == unconfirmed)
        let failed = record(CpBrainCommandText.notDone).applied(to: timed, now: gaveUp)
        #expect(failed.statusLine?.hasPrefix("Didn't ") == true, "a known failure still says so")
        #expect(!record(CpBrainCommandText.notDone).isUnanswered(now: gaveUp) && unconfirmed.isUnanswered(now: gaveUp))
        let ended = record(CpBrainCommandText.timeout).settled(by: Self.rows("failed", id: Self.joinId), at: gaveUp.addingTimeInterval(9))
        #expect(ended.applied(to: timed, now: gaveUp.addingTimeInterval(10)).statusLine?.hasPrefix("Didn't ") == true, "read as failed: now it is known")
        #expect(record(CpBrainCommandText.timeout).settled(by: Self.rows("finished", id: Self.joinId), at: gaveUp).applied(to: timed, now: gaveUp) == timed, "read as done: nothing left to say")
    }

    @Test func aStillWorkingCommandShowsSoThenTheNextReadSettlesIt() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("cp-brain-slow-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CpBrainCommandFeedbackStore(storage: CpBrainModeFileStorage(
            directory: folder, name: CpBrainCommandFeedbackStore.recordName,
            maximumBytes: CpBrainCommandFeedbackStore.maximumBytes))
        let display = F.iPhoneDisplay(F.offered)
        try store.begin(scope: F.scope, command: "join", requestId: Self.joinId, at: Self.t0)
        let mid = try #require(store.current(scope: F.scope)).applied(to: display, now: Self.t0.addingTimeInterval(30))
        #expect(mid.working, "30 s in, the phone is still waiting: working, not failed")

        try store.finish(requestId: Self.joinId, result: .stillRunning, at: Self.t0.addingTimeInterval(60))
        let card = try #require(store.current(scope: F.scope)).applied(to: display, now: Self.t0.addingTimeInterval(90))
        #expect(card.working)
        #expect([card.statusLine, card.sub].contains(CpBrainCommandText.stillWorking))
        #expect(card.railNotes == display.railNotes, "no failure line")
        #expect(card.statusLine != cpFailedLine("join"))

        try store.reconcile(with: Self.rows("running", id: Self.joinId), at: Self.t0.addingTimeInterval(100))
        #expect(store.current(scope: F.scope) != nil, "still running: kept")
        try store.reconcile(with: Self.rows("finished", id: Self.joinId), at: Self.t0.addingTimeInterval(120))
        #expect(store.current(scope: F.scope) == nil, "the next read saw it finish")
    }

    @Test func aStillWorkingCommandTheBrainLaterFailedShowsItsNote() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("cp-brain-slow-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = CpBrainCommandFeedbackStore(storage: CpBrainModeFileStorage(
            directory: folder, name: CpBrainCommandFeedbackStore.recordName,
            maximumBytes: CpBrainCommandFeedbackStore.maximumBytes))
        try store.begin(scope: F.scope, command: "join", requestId: Self.joinId, at: Self.t0)
        try store.finish(requestId: Self.joinId, result: .stillRunning, at: Self.t0.addingTimeInterval(60))
        try store.reconcile(with: Self.rows("failed", note: "ChargePoint refused the join", id: Self.joinId),
                            at: Self.t0.addingTimeInterval(80))
        #expect(store.current(scope: F.scope)?.failure == "ChargePoint refused the join")
    }

    static func rows(_ word: String, note: String? = nil, id: String) -> Data {
        var row: [String: Any] = ["id": id, "outcome": word, "source": "iphone", "command": "join",
                                  "title": "Join", "steps": [], "at": "2026-12-08T09:00:00-08:00"]
        row["note"] = note ?? NSNull()
        let body: [String: Any] = ["now": "2026-12-08T09:00:00-08:00", "requests": [row]]
        return (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
    }
}

/// A brain whose `join` runs until `joinFinishesAfter` seconds of the fake clock (nil: never), and
/// whose `autoOn` finishes at once. Each command is recorded with the clock's seconds since t0.
private final class SlowBrain: @unchecked Sendable {
    struct Sent: Sendable { let word: String; let at: TimeInterval }

    let clock = SlowClock(CpBrainFixture.t0)
    private let joinFinishesAfter: TimeInterval?
    private let lock = NSLock()
    private var ids = ["1a2b3c4d-0000-4000-8000-000000000001", "1a2b3c4d-0000-4000-8000-000000000002"]
    private var words: [String: String] = [:]
    private var log: [Sent] = []

    init(joinFinishesAfter: TimeInterval?) { self.joinFinishesAfter = joinFinishesAfter }

    var sent: [Sent] { lock.withLock { log } }

    var nextId: @Sendable () -> String {
        { [self] in lock.withLock { ids.isEmpty ? UUID().uuidString.lowercased() : ids.removeFirst() } }
    }

    var calls: CpBrainCommandCalls {
        CpBrainCommandCalls(send: { [self] word, id, _, _ in
            let at = clock.now.timeIntervalSince(CpBrainFixture.t0)
            lock.withLock {
                words[id] = word
                log.append(Sent(word: word, at: at))
            }
            return .accepted(requestId: id)
        }, snapshotJson: { [self] in
            let elapsed = clock.now.timeIntervalSince(CpBrainFixture.t0)
            let rows = lock.withLock { words }.map { id, word -> [String: Any] in
                let finished = word != "join" || joinFinishesAfter.map { elapsed >= $0 } == true
                return ["id": id, "outcome": finished ? "finished" : "running", "note": NSNull()]
            }
            return try JSONSerialization.data(withJSONObject: ["requests": rows])
        })
    }
}

private final class SlowClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ start: Date) { value = start }
    var now: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
}

private actor ReadCount {
    private var count = 0
    func next() -> Int { count += 1; return count }
}
