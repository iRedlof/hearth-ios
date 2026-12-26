import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// QA-416: "Try again" on Stop means the charging session of the first Stop, also within its 5 minutes. Hearth Brain refuses
/// it when that session is over; the step then closes onto the card as it is, never "Couldn't stop".
@Suite struct CpStopAgainTests {
    private typealias F = CpBrainFixture
    private static let id = "0b7c6a52-3f0e-4c1a-9d6e-2a8f1e4b5c90", nextId = "5d1f0c3e-6b7a-4e2d-8c9b-1a2b3c4d5e6f"
    private static let tappedAt = F.t0.addingTimeInterval(2), stop = CpConfirmStep.perform("stop")
    private static let target = HaBrainTarget(phase: "CHARGING", stationIds: .value([101]), deviceId: .value(101), port: .value(1),
                                              startMs: .value(1_799_999_985_000))

    private static func session(_ id: Int64) throws -> HaBrainStopTarget { try #require(HaBrainStopTarget(object: ["sessionId": NSNumber(value: id)])) }

    private static func origin(session: HaBrainStopTarget? = nil) throws -> String {
        try #require(CpBrainKeyOrigin(scope: F.scope, target: target, canStop: session == nil ? nil : true, stopTarget: session).encoded)
    }

    private static func sent(_ session: HaBrainStopTarget) throws -> CpBrainCommandFeedback.Sent {
        var request = try #require(CpBrainCommandRequest.action("stop"))
        request.stopTarget = session
        return .init(request, target: target)
    }

    /// The store after a Stop for `session` went out as `id`; `failure`: how it ended.
    private static func store(_ session: Int64 = 7, failure: String?) throws -> CpBrainCommandFeedbackStore {
        let store = CpBrainCommandFeedbackStore(storage: Memory())
        try store.begin(scope: F.scope, command: "stop", requestId: id, sent: sent(Self.session(session)), at: tappedAt)
        if let failure { try store.finish(requestId: id, result: .failed(failure), at: tappedAt.addingTimeInterval(8)) }
        return store
    }

    private static func sending(_ id: String) -> CpConfirmSending {
        CpConfirmSending(answer: "perform:stop", requestIds: [id], runId: "run", startedAt: tappedAt)
    }

    private final class Memory: CpBrainModeStorage, @unchecked Sendable {
        private let lock = NSLock()
        private var data: Data?
        func read() throws -> Data? { lock.withLock { data } }
        func update(_ body: (Data?) throws -> Data?) throws { try lock.withLock { if let next = try body(data) { data = next } } }
        func remove() throws { lock.withLock { data = nil } }
    }

    // MARK: What is sent

    @Test(arguments: [CpBrainCommandText.timeout, CP_ACTION_UNCERTAIN, "Not charging"])
    func tryAgainNamesTheFirstStopsSessionWhateverTheCardShowsNow(failure: String) async throws {
        let first = try #require(try Self.store(failure: failure).latest(scope: F.scope))
        let plain = try Self.origin()
        let again = try #require(cpStopAgainOrigin(Self.stop, origin: plain, failure: failure, first: first))
        // Another session is on the card by now: the send neither takes it nor reads for it.
        let newer = CpBrainViewRecord(scope: F.scope, brainNow: F.t0, state: F.offered, display: F.iPhoneDisplay(F.offered), observedAt: F.t0,
                                      requestedAt: F.t0, receivedAt: F.t0, target: Self.target, canStop: true, stopTarget: try Self.session(8))
        let out = await CpBrainCard.liveStopOrigin(again, kept: { newer }, read: { Issue.record("no extra read") })
        #expect(CpBrainKeyOrigin.decode(out)?.stopTarget?.sessionId == 7)
        #expect(CpBrainKeyOrigin.decode(out)?.target == Self.target && CpBrainKeyOrigin.decode(out)?.stopIsLive == true)
    }

    @Test func aFirstSessionNobodyKnowsSendsNothing() throws {
        // Another command took the record's place, or the first one never got as far.
        let plain = try Self.origin()
        #expect(cpStopAgainOrigin(Self.stop, origin: plain, failure: nil, first: nil) == nil)
        #expect(cpStopAgainOrigin(Self.stop, origin: plain, failure: "Not charging", first: nil) == nil)
    }

    @Test func whatNeedsNoSessionKeepsItsOrigin() throws {
        let plain = try Self.origin(), named = try Self.origin(session: Self.session(7))
        #expect(cpStopAgainOrigin(Self.stop, origin: named, failure: nil, first: nil) == named, "the widget's names it already")
        #expect(cpStopAgainOrigin(.perform("accept"), origin: plain, failure: nil, first: nil) == plain)
        #expect(cpStopAgainOrigin(Self.stop, origin: plain, failure: CpBrainCommandText.stopUnavailable, first: nil) == plain,
                "no Stop ever left the phone: this is the first")
    }

