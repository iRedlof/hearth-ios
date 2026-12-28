import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// QA-699: a confirm step whose command outlasts the phone's own wait goes on reading the brain's row
/// of its request, and is drawn again once that row is final. It never sends and never guesses.
@Suite("ChargePoint confirm step: the row is read on after the phone's own wait (QA-699)")
struct CpConfirmFollowTests {
    private typealias F = CpBrainFixture
    private static let t0 = CpBrainFixture.t0
    private static let id = "1a2b3c4d-0000-4000-8000-0000000000d1"
    private static let other = "1a2b3c4d-0000-4000-8000-0000000000d2"
    private static let sending = CpConfirmSending(answer: "auto:join", requestIds: [id], runId: "run-1", startedAt: t0)

    private static func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    private static func store() -> CpBrainCommandFeedbackStore {
        CpBrainCommandFeedbackStore(storage: CpBrainModeFileStorage(
            directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("cp-confirm-follow-\(UUID().uuidString)", isDirectory: true),
            name: CpBrainCommandFeedbackStore.recordName, maximumBytes: CpBrainCommandFeedbackStore.maximumBytes))
    }

    /// The command's feedback, begun at 0 s and ended at 35 s as `result` (nil: still waited on).
    private static func feedback(_ result: CpBrainCommandResult?, requestId: String = id) throws -> CpBrainCommandFeedback {
        let store = Self.store()
        try store.begin(scope: F.scope, command: "join", requestId: requestId, at: t0)
        if let result { try store.finish(requestId: requestId, result: result, at: at(35)) }
        return try #require(store.latest(scope: F.scope))
    }

    // MARK: When it starts

    @Test func aLoadingStepWhoseWaitEndedWithoutAResultIsFollowed() throws {
        #expect(cpConfirmFollows(Self.sending, phase: .loading, feedback: try Self.feedback(.stillRunning)))
        #expect(cpConfirmFollows(Self.sending, phase: .loading, feedback: try Self.feedback(.failed(CpBrainCommandText.timeout))))
    }

    @Test func aStepStillWaitedOnIsNotReadTwice() throws {
        #expect(!cpConfirmFollows(Self.sending, phase: .loading, feedback: try Self.feedback(nil)))
        #expect(!cpConfirmFollows(Self.sending, phase: .loading, feedback: nil))
    }

    @Test func anotherCommandsFeedbackNeverStartsIt() throws {
        #expect(!cpConfirmFollows(Self.sending, phase: .loading, feedback: try Self.feedback(.stillRunning, requestId: Self.other)))
    }

    @Test func aKnownResultOrAnAskingStepNeverStartsIt() throws {
        let waiting = try Self.feedback(.stillRunning)
        for phase: CpConfirmSendPhase? in [nil, .finding, .done, .noAnswer, .failed("Not in line"), .joinedWithoutAuto("why")] {
            #expect(!cpConfirmFollows(Self.sending, phase: phase, feedback: waiting), "\(String(describing: phase))")
        }
        #expect(!cpConfirmFollows(Self.sending, phase: .loading, feedback: try Self.feedback(.done)))
        #expect(!cpConfirmFollows(Self.sending, phase: .loading, feedback: try Self.feedback(.failed("Not in line"))))
    }

    @Test func theSameRequestSentAgainHasItsOwnWait() throws {
        let store = Self.store()
        try store.begin(scope: F.scope, command: "join", requestId: Self.id, at: Self.t0)
        try store.finish(requestId: Self.id, result: .stillRunning, at: Self.at(35))
        #expect(cpConfirmWaitEnded(Self.sending, feedback: store.latest(scope: F.scope)))
        try store.begin(scope: F.scope, command: "join", requestId: Self.id, at: Self.at(70))
        #expect(!cpConfirmWaitEnded(Self.sending, feedback: store.latest(scope: F.scope)))
    }

    // MARK: What it does

    /// The home finishes at 50 s, the phone's own wait ended at 35 s: the step is done by 51 s, before
    /// its own deadline would draw No answer, and the draw after it starts no second follow-up.
    @Test func aSlowJoinIsDoneAsSoonAsTheBrainSaysSo() async throws {
        let home = Home(start: Self.at(35), store: Self.store()) { $0 >= Self.at(50) ? "finished" : "running" }
        try home.store.begin(scope: F.scope, command: "join", requestId: Self.id, at: Self.t0)
        try home.store.finish(requestId: Self.id, result: .stillRunning, at: Self.at(35))
        #expect(cpConfirmFollows(Self.sending, phase: .loading, feedback: home.latest))
        #expect(await home.follow(Self.sending))
        #expect(home.clock.now == Self.at(51), "the first read after it")
        #expect(home.reads == 8, "finished: not read again")
        #expect(home.clock.now < Self.sending.deadline)
        #expect(home.settled == 1)
        let phase = cpConfirmSendPhase(Self.sending, feedback: home.latest, now: home.clock.now)
        #expect(phase == .done)
        #expect(!cpConfirmFollows(Self.sending, phase: phase, feedback: home.latest))
    }

