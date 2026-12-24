import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// QA-312: a charger command nobody knows the end of. A 502, 503 or 504 is looked for at the brain
/// like a lost answer, and the same key tapped again goes out as the same request, which the brain
/// runs at most once.
@Suite struct CpBrainRepeatTests {
    private typealias C = CpBrainCommandTests
    private typealias F = CpBrainFixture
    private static let id = "0b7c6a52-3f0e-4c1a-9d6e-2a8f1e4b5c90"
    private static let otherOffer = HaBrainTarget(phase: "ACCEPT_PENDING", stationIds: .value([201]),
                                                  deviceId: .value(201), port: .value(1), startMs: .value(1_799_999_999_000))

    private struct End { let result: CpBrainCommandResult; let sent: [String]; let reads: Int; let took: TimeInterval }

    private func end(reply: Result<HaBrainCommandReply, HaError> = .success(.accepted(requestId: id)),
                     looksFirst: Bool = false, _ polls: [Result<Data, HaError>]) async -> End {
        let brain = ScriptedBrain(reply: reply, polls: polls), clock = RepeatClock(F.t0)
        let result = await CpBrainCommandRun.run(.action("still")!, target: C.offerTarget, requestId: Self.id,
                                                 looksFirst: looksFirst, calls: brain.calls,
                                                 clock: { clock.now }, sleep: { clock.advance($0) })
        return End(result: result, sent: await brain.sent, reads: await brain.reads, took: clock.now.timeIntervalSince(F.t0))
    }

    // MARK: - A: 502, 503 and 504

    @Test(arguments: [502, 503, 504])
    func aGatewayErrorIsLookedForBeforeAnythingIsSaid(code: Int) async {
        let failure = Result<HaBrainCommandReply, HaError>.failure(HaClient.brainFailure(code))
        let done = await end(reply: failure, [.success(C.rows("running")), .success(C.rows("finished"))])
        #expect(done.result == .done && done.reads == 2 && done.sent == [Self.id])
        let refused = await end(reply: failure, [.success(C.rows("failed", note: "Not in line"))])
        #expect(refused.result == .failed("Not in line") && refused.sent == [Self.id])
        // The brain stays away: no answer, so Try again reads first and keeps the id.
        let unseen = await end(reply: failure, [])
        #expect(unseen.result == .failed(CpBrainCommandText.timeout) && unseen.sent == [Self.id])
        #expect(unseen.took == CpBrainCommandRun.ackWindow, "looked for the whole time")
        #expect(cpConfirmSendEnd(result: unseen.result) == .unsettled)
    }

    /// The brain's own no is still an answer: nothing is waited for.
    @Test(arguments: [403, 404])
    func aRefusalIsStillFinal(code: Int) async {
        let end = await end(reply: .failure(HaClient.brainFailure(code)), [.success(C.rows("finished"))])
        #expect(end.result != .done && end.result != .failed(CpBrainCommandText.timeout) && end.reads == 0)
    }

    // MARK: - B: the same key tapped again