    // MARK: The refusal

    @Test func aTryAgainRefusedForItsSessionClosesTheStepAndLeavesTheCard() throws {
        for sameRequest in [true, false] {
            let store = try Self.store(failure: sameRequest ? CpBrainCommandText.timeout : CP_ACTION_UNCERTAIN)
            let id = sameRequest ? Self.id : Self.nextId, at = Self.tappedAt.addingTimeInterval(70)
            try store.triesAgain(requestId: Self.id)
            try store.begin(scope: F.scope, command: "stop", requestId: id, sent: Self.sent(Self.session(7)), at: at)
            try store.finish(requestId: id, result: .failed(CpBrainCommandText.sessionChanged), at: at.addingTimeInterval(3))
            let feedback = try #require(store.latest(scope: F.scope)), now = at.addingTimeInterval(4)
            #expect(!feedback.done, "the brain never said it stopped")
            let ended = Self.sending(id).failed(CpBrainCommandText.sessionChanged, at: now)
            for sending in [Self.sending(id), ended] { #expect(cpConfirmSendPhase(sending, feedback: feedback, now: now) == .done) }
            let card = F.iPhoneDisplay(F.offered)
            #expect(feedback.applied(to: card, now: now) == card)
            #expect(feedback.redrawDates(after: now).isEmpty)
        }
    }

    /// Try again looks for the first request before it sends: its row may already say so.
    @Test func theFirstRequestsOwnRowReadByTryAgainClosesItToo() throws {
        let store = try Self.store(failure: CpBrainCommandText.timeout)
        try store.triesAgain(requestId: Self.id)
        let row: [String: Any] = ["requests": [["id": Self.id, "outcome": "failed", "note": CpBrainCommandText.sessionChanged]]]
        try store.reconcile(with: JSONSerialization.data(withJSONObject: row), at: Self.tappedAt.addingTimeInterval(70))
        let feedback = try #require(store.latest(scope: F.scope))
        #expect(feedback.failure == CpBrainCommandText.sessionChanged)
        #expect(cpConfirmSendPhase(Self.sending(Self.id), feedback: feedback, now: Self.tappedAt.addingTimeInterval(71)) == .done)
    }

    @Test func aFirstStopAndEveryOtherFailureStillSaySo() throws {
        let now = Self.tappedAt.addingTimeInterval(9), card = F.iPhoneDisplay(F.offered)
        let first = try #require(try Self.store(failure: CpBrainCommandText.sessionChanged).latest(scope: F.scope))
        #expect(cpConfirmSendPhase(Self.sending(Self.id), feedback: first, now: now) == .failed(CpBrainCommandText.sessionChanged))
        #expect(first.applied(to: card, now: now) != card)

        let store = try Self.store(failure: CP_ACTION_UNCERTAIN)
        try store.triesAgain(requestId: Self.id)
        try store.begin(scope: F.scope, command: "stop", requestId: Self.nextId, sent: Self.sent(Self.session(7)), at: Self.tappedAt)
        try store.finish(requestId: Self.nextId, result: .failed("Not charging"), at: now)
        let other = try #require(store.latest(scope: F.scope))
        #expect(cpConfirmSendPhase(Self.sending(Self.nextId), feedback: other, now: now) == .failed("Not charging"))
        #expect(other.applied(to: card, now: now) != card)

        // A later Stop for another session is a first one again.
        try store.begin(scope: F.scope, command: "stop", requestId: Self.id, sent: Self.sent(Self.session(8)), at: Self.tappedAt)
        try store.finish(requestId: Self.id, result: .failed(CpBrainCommandText.sessionChanged), at: now)
        let later = try #require(store.latest(scope: F.scope))
        #expect(cpConfirmSendPhase(Self.sending(Self.id), feedback: later, now: now) == .failed(CpBrainCommandText.sessionChanged))
    }

    @Test func onlyThatStopIsMarked() throws {
        let store = try Self.store(failure: CpBrainCommandText.timeout), before = store.latest(scope: F.scope)
        try store.triesAgain(requestId: Self.nextId)
        #expect(store.latest(scope: F.scope) == before)
    }
}