    @Test func aJoinTheBrainFailedShowsItsOwnFailure() async throws {
        let home = Home(start: Self.at(35), store: Self.store()) { _ in "failed" }
        try home.store.begin(scope: F.scope, command: "join", requestId: Self.id, at: Self.t0)
        try home.store.finish(requestId: Self.id, result: .stillRunning, at: Self.at(35))
        #expect(await home.follow(Self.sending))
        #expect(home.reads == 1, "failed: not read again")
        let phase = cpConfirmSendPhase(Self.sending, feedback: home.latest, now: home.clock.now)
        #expect(phase == .failed("ChargePoint refused the join"))
    }

    @Test func aRowThatNeverEndsClaimsNothingAndIsReadEveryTwoSecondsForAMinute() async throws {
        let home = Home(start: Self.at(35), store: Self.store()) { _ in "running" }
        try home.store.begin(scope: F.scope, command: "join", requestId: Self.id, at: Self.t0)
        try home.store.finish(requestId: Self.id, result: .stillRunning, at: Self.at(35))
        #expect(await home.follow(Self.sending) == false)
        #expect(home.settled == 0)
        #expect(home.reads == 30)
        #expect(home.clock.now == Self.at(95))
        #expect(cpConfirmSendPhase(Self.sending, feedback: home.latest, now: Self.sending.deadline) == .noAnswer)
    }

    @Test func aFailedReadIsNotAnOutcomeAndIsAskedAgain() async throws {
        let home = Home(start: Self.at(35), store: Self.store()) { $0 >= Self.at(40) ? "finished" : nil }
        try home.store.begin(scope: F.scope, command: "join", requestId: Self.id, at: Self.t0)
        try home.store.finish(requestId: Self.id, result: .stillRunning, at: Self.at(35))
        #expect(await home.follow(Self.sending))
        #expect(home.reads == 3)
    }

    @Test func anotherRequestsRowSaysNothing() async throws {
        let home = Home(start: Self.at(35), store: Self.store(), rowId: Self.other) { _ in "finished" }
        try home.store.begin(scope: F.scope, command: "join", requestId: Self.id, at: Self.t0)
        try home.store.finish(requestId: Self.id, result: .stillRunning, at: Self.at(35))
        #expect(await home.follow(Self.sending) == false)
        #expect(home.settled == 0)
    }

    @Test func aNewCommandEndsItAtTheNextRead() async throws {
        let home = Home(start: Self.at(35), store: Self.store()) { _ in "running" }
        try home.store.begin(scope: F.scope, command: "join", requestId: Self.id, at: Self.t0)
        try home.store.finish(requestId: Self.id, result: .stillRunning, at: Self.at(35))
        home.onRead(3) { try? $0.store.begin(scope: F.scope, command: "leave", requestId: Self.other, at: Self.at(38)) }
        #expect(await home.follow(Self.sending) == false)
        #expect(home.reads == 3)
    }

    @Test func aStepClosedDuringTheLastReadIsNotSettled() async throws {
        let home = Home(start: Self.at(35), store: Self.store()) { _ in "finished" }
        try home.store.begin(scope: F.scope, command: "join", requestId: Self.id, at: Self.t0)
        try home.store.finish(requestId: Self.id, result: .stillRunning, at: Self.at(35))
        home.onRead(1) { $0.closeStep() }
        #expect(await home.follow(Self.sending) == false)
        #expect(home.settled == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func theTimeTakenBackEndsItWithoutAResult() async throws {
        let home = Home(start: Self.at(35), store: Self.store()) { _ in "running" }
        try home.store.begin(scope: F.scope, command: "join", requestId: Self.id, at: Self.t0)
        try home.store.finish(requestId: Self.id, result: .stillRunning, at: Self.at(35))
        let task = Task { await home.follow(Self.sending, sleep: { _ in try? await Task.sleep(for: .seconds(3600)) }) }
        task.cancel()
        #expect(await task.value == false)
        #expect(home.reads == 0 && home.settled == 0)
        #expect(!home.draws(Self.sending), "no result, no draw")
    }

    @Test func noReadBeginsAfterTheMinuteEvenIfTheProcessWasSuspended() async throws {
        let home = try Self.waiting { _ in "finished" }
        #expect(await home.follow(Self.sending, sleep: { _ in home.clock.advance(3600) }) == false)
        #expect(home.reads == 0 && home.settled == 0)
        #expect(!home.draws(Self.sending))
    }

    // MARK: When the widget is asked to draw

