import Foundation
import Testing
@testable import HearthKit

/// QA-182 (P1): every ChargePoint key tapped on the Live Activity shows how it ended. Keep charging
/// showed nothing at all; a step was lost to any newer state (the brain's push, or the phone's own
/// re-read after the command) before its result was known; without the brain the step just closed.
/// A step never outlives its offer, hold or session, and never covers a newer one.
@Suite("The Live Activity shows how each command ended (QA-182)")
struct CpLiveOutcomeTests {
    static let t0 = Date(timeIntervalSince1970: 1_790_000_000)
    static let origin = "origin-a"

    static func offer(at time: TimeInterval = 0, deadline: TimeInterval = 165, origin: String = Self.origin) -> CpLiveContent {
        CpLiveContent(phase: .offer, word: "You're up", deadline: t0.addingTimeInterval(deadline), charger: "SEA41-29",
                      site: "Work", snoozesLeft: 1, autoOn: false, origin: origin,
                      checkedAt: t0.addingTimeInterval(time), updatedAt: t0.addingTimeInterval(time))
    }

    /// ChargePoint asks "Still need to charge?": Keep charging and I'm done.
    static func notCharging(at time: TimeInterval = 0) -> CpLiveContent {
        var c = CpLiveContent(phase: .held, word: "Not charging", deadline: t0.addingTimeInterval(600), charger: "SEA41-29",
                              site: "Work", autoOn: false, origin: origin, checkedAt: t0.addingTimeInterval(time),
                              updatedAt: t0.addingTimeInterval(time))
        c.holdKind = CpLiveHoldKind.notCharging.rawValue
        return c
    }

    static func record(_ command: String, kind: CpConfirmKind, on content: CpLiveContent, ends: CpConfirmSendEnd? = nil,
                       endsAt: TimeInterval = 20) throws -> CpPendingConfirm {
        let request = try #require(CpConfirmRequest(kind: kind, origin: content.origin, autoMode: nil))
        let box = Book()
        var opened = cpOpenPendingConfirm(request, surface: .liveActivity,
                                          context: CpConfirmContext(site: "Work", address: "", chargers: 1, snoozesLeft: 1, autoArmed: false),
                                          token: "tok", now: t0)
        opened.deadline = content.deadline
        box.record = opened.sending(.perform(command), runId: "run", requestIds: ["r1"], now: t0)
        if let ends { box.book.finish(.liveActivity, token: "tok", runId: "run", end: ends, now: t0.addingTimeInterval(endsAt)) }
        return try #require(box.record)
    }

    final class Book: @unchecked Sendable {
        var record: CpPendingConfirm?
        var saves = true
        struct Full: Error {}
        var book: CpPendingConfirmBook {
            CpPendingConfirmBook(load: { _ in self.record }, save: { if self.saves { self.record = $0 } else { throw Full() } },
                                 clear: { _ in self.record = nil })
        }
    }

    static func drawn(_ content: CpLiveContent, _ record: CpPendingConfirm?, at time: TimeInterval, stale: Bool = false,
                      feedback: CpBrainCommandFeedback? = nil, readingAfter: String? = nil,
                      corrected: CpBrainCorrection? = nil) -> CpCardModel {
        let now = t0.addingTimeInterval(time)
        return CpCardModel.live(cpLiveDrawn(content, stale: stale, record: record, feedback: feedback,
                                            readingAfter: readingAfter, corrected: corrected, now: now), account: nil, now: now)
    }

    // MARK: Keep charging

    @Test("Keep charging says it is running at once, with nothing to tap")
    func keepChargingRuns() throws {
        let box = Book()
        let sent = box.book.sendAtOnce("still", on: Self.notCharging(), token: "tok", runId: "run", requestIds: ["r1"], now: Self.t0)
        #expect(sent == .sent)
        let card = Self.drawn(Self.notCharging(), box.record, at: 1)
        #expect(card.working?.title == "Keeping on…" && card.keys.isEmpty)
    }

    @Test("A second tap while Keep charging runs sends nothing more")
    func keepChargingOnce() throws {
        let box = Book()
        _ = box.book.sendAtOnce("still", on: Self.notCharging(), token: "tok", runId: "run", requestIds: ["r1"], now: Self.t0)
        let again = box.book.sendAtOnce("still", on: Self.notCharging(), token: "tok2", runId: "run2", requestIds: ["r2"],
                                        now: Self.t0.addingTimeInterval(0.3))
        #expect(again == .busy)
        #expect(box.record?.token == "tok" && box.record?.sending?.requestIds == ["r1"])
    }

