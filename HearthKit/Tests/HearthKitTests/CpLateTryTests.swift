import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// QA-416: "Try again" on the Live Activity works for as long as the no-answer step is shown. After its 5 minutes it
/// only ever does what was asked, for the same offer or session; otherwise nothing is sent and the step closes.
@Suite struct CpLateTryTests {
    private typealias F = CpBrainFixture
    private static let id = "0b7c6a52-3f0e-4c1a-9d6e-2a8f1e4b5c90"
    private static let tappedAt = F.t0.addingTimeInterval(2)

    private static func target(_ phase: String, start: Int64? = 1_799_999_985_000) -> HaBrainTarget {
        HaBrainTarget(phase: phase, stationIds: .value([101, 102]), deviceId: start == nil ? .null : .value(101),
                      port: start == nil ? .null : .value(1), startMs: start.map { .value($0) } ?? .null)
    }

    private static func session(_ id: Int64) -> HaBrainStopTarget? { HaBrainStopTarget(object: ["sessionId": NSNumber(value: id)]) }

    private static func origin(_ target: HaBrainTarget?) throws -> String {
        try #require(CpBrainKeyOrigin(scope: F.scope, target: target).encoded)
    }

    private static func reading(_ target: HaBrainTarget?, session: HaBrainStopTarget? = nil, scope: String = F.scope) -> CpBrainViewRecord {
        CpBrainViewRecord(scope: scope, brainNow: F.t0, state: F.offered, display: F.iPhoneDisplay(F.offered), observedAt: F.t0,
                          requestedAt: F.t0, receivedAt: F.t0, target: target, canStop: true, stopTarget: session)
    }

    /// The step's choice made at `tappedAt` as request `id`, its end unknown: our timeout, or never confirmed.
    private static func book(_ kind: CpConfirmKind, _ step: CpConfirmStep, target: HaBrainTarget?, unconfirmed: Bool,
                             surface: CpConfirmSurface = .liveActivity) throws -> MemoryBook {
        let book = MemoryBook(), origin = try Self.origin(target)
        let request = try #require(CpConfirmRequest(kind: kind, origin: origin, autoMode: nil))
        book.records[surface] = cpOpenPendingConfirm(request, surface: surface, context: CpPendingConfirmTests.context, token: "t", now: F.t0)
        let first = book.book.answer(surface, token: "t", answer: .choose(step), now: tappedAt, runId: "run-1", requestIds: [id])
        #expect(first == .send(step, origin: origin))
        book.book.finish(surface, token: "t", runId: "run-1", end: unconfirmed ? .failed(CP_ACTION_UNCERTAIN) : .unsettled,
                         now: tappedAt.addingTimeInterval(8))
        return book
    }

    private static let keyed: [(CpConfirmKind, CpConfirmStep, String)] = [
        (.accept, .perform("accept"), "ACCEPT_PENDING"), (.snooze, .perform("snooze", snoozeMinutes: 30), "PENDING_PLUG_IN"),
        (.unsnooze, .perform("unsnooze"), "PASS"),
        (.done, .perform("done"), "CHARGING_FAULT"), (.stop, .perform("stop"), "CHARGING")]

    // MARK: Same target

    @Test(arguments: [false, true])
    func afterSixMinutesTheSameTargetIsSentExactlyOnce(unconfirmed: Bool) throws {
        for (kind, step, phase) in Self.keyed {
            let target = Self.target(phase), origin = try Self.origin(target)
            let book = try Self.book(kind, step, target: target, unconfirmed: unconfirmed)
            let expires = try #require(book.records[.liveActivity]?.expiresAt)
            let late = max(expires, Self.tappedAt.addingTimeInterval(360))
            var sent = 0
            for (tap, runId) in ["run-2", "run-3", "run-4"].enumerated() {
                let outcome = book.book.answer(.liveActivity, token: "t", answer: .choose(step), now: late.addingTimeInterval(Double(tap)),
                                               shownOrigin: origin, runId: runId, requestIds: ["new-\(tap)"])
                if tap > 0 { #expect(outcome == .busy, "\(kind)") } else {
                    #expect(outcome == (unconfirmed ? .send(step, origin: origin) : .retry(step, origin: origin)), "\(kind)")
                    #expect(book.records[.liveActivity]?.sending?.requestIds == [unconfirmed ? "new-0" : Self.id])
                }
                guard outcome.sends ?? outcome.retries != nil else { continue }
                let checked = cpLateTryCheck(step, origin: origin, sentStop: Self.session(7), done: false,
                                             reading: Self.reading(target, session: Self.session(7)))
                guard case .same(let checkedOrigin) = checked else { Issue.record("\(kind): \(checked)"); continue }
                sent += 1
                let key = try #require(CpBrainKeyOrigin.decode(checkedOrigin))
                #expect(key.target == target && key.stopTarget?.sessionId == (kind == .stop ? 7 : nil), "Stop names its session itself")
            }
            #expect(sent == 1, "\(kind)")
        }
    }