    /// A home whose phone waited on the request until 35 s.
    private static func waiting(_ word: @escaping @Sendable (Date) -> String?) throws -> Home {
        let home = Home(start: at(35), store: Self.store(), word: word)
        try home.store.begin(scope: F.scope, command: "join", requestId: id, at: t0)
        try home.store.finish(requestId: id, result: .stillRunning, at: at(35))
        return home
    }

    @Test(arguments: ["finished", "failed"])
    func itsOwnKeptResultIsDrawn(_ word: String) async throws {
        let home = try Self.waiting { _ in word }
        await home.follow(Self.sending)
        #expect(home.draws(Self.sending))
    }

    /// The app may read the brain meanwhile and keep the result without asking for this widget's draw.
    @Test func aResultAnotherReaderKeptIsDrawn() async throws {
        let home = try Self.waiting { _ in "running" }
        home.onRead(2) { try? $0.store.reconcile(with: CpBrainSlowCommandTests.rows("finished", id: Self.id), at: Self.at(39)) }
        #expect(await home.follow(Self.sending) == false, "it read no final row itself")
        #expect(home.reads == 2)
        #expect(home.draws(Self.sending))
    }

    @Test func aResultThatCouldNotBeKeptIsNotDrawnAsLoadingAgain() async throws {
        let home = try Self.waiting { _ in "finished" }
        home.failToKeep()
        await home.follow(Self.sending)
        #expect(home.settled == 1)
        #expect(!home.draws(Self.sending))
    }

    @Test func aClosedStepOrANewQuestionIsNotDrawnForIt() throws {
        let done = try Self.feedback(.done)
        #expect(!cpConfirmFollowDraws(Self.id, sending: nil, feedback: done), "closed, or a question that asks")
        let next = CpConfirmSending(answer: "perform:leave", requestIds: [Self.other], runId: "run-2", startedAt: Self.at(40))
        #expect(!cpConfirmFollowDraws(Self.id, sending: next, feedback: done))
    }

    @Test func aNewerCommandARunningOneOrNoAnswerIsNotDrawnForIt() throws {
        #expect(!cpConfirmFollowDraws(Self.id, sending: Self.sending, feedback: try Self.feedback(.done, requestId: Self.other)))
        #expect(!cpConfirmFollowDraws(Self.id, sending: Self.sending, feedback: try Self.feedback(.stillRunning)))
        #expect(!cpConfirmFollowDraws(Self.id, sending: Self.sending, feedback: try Self.feedback(.failed(CpBrainCommandText.timeout))))
        #expect(!cpConfirmFollowDraws(Self.id, sending: Self.sending, feedback: nil))
    }

    @Test func theSameRequestSentAgainIsNotDrawnForTheOldReading() throws {
        let home = try Self.waiting { _ in "running" }
        try home.store.begin(scope: F.scope, command: "join", requestId: Self.id, at: Self.at(70))
        #expect(!home.draws(Self.sending))
    }

    // MARK: One at a time

    /// iOS may ask for two timelines almost at once after one tap: both would start, one reads.
    @Test @MainActor func twoTimelinesAtOnceReadTheSameRequestOnce() async throws {
        let home = Home(start: Self.at(35), store: Self.store()) { $0 >= Self.at(50) ? "finished" : "running" }
        try home.store.begin(scope: F.scope, command: "join", requestId: Self.id, at: Self.t0)
        try home.store.finish(requestId: Self.id, result: .stillRunning, at: Self.at(35))
        let turn = CpConfirmFollowTurn()
        let draws = (0..<2).map { _ in
            Task { @MainActor () -> Bool in
                guard cpConfirmFollows(Self.sending, phase: .loading, feedback: home.latest), turn.begin(Self.id) else { return false }
                await home.follow(Self.sending)
                turn.end(Self.id)
                return home.draws(Self.sending)
            }
        }
        var reloads = 0
        for draw in draws { if await draw.value { reloads += 1 } }
        #expect(reloads == 1)
        #expect(home.settled == 1)
        #expect(home.reads == 8, "as many reads as one reading makes")
    }

    @Test @MainActor func aRequestsTurnIsItsOwnUntilItEnds() {
        let turn = CpConfirmFollowTurn()
        #expect(turn.begin(Self.id))
        #expect(!turn.begin(Self.id))
        #expect(turn.begin(Self.other), "a newer command takes the turn")
        turn.end(Self.id)
        #expect(!turn.begin(Self.other), "the older reading's end leaves the newer one's turn")
        turn.end(Self.other)
        #expect(turn.begin(Self.other))
    }

    // MARK: Where it is wired