    @Test func aRepeatIsLookedForFirstAndSentOnlyWhenNotFound() async {
        let done = await end(looksFirst: true, [.success(C.rows("finished"))])
        #expect(done.result == .done && done.sent.isEmpty)
        let failed = await end(looksFirst: true, [.success(C.rows("failed", note: "Not in line"))])
        #expect(failed.result == .failed("Not in line") && failed.sent.isEmpty)
        let running = await end(looksFirst: true, [.success(C.rows("running")), .success(C.rows("finished"))])
        #expect(running.result == .done && running.sent.isEmpty)
        // Running, then no reading: waited on as a running one, never called unanswered.
        let long = await end(looksFirst: true, [.success(C.rows("running"))])
        #expect(long.result == .stillRunning && long.sent.isEmpty && long.took == CpBrainCommandRun.resultWindow)
        let none = await end(looksFirst: true, [.success(Data(#"{"requests":[]}"#.utf8)), .success(C.rows("finished"))])
        #expect(none.result == .done && none.sent == [Self.id], "the same id, once")
        let unread = await end(looksFirst: true, [.failure(HaClient.brainFailure(503)), .success(C.rows("finished"))])
        #expect(unread.result == .done && unread.sent == [Self.id])
        let first = await end([.success(C.rows("finished"))])
        #expect(first.sent == [Self.id] && first.reads == 1, "a first tap reads nothing before it is sent")
    }

    /// Two waits on one id: the one without an answer never writes over the end the other one read.
    @Test(arguments: [CpBrainCommandResult.failed(CpBrainCommandText.timeout), .stillRunning])
    func aKnownEndStays(late: CpBrainCommandResult) throws {
        for known in [CpBrainCommandResult.done, .failed("Not in line")] {
            try store(sent("still"), ended: known) {
                let kept = $0.latest(scope: F.scope)
                try $0.finish(requestId: Self.id, result: late, at: F.t0.addingTimeInterval(5))
                #expect($0.latest(scope: F.scope) == kept && kept != nil)
            }
        }
        // The other way round, the known end is written, a failure too.
        for (known, failure) in [(CpBrainCommandResult.done, nil), (.failed("Not in line"), "Not in line" as String?)] {
            try store(sent("still"), ended: late) {
                try $0.finish(requestId: Self.id, result: known, at: F.t0.addingTimeInterval(5))
                let kept = $0.latest(scope: F.scope)
                #expect(kept?.done == (failure == nil) && kept?.failure == failure)
            }
        }
    }

    /// Done comes only from the brain's row, so it corrects a failure one try was told; a second done moves nothing.
    @Test func doneCorrectsAFailureOnce() throws {
        try store(sent("still"), ended: .failed(HaBrainText.notAllowed)) {
            try $0.finish(requestId: Self.id, result: .done, at: F.t0.addingTimeInterval(5))
            let done = $0.latest(scope: F.scope)
            #expect(done?.done == true)
            try $0.finish(requestId: Self.id, result: .done, at: F.t0.addingTimeInterval(10))
            #expect($0.latest(scope: F.scope) == done)
        }
    }

    #if DEBUG
    /// The tap matrix clears it as a case starts: the same command is then a new request.
    @Test(arguments: [CpBrainCommandResult.failed(CpBrainCommandText.timeout), .stillRunning, nil])
    func aClearedCommandIsNotRepeated(ended: CpBrainCommandResult?) throws {
        try store(sent("still"), ended: ended) {
            #expect(earlier($0, sent("still")) == Self.id, "without the clearing it is the same request")
            try $0.clear()
            #expect(earlier($0, sent("still")) == nil)
            try $0.clear()      // nothing there: no error
        }
    }

    /// One still waiting for its answer as the record is cleared leaves nothing behind when it ends.
    @Test func aCommandThatEndsAfterTheClearingWritesNothing() throws {
        for result in [CpBrainCommandResult.done, .failed("Not in line"), .failed(CpBrainCommandText.timeout), .stillRunning] {
            try store(sent("still"), ended: nil) {
                try $0.clear()
                try $0.finish(requestId: Self.id, result: result, at: F.t0.addingTimeInterval(65))
                try $0.reconcile(with: C.rows("finished", id: Self.id), at: F.t0.addingTimeInterval(66))
                #expect($0.latest(scope: F.scope) == nil)
            }
        }
    }
    #endif

    private func sent(_ word: String, _ target: HaBrainTarget? = C.offerTarget, minutes: Int? = nil) -> CpBrainCommandFeedback.Sent {
        .init(.action(word, snoozeMinutes: minutes)!, target: target)
    }

    private func store(_ item: CpBrainCommandFeedback.Sent?, ended result: CpBrainCommandResult?,
                       _ body: (CpBrainCommandFeedbackStore) throws -> Void) throws {
        let folder = C.folder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = C.feedbackStore(folder)
        try store.begin(scope: F.scope, command: "still", requestId: Self.id, sent: item, at: F.t0)
        if let result { try store.finish(requestId: Self.id, result: result, at: F.t0) }
        try body(store)
    }

    private func earlier(_ store: CpBrainCommandFeedbackStore, _ next: CpBrainCommandFeedback.Sent,
                         after seconds: TimeInterval = 30, scope: String = F.scope) -> String? {
        store.earlierRequestId(scope: scope, for: next, now: F.t0.addingTimeInterval(seconds))
    }

    @Test(arguments: [CpBrainCommandResult.failed(CpBrainCommandText.timeout), .stillRunning, nil])
    func theSameCommandWithNoKnownEndKeepsItsId(ended: CpBrainCommandResult?) throws {
        try store(sent("still"), ended: ended) {
            #expect(earlier($0, sent("still")) == Self.id)
            #expect(earlier($0, sent("accept")) == nil, "another command")
            #expect(earlier($0, sent("still", Self.otherOffer)) == nil, "the same command on another offer")
            #expect(earlier($0, sent("still"), scope: "someone else") == nil)
            #expect(earlier($0, sent("still"), after: -1) == nil, "a clock set back")
        }
    }

    @Test(arguments: [CpBrainCommandResult.done, .failed("Not in line"), .failed(HaBrainText.notAllowed)])
    func aCommandWithAKnownEndIsNewWhenTappedAgain(ended: CpBrainCommandResult) throws {
        try store(sent("still"), ended: ended) { #expect(earlier($0, sent("still")) == nil) }
    }

    /// As long as the card shows it: the failure's 5 minutes; for one lost or still running, its own wait before them.
    @Test func aLaterTapIsANewRequest() throws {
        let shown = CpBrainCommandFeedback.failureShownFor
        let ends: [(CpBrainCommandResult?, TimeInterval)] = [
            (.failed(CpBrainCommandText.timeout), shown), (nil, CpBrainCommandFeedback.pendingFor + shown),
            (.stillRunning, CpBrainCommandFeedback.stillWorkingShownFor + shown),
        ]
        for (ended, until) in ends {
            try store(sent("still"), ended: ended) {
                #expect(earlier($0, sent("still"), after: until - 1) == Self.id)
                #expect(earlier($0, sent("still"), after: until) == nil)
            }
        }
    }

    @Test func snoozesLengthAndStopsSessionCount() throws {
        let lengths = CP_SNOOZE_CHOICE_MINUTES
        try store(sent("snooze", minutes: lengths[0]), ended: nil) {
            #expect(earlier($0, sent("snooze", minutes: lengths[0])) == Self.id)
            #expect(earlier($0, sent("snooze", minutes: lengths[1])) == nil)
        }
        func stop(_ session: Int) throws -> CpBrainCommandFeedback.Sent {
            var request = CpBrainCommandRequest.action("stop")!
            request.stopTarget = try #require(HaBrainStopTarget(snapshot: Data(#"{"stopTarget":{"sessionId":\#(session)}}"#.utf8)))
            return .init(request, target: nil)
        }
        let seven = try stop(7), eight = try stop(8)
        try store(seven, ended: nil) {
            #expect(earlier($0, seven) == Self.id)
            #expect(earlier($0, eight) == nil)
        }
    }

    /// A record an older Hearth wrote says nothing of what was sent: a new request, and it still reads.
    @Test func anOlderRecordIsNeverRepeated() throws {
        try store(nil, ended: .failed(CpBrainCommandText.timeout)) {
            #expect($0.current(scope: F.scope)?.requestId == Self.id)
            #expect(earlier($0, sent("still")) == nil)
        }
    }

    /// Every key and the old confirm link ask for it (`CpWidgetOperation`); Settings doesn't.
    @Test func theCardsKeysAskForIt() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        func text(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }
        let keys = try text("Shared/CpWidgetOperation.swift"), settings = try text("Hearth/SettingsRuntime.swift")
        #expect(keys.components(separatedBy: "repeatsEarlier: true").count == 3)
        #expect(!settings.contains("repeatsEarlier"))
        // The sheet an old link opens brings no ids, and they are passed on as given: so it repeats a key's, and a key repeats its.
        #expect(try text("Hearth/HearthApp.swift").contains("await CpCardSource.send(step, origin: request.origin, via: .widget)\n"))
        let source = try text("Shared/CpCardSource.swift")
        #expect(source.contains("via: HaBrainCommandVia, requestIds: [String]? = nil,"))
        #expect(source.components(separatedBy: "requestIds: requestIds,").count == 3)
        let commands = try text("Shared/CpBrainCommands.swift")
        #expect(commands.contains("repeatsEarlier && requestId == nil"))
        #expect(commands.contains("requestId ?? earlier ?? CpBrainCommandRequest.newRequestId()"))
        #expect(commands.contains("looksFirst: earlier != nil"))
        #expect(commands.contains("requestId: requestId, sent: sent, at: Date()"))
    }
}

private actor ScriptedBrain {
    private let reply: Result<HaBrainCommandReply, HaError>
    private var polls: [Result<Data, HaError>]
    private(set) var sent: [String] = []
    private(set) var reads = 0
    init(reply: Result<HaBrainCommandReply, HaError>, polls: [Result<Data, HaError>]) { self.reply = reply; self.polls = polls }

    nonisolated var calls: CpBrainCommandCalls {
        CpBrainCommandCalls(send: { _, id, _, _ in try await self.send(id) }, snapshotJson: { try await self.read() })
    }
    private func send(_ id: String) throws -> HaBrainCommandReply { sent.append(id); return try reply.get() }
    private func read() throws -> Data {
        reads += 1
        guard !polls.isEmpty else { throw HaClient.brainFailure(503) }
        return try polls.removeFirst().get()
    }
}

private final class RepeatClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date
    init(_ start: Date) { value = start }
    var now: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
}