    /// The phone never saw the yes, and keeps no outcome of it: the brain's take-back alone says that it didn't take (QA-522).
    @Test func aLateTryAfterATakeBackIsOneNewRequest() throws {
        let target = Self.target("ACCEPT_PENDING"), origin = try Self.origin(target), step = CpConfirmStep.perform("accept")
        let takenBack = CpBrainCorrection(requestId: Self.id, note: "It didn't take · Try again")
        let seen = CpBrainCommandFeedback(scope: F.scope, command: "accept", requestId: Self.id, startedAt: Self.tappedAt,
                                          endedAt: Self.tappedAt.addingTimeInterval(4), failure: nil, done: true)
        func tap(_ corrected: CpBrainCorrection?, _ feedback: CpBrainCommandFeedback?, shown: String? = nil) throws -> (outcome: CpPendingConfirmOutcome, ids: [String]?) {
            let book = try Self.book(.accept, step, target: target, unconfirmed: false)
            let late = max(try #require(book.records[.liveActivity]?.expiresAt), Self.tappedAt.addingTimeInterval(360))
            let outcome = book.book.answer(.liveActivity, token: "t", answer: .choose(step), now: late, shownOrigin: shown ?? origin,
                                           feedback: feedback, corrected: corrected, runId: "run-2", requestIds: ["new"])
            return (outcome, book.records[.liveActivity]?.sending?.requestIds)
        }
        let sent = try tap(takenBack, nil)
        #expect(sent.outcome == .send(step, origin: origin) && sent.ids == ["new"])
        let newer = Self.target("ACCEPT_PENDING", start: 1_800_000_300_000)
        #expect(cpLateTryCheck(step, origin: origin, sentStop: nil, done: false, reading: Self.reading(newer)) == .gone, "another offer: nothing goes out")
        #expect(try tap(takenBack, nil, shown: try Self.origin(newer)).outcome == .cardChanged)
        let again = try tap(nil, nil)
        #expect(again.outcome == .retry(step, origin: origin) && again.ids == [Self.id], "nobody knows: the same request")
        #expect(try tap(takenBack, seen).outcome == .expired, "the kept yes closes a late step, taken back or not")
    }

    // MARK: Another target, already done, or not known

    @Test func anotherOfferOrSessionOrAnEndedOneSendsNothing() throws {
        for (kind, step, phase) in Self.keyed where kind != .stop {
            let target = Self.target(phase), origin = try Self.origin(target)
            let newer = Self.target(phase, start: 1_800_000_300_000), newerOrigin = try Self.origin(newer)
            for reading in [Self.reading(newer), Self.reading(Self.target("WAITING", start: nil)), Self.reading(nil), Self.reading(target, scope: "another")] {
                #expect(cpLateTryCheck(step, origin: origin, sentStop: nil, done: false, reading: reading) == .gone, "\(kind)")
            }
            // The activity already shows the newer offer: the tap itself is refused.
            let book = try Self.book(kind, step, target: target, unconfirmed: true)
            #expect(book.book.answer(.liveActivity, token: "t", answer: .choose(step), now: Self.tappedAt.addingTimeInterval(400),
                                     shownOrigin: newerOrigin) == .cardChanged)
            #expect(book.records[.liveActivity] == nil, "the step closes")
        }
        let stop = CpConfirmStep.perform("stop"), charging = Self.target("CHARGING"), origin = try Self.origin(charging)
        for (sent, now) in [(Self.session(7), Self.session(8)), (Self.session(7), nil), (nil, Self.session(7))] {
            #expect(cpLateTryCheck(stop, origin: origin, sentStop: sent, done: false, reading: Self.reading(charging, session: now)) == .gone)
        }
    }

    @Test func whatIsAlreadyDoneSendsNothing() throws {
        let target = Self.target("ACCEPT_PENDING"), origin = try Self.origin(target), step = CpConfirmStep.perform("accept")
        #expect(cpLateTryCheck(step, origin: origin, sentStop: nil, done: true, reading: Self.reading(target)) == .gone)
        #expect(cpLateTryCheck(step, origin: origin, sentStop: nil, done: false, reading: Self.reading(Self.target("PENDING_PLUG_IN"))) == .gone)
        // Known before the tap: the step has closed.
        let book = try Self.book(.accept, step, target: target, unconfirmed: false)
        let done = CpBrainCommandFeedback(scope: F.scope, command: "accept", requestId: Self.id, startedAt: Self.tappedAt,
                                          endedAt: Self.tappedAt.addingTimeInterval(90), failure: nil, done: true)
        #expect(book.book.answer(.liveActivity, token: "t", answer: .choose(step), now: Self.tappedAt.addingTimeInterval(400),
                                 shownOrigin: origin, feedback: done) == .expired)
    }

    @Test func withoutAReadingNothingIsSentAndTheStepStays() throws {
        let origin = try Self.origin(Self.target("ACCEPT_PENDING"))
        #expect(cpLateTryCheck(.perform("accept"), origin: origin, sentStop: nil, done: false, reading: nil) == .unread)
    }

    // MARK: No target to know it by: 5 minutes

    /// Leave goes to the brain without its target, so a late one could give up a newer place or an offer nobody saw, even when the
    /// brain's last snapshot still names the old one. An offer ChargePoint gives no start for can't be told from the next.
    @Test func leaveAndAnOfferWithNoStartCloseAtFiveMinutes() throws {
        let leave = CpConfirmStep.perform("leave"), accept = CpConfirmStep.perform("accept"), start: Int64 = 1_799_999_985_000
        for (kind, step, phase, start) in [(.leave, leave, "WAITING", nil), (.leave, leave, "ACCEPT_PENDING", start),
                                           (.leave, leave, "PENDING_PLUG_IN", start), (.accept, accept, "ACCEPT_PENDING", nil)]
            as [(CpConfirmKind, CpConfirmStep, String, Int64?)] {
            let target = Self.target(phase, start: start), origin = try Self.origin(target)
            #expect(cpLateTryCheck(step, origin: origin, sentStop: nil, done: false, reading: Self.reading(target)) == .gone)
            let book = try Self.book(kind, step, target: target, unconfirmed: true), expires = try #require(book.records[.liveActivity]?.expiresAt)
            let still = book.book.answer(.liveActivity, token: "t", answer: .choose(step), now: expires.addingTimeInterval(-1), shownOrigin: origin)
            #expect(still == .send(step, origin: origin), "within the 5 minutes as before")
            let late = try Self.book(kind, step, target: target, unconfirmed: true)
            #expect(late.book.answer(.liveActivity, token: "t", answer: .choose(step), now: expires, shownOrigin: origin) == .expired)
        }
    }

    @Test func thatStepIsDrawnForItsFiveMinutesOnly() throws {
        let now = F.t0, until = now.addingTimeInterval(300), deadline = now.addingTimeInterval(65)
        for (start, stays) in [(nil, false), (1_799_999_985_000, true)] as [(Int64?, Bool)] {
            let phase = start == nil ? "WAITING" : "ACCEPT_PENDING", answer = start == nil ? "perform:leave" : "perform:accept"
            let origin = try Self.origin(Self.target(phase, start: start))
            let keys = try #require(cpLiveContent(CpCardSurfaceParityTests.state(phase), origin: origin, checkedAt: now))
            let working = try #require(cpLiveWorkingContent(shown: keys, stored: nil, answer: answer, origin: origin, token: "t", until: deadline))
            let ended = try #require(cpLiveFailedContent(shown: working, answer: answer, token: "t", until: until, line: CP_ACTION_UNCERTAIN))
            #expect(cpLiveDrawn(ended, stale: true, now: until.addingTimeInterval(-60)) == ended, "stale for another reason")
            #expect(cpLiveDrawn(ended, stale: true, now: until) == (stays ? ended : keys))
            #expect(cpLiveKeepingWorking(keys, over: ended, running: false, now: until.addingTimeInterval(-1)).pendingStep == ended.pendingStep)
            #expect((cpLiveKeepingWorking(keys, over: ended, running: false, now: until).pendingStep != nil) == stays)
            // Our own timeout: no answer from the deadline on, then the same 5 minutes.
            let late = deadline.addingTimeInterval(300)
            #expect(cpLiveFailedButtons(cpLiveDrawn(working, stale: true, now: late.addingTimeInterval(-1)))?.title == cpLiveNoAnswerTitle)
            #expect((cpLiveDrawn(working, stale: true, now: late).pendingStep != nil) == stays)
            let kept = cpLiveKeepingWorking(keys, over: working, running: true, now: deadline.addingTimeInterval(9))
            #expect(cpLiveFailedButtons(kept)?.title == cpLiveNoAnswerTitle)
            #expect(kept.stepUntil == (stays ? nil : late), "it goes stale, so it closes by itself")
            #expect((cpLiveKeepingWorking(keys, over: working, running: true, now: late).pendingStep != nil) == stays)
        }
    }

    // MARK: What stays as it was

    @Test func theWidgetAndAKnownFailureStillEndAfterFiveMinutes() throws {
        let target = Self.target("ACCEPT_PENDING"), origin = try Self.origin(target), step = CpConfirmStep.perform("accept")
        let late = Self.tappedAt.addingTimeInterval(400)
        let widget = try Self.book(.accept, step, target: target, unconfirmed: true, surface: .widget)
        #expect(widget.book.answer(.widget, token: "t", answer: .choose(step), now: late, shownOrigin: origin) == .expired)
        let failed = try Self.book(.accept, step, target: target, unconfirmed: false)
        failed.book.finish(.liveActivity, token: "t", runId: "run-1", end: .failed("Offer expired"), now: Self.tappedAt.addingTimeInterval(9))
        #expect(failed.book.answer(.liveActivity, token: "t", answer: .choose(step), now: late, shownOrigin: origin) == .expired)
        let cancelled = try Self.book(.accept, step, target: target, unconfirmed: true)
        #expect(cancelled.book.answer(.liveActivity, token: "t", answer: .cancel, now: late, shownOrigin: origin) == .expired)
        #expect(cancelled.records[.liveActivity] == nil)
    }
}