    private static func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    @Test func theWidgetsStepStartsItOnlyAResultReloadsAndItCannotSend() throws {
        let bundle = try Self.source("HearthWidgets/HearthWidgetBundle.swift")
        #expect(bundle.components(separatedBy: "await CpConfirmFollowUp.start(step, phase: phase)").count == 2)
        let shared = try Self.source("Shared/CpConfirmHandoff.swift")
        let start = try #require(shared.range(of: "enum CpConfirmFollowUp {"))
        let end = try #require(shared.range(of: "final class CpProcessAwake"))
        let body = shared[start.lowerBound..<end.lowerBound]
        let begin = try #require(body.range(of: "guard turn.begin(requestId) else { return }"))
        let task = try #require(body.range(of: "let task = Task {"))
        #expect(begin.lowerBound < task.lowerBound && !body[..<task.lowerBound].contains("await"),
                "its turn is taken before anything waits")
        #expect(body.components(separatedBy: "reloadWidget(").count == 2)
        #expect(body.contains("let draws = cpConfirmFollowDraws(requestId, sending: CpPendingConfirmStore.load(.widget)?.sending,\n"
            + "                                             feedback: CpBrainCommands.latestFeedback())"))
        #expect(body.contains("if draws { CpPendingConfirmStore.reloadWidget(.ownWait) }"))
        #expect(body.contains("awake.onExpiry { task.cancel() }"))
        let core = try Self.source("HearthKit/Sources/HearthKit/CpConfirmFollow.swift")
        for sender in ["CpCardSource.", ".send(", ".send`", "CpWidgetOperation", "CpConfirmHandoff.", "CpBrainCommandRun.run", "sendStop"] {
            #expect(!body.contains(sender) && !core.contains(sender), "it only reads: \(sender)")
        }
        let commands = try Self.source("Shared/CpBrainCommands.swift")
        let read = try #require(commands.components(separatedBy: "static func snapshotForFollowUp()").last?
            .components(separatedBy: "\n    }\n").first)
        #expect(read.contains("calls(config, via: .widget).snapshotJson()") && !read.contains("send"))
    }
}

/// A home whose row of the request reads `word` at each read's time (nil: the read fails), beside the
/// phone's feedback store and its open step.
private final class Home: @unchecked Sendable {
    let clock: Clock
    let store: CpBrainCommandFeedbackStore
    private let rowId: String
    private let word: @Sendable (Date) -> String?
    private let lock = NSLock()
    private var count = 0
    private var settles = 0
    private var open = true
    private var keeps = true
    private var hook: (at: Int, run: @Sendable (Home) -> Void)?

    init(start: Date, store: CpBrainCommandFeedbackStore, rowId: String = "1a2b3c4d-0000-4000-8000-0000000000d1",
         word: @escaping @Sendable (Date) -> String?) {
        clock = Clock(start); self.store = store; self.rowId = rowId; self.word = word
    }

    var reads: Int { lock.withLock { count } }
    var settled: Int { lock.withLock { settles } }
    var latest: CpBrainCommandFeedback? { store.latest(scope: CpBrainFixture.scope) }
    func onRead(_ number: Int, _ run: @escaping @Sendable (Home) -> Void) { lock.withLock { hook = (number, run) } }
    func closeStep() { lock.withLock { open = false } }
    func failToKeep() { lock.withLock { keeps = false } }
    /// Whether the widget is asked to draw now, as `CpConfirmFollowUp` asks after a reading.
    func draws(_ sending: CpConfirmSending) -> Bool {
        cpConfirmFollowDraws(sending.requestId, sending: lock.withLock { open } ? sending : nil, feedback: latest)
    }

    @discardableResult
    func follow(_ sending: CpConfirmSending, sleep: CpBrainCommandRun.Sleep? = nil) async -> Bool {
        await cpConfirmFollow(sending.requestId, isCurrent: {
            self.lock.withLock { self.open } && cpConfirmWaitEnded(sending, feedback: self.latest)
        }, read: { self.read() }, settle: { data in
            let keeps = self.lock.withLock { () -> Bool in
                self.settles += 1
                return self.keeps
            }
            guard keeps else { return }
            try? self.store.reconcile(with: data, at: self.clock.now)
        }, clock: { self.clock.now }, sleep: sleep ?? { self.clock.advance($0) })
    }

    private func read() -> Data? {
        let due = lock.withLock { () -> (@Sendable (Home) -> Void)? in
            count += 1
            return hook?.at == count ? hook?.run : nil
        }
        due?(self)
        guard let word = self.word(clock.now) else { return nil }
        return CpBrainSlowCommandTests.rows(word, note: word == "failed" ? "ChargePoint refused the join" : nil, id: rowId)
    }

    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var date: Date
        init(_ date: Date) { self.date = date }
        var now: Date { lock.withLock { date } }
        func advance(_ seconds: TimeInterval) { lock.withLock { date = date.addingTimeInterval(seconds) } }
    }
}