    @Test("Keep charging whose step can't be kept is still sent: a full disk never blocks it")
    func keepChargingUnkept() {
        let box = Book(); box.saves = false
        #expect(box.book.sendAtOnce("still", on: Self.notCharging(), token: "tok", runId: "run", requestIds: ["r1"],
                                    now: Self.t0) == .unkept)
    }

    @Test("Keep charging that failed says so, with Try again; unanswered, it says no answer")
    func keepChargingEnds() throws {
        let failed = Self.drawn(Self.notCharging(), try Self.record("still", kind: .still, on: Self.notCharging(),
                                                                   ends: .failed(CpBrainText.unreachable)), at: 21)
        #expect(failed.caption?.text == "Keep charging didn't go through · try again" && failed.caption?.short == "Didn't go through")
        #expect(failed.keys.map(\.action) == [.liveCancel(token: "tok"),
                                              .liveAnswer(token: "tok", answer: .choose(.perform("still")))])
        let unanswered = Self.drawn(Self.notCharging(), try Self.record("still", kind: .still, on: Self.notCharging()),
                                    at: CpBrainCommandFeedback.pendingFor + 1)
        #expect(unanswered.caption?.text == cpCardNoAnswerCaption && unanswered.caption?.short == "No response")
        let notSent = Self.drawn(Self.notCharging(), try Self.record("still", kind: .still, on: Self.notCharging(),
                                                                    ends: .failed("Keep charging wasn't sent")), at: 21)
        #expect(notSent.caption?.text == "Keep charging wasn't sent · try again" && notSent.caption?.short == "Not sent")
        #expect(notSent.keys == failed.keys, "the same Try again")
    }

    @Test("Keep charging's Try again goes only to the prompt it was tapped on, read again first")
    func keepChargingRetryChecksFirst() throws {
        let run = try Self.record("still", kind: .still, on: Self.notCharging(), ends: .failed("x"))
        let now = Self.t0.addingTimeInterval(22)
        #expect(cpLiveRetryCheck(run, read: true, on: Self.notCharging(at: 21), resend: false, now: now) == .send(origin: Self.origin))
        #expect(cpLiveRetryCheck(run, read: false, on: Self.notCharging(), resend: false, now: now)
                == .unread(end: .failed("Keep charging wasn't sent")))
        // The same request again, after no answer: the first may have gone through.
        #expect(cpLiveRetryCheck(run, read: false, on: Self.notCharging(), resend: true, now: now) == .unread(end: .unsettled))
        var later = Self.notCharging(at: 21), charging = Self.notCharging(at: 21)
        later.deadline = Self.t0.addingTimeInterval(900)
        charging.phase = .charging; charging.holdKind = nil; charging.deadline = nil
        for gone in [later, charging, Self.offer(at: 21), nil] {
            #expect(cpLiveRetryCheck(run, read: true, on: gone, resend: false, now: now) == .gone)
        }
        #expect(cpLiveRetryCheck(nil, read: true, on: Self.notCharging(), resend: false, now: now) == .gone)
    }

    @Test("Keep charging confirmed: the card again, never no answer")
    func keepChargingDone() throws {
        let done = try Self.record("still", kind: .still, on: Self.notCharging(), ends: .done, endsAt: 3)
        for (time, stale) in [(4.0, false), (120.0, true)] {
            let card = Self.drawn(Self.notCharging(), done, at: time, stale: stale)
            #expect(card.caption == nil && card.working == nil)
            #expect(card.keys.map(\.command) == ["still", "done"])
        }
    }

    @Test("Keep charging never opens a question, on any surface or by a link")
    func keepChargingNeverAsks() throws {
        #expect(CpConfirmRequest(url: URL(string: "hearth://chargepoint/still?origin=x")!) == nil)
        #expect(!cpLiveStepKinds.contains(.still))
    }

    // MARK: A newer state

    @Test("The brain's push of a newer state keeps the step: working, then its failure")
    func pushKeepsTheStep() throws {
        let pushed = Self.offer(at: 9)
        #expect(Self.drawn(pushed, try Self.record("accept", kind: .accept, on: Self.offer()), at: 10).working?.title == "Accepting…")
        let failed = Self.drawn(pushed, try Self.record("accept", kind: .accept, on: Self.offer(),
                                                       ends: .failed(CpBrainText.unreachable)), at: 21)
        #expect(failed.caption?.text == "Couldn't accept · try again")
        #expect(failed.keys.map(\.command) == ["", "accept"])
    }

    @Test("A refusal survives the phone's own re-read of a newer state")
    func rereadKeepsTheRefusal() throws {
        let reread = Self.offer(at: 21)
        let refused = try Self.record("accept", kind: .accept, on: Self.offer(), ends: .failed("Hearth Brain refused it"))
        let content = try #require(cpLiveRunShown(refused, on: reread, now: Self.t0.addingTimeInterval(22)))
        #expect(content.updatedAt == reread.updatedAt, "over the newer state, not the old one")
        #expect(cpLiveFailedButtons(content)?.title == "Couldn't accept")
        #expect(content.stepUntil == refused.expiresAt)
    }

    @Test("The brain's row, read later, ends a step whose own wait was lost")
    func laterReadSettles() throws {
        let running = try Self.record("accept", kind: .accept, on: Self.offer())
        let refused = CpBrainCommandFeedback(scope: "s", command: "accept", requestId: "r1", startedAt: Self.t0,
                                             endedAt: Self.t0.addingTimeInterval(8), failure: "refused", done: false)
        #expect(Self.drawn(Self.offer(at: 9), running, at: 10, feedback: refused).caption?.text == "Couldn't accept · try again")
        let corrected = CpBrainCorrection(requestId: "r1", note: "Accept didn't take · Try again")
        let done = try Self.record("accept", kind: .accept, on: Self.offer(), ends: .done, endsAt: 4)
        #expect(Self.drawn(Self.offer(at: 9), done, at: 10, corrected: corrected).caption?.text == "Couldn't accept · try again")
    }

    @Test("Confirmed and still being read, it keeps working; read, the card")
    func doneWaitsForTheRead() throws {
        let done = try Self.record("accept", kind: .accept, on: Self.offer(), ends: .done, endsAt: 4)
        #expect(Self.drawn(Self.offer(), done, at: 5, readingAfter: "r1").working?.title == "Accepting…")
        #expect(Self.drawn(Self.offer(), done, at: 5).working == nil)
    }

    @Test("A lost answer reads as no answer over a newer state too, stale or not")
    func unansweredOverNewer() throws {
        let running = try Self.record("accept", kind: .accept, on: Self.offer())
        let late = CpBrainCommandFeedback.pendingFor + 1
        #expect(Self.drawn(Self.offer(at: 9), running, at: late).caption?.text == cpCardNoAnswerCaption)
        #expect(Self.drawn(Self.offer(at: 9), running, at: 20, stale: true).caption?.text == cpCardNoAnswerCaption,
                "nothing redraws a stale activity, so it never stays on Accepting…")
    }

    // MARK: Never past its offer, hold or session, never over a newer one

    @Test("A step never covers another target, or a newer offer of the same charger")
    func neverANewerOffer() throws {
        for end in [nil, CpConfirmSendEnd.failed("x")] {
            let run = try Self.record("accept", kind: .accept, on: Self.offer(), ends: end)
            for newer in [Self.offer(at: 21, origin: "origin-b"), Self.offer(at: 21, deadline: 900)] {
                let card = Self.drawn(newer, run, at: 22)
                #expect(card.keys.map(\.command) == ["accept", "snooze"] && card.caption == nil && card.working == nil)
            }
        }
    }

    @Test("A step goes with its key: the accept landed, the hold is shown")
    func goesWithItsKey() throws {
        var held = Self.offer(at: 21); held.phase = .held; held.word = "On hold"
        held.holdKind = CpLiveHoldKind.held.rawValue
        #expect(cpLiveRunShown(try Self.record("accept", kind: .accept, on: Self.offer(), ends: .failed("x")), on: held,
                               now: Self.t0.addingTimeInterval(22)) == nil)
    }

    @Test("A step ends when its offer runs out, drawn from the record or in the content")
    func endsWithItsOffer() throws {
        let run = try Self.record("accept", kind: .accept, on: Self.offer(), ends: .failed("x"), endsAt: 150)
        let content = try #require(cpLiveRunShown(run, on: Self.offer(), now: Self.t0.addingTimeInterval(151)))
        for c in [content, Self.offer(at: 9)] {
            let card = Self.drawn(c, run, at: 166, stale: true)
            #expect(card.caption == nil && !card.keys.contains { $0.command == "accept" })
        }
        // The step in the content, its record gone.
        for stale in [false, true] {
            let late = cpLiveDrawn(content, stale: stale, record: nil, feedback: nil, now: Self.t0.addingTimeInterval(166))
            #expect(late.pendingStep == nil)
        }
    }

    @Test("The widget's step, a step still asking and a closed one draw nothing on the activity")
    func onlyItsOwnRun() throws {
        let request = try #require(CpConfirmRequest(kind: .accept, origin: Self.origin, autoMode: nil))
        let context = CpConfirmContext(site: "Work", address: "", chargers: 1, snoozesLeft: 1, autoArmed: false)
        var widget = cpOpenPendingConfirm(request, surface: .widget, context: context, token: "w", now: Self.t0)
        widget.deadline = Self.offer().deadline
        let asking = cpOpenPendingConfirm(request, surface: .liveActivity, context: context, token: "a", now: Self.t0)
        for record in [widget.sending(.perform("accept"), runId: "r", requestIds: ["1"], now: Self.t0), asking, nil] {
            #expect(cpLiveRunShown(record, on: Self.offer(), now: Self.t0.addingTimeInterval(2)) == nil)
        }
    }

    // MARK: Without the brain

    static func phoneOrigin(assignment: String = "00000000-0000-0000-0000-0000000000B1", action: String) throws -> String {
        let id = { (n: String) in "00000000-0000-0000-0000-0000000000" + n }
        let wire: [String: Any] = [
            "context": ["accountGeneration": id("A1"), "selectionRevision": id("A2"), "runID": id("A3"),
                        "modeRevision": id("A4"), "settingsRevision": id("A5")],
            "queueRevision": id("B0"), "assignmentRevision": assignment, "actionRevision": action,
        ]
        let encoded = try #require(String(data: JSONSerialization.data(withJSONObject: wire), encoding: .utf8))
        _ = try #require(CpRenderedOrigin.decode(encoded), "an origin the phone really sends")
        return encoded
    }

    static func phoneOffer(_ origin: String, at time: TimeInterval = 0) -> CpLiveContent {
        var c = offer(at: time, origin: origin); c.updatedAt = nil
        return c
    }

    @Test("The phone's own origin names the same offer after each action; another assignment is another")
    func phoneTarget() throws {
        let a1 = "00000000-0000-0000-0000-0000000000C1", a2 = "00000000-0000-0000-0000-0000000000C2"
        #expect(cpLiveSameTarget(try Self.phoneOrigin(action: a1), try Self.phoneOrigin(action: a2)))
        #expect(!cpLiveSameTarget(try Self.phoneOrigin(action: a1),
                                  try Self.phoneOrigin(assignment: "00000000-0000-0000-0000-0000000000B2", action: a2)))
        #expect(!cpLiveSameTarget("", ""))
    }

    @Test("Without the brain: not sent is a failure with Try again, aimed at the offer as it is now")
    func phoneNotSent() throws {
        let before = Self.phoneOffer(try Self.phoneOrigin(action: "00000000-0000-0000-0000-0000000000C1"))
        let after = Self.phoneOffer(try Self.phoneOrigin(action: "00000000-0000-0000-0000-0000000000C2"), at: 2)
        let run = try Self.record("accept", kind: .accept, on: before, ends: .failed("Accept wasn't sent"))
        let card = Self.drawn(after, run, at: 21)
        #expect(card.caption?.text == "Couldn't accept · try again")
        #expect(run.retargeted(to: after.origin).origin == after.origin)
        #expect(run.retargeted(to: "origin-b").origin == before.origin, "never to another target")
    }

    @Test("Without the brain: no reply says so at once and offers a check, never a second send; a later read closes it")
    func phoneNoAnswer() throws {
        let origin = try Self.phoneOrigin(action: "00000000-0000-0000-0000-0000000000C1")
        let run = try Self.record("accept", kind: .accept, on: Self.phoneOffer(origin), ends: .noAnswer)
        let card = Self.drawn(Self.phoneOffer(origin, at: 19), run, at: 21)
        #expect(card.caption?.text == cpCardNoAnswerCaption)
        #expect(card.keys.map(\.action) == [.liveCancel(token: "tok"), .phoneCheck])
        #expect(Self.drawn(Self.phoneOffer(origin, at: 40), run, at: 41).keys.map(\.command) == ["accept", "snooze"])
    }

    @Test("What the phone's own store says about its last command")
    func phoneEnds() {
        #expect(cpLivePhoneEnd(uncertain: false, pending: false, feedback: nil, action: nil) == .done)
        #expect(cpLivePhoneEnd(uncertain: true, pending: true, feedback: .noResponse, action: "accept") == .noAnswer)
        #expect(cpLivePhoneEnd(uncertain: false, pending: true, feedback: nil, action: "accept") == .noAnswer)
        #expect(cpLivePhoneEnd(uncertain: false, pending: false, feedback: .noResponse, action: "accept") == .noAnswer)
        #expect(cpLivePhoneEnd(uncertain: false, pending: false, feedback: .notSent, action: "accept") == .failed("Accept wasn't sent"))
        #expect(cpLivePhoneEnd(uncertain: false, pending: false, feedback: .offerChanged, action: "accept")
                == .failed(CpFeedback.offerChanged.message))
    }
}
