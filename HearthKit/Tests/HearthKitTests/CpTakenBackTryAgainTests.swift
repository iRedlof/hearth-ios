import Foundation
import Testing
import HearthCore
@testable import HearthKit

/// QA-522: Hearth Brain confirmed a command, then took it back (`corrected`, brain 0.3.12). The step
/// says so with Try again, and that tap has to send: once, as a new request, for that command only.
@Suite("Try again after a done the brain took back (QA-522)")
struct CpTakenBackTryAgainTests {
    private typealias P = CpPendingConfirmTests
    private static let takenBack = CpBrainCorrection(requestId: "R1", note: "It didn't take · Try again")

    private static func at(_ seconds: TimeInterval) -> Date { P.opened.addingTimeInterval(seconds) }

    /// `kind`'s step opened at 0 s, answered at 2 s as request r1, done at 6 s unless this phone never
    /// saw that (`seen`).
    private static func done(_ kind: CpConfirmKind = .accept, on surface: CpConfirmSurface, seen: Bool = true,
                             origin: String = P.origin, deadline: Date? = nil) throws
        -> (book: MemoryBook, answer: CpConfirmAnswer) {
        let book = MemoryBook()
        var record = cpOpenPendingConfirm(try P.request(kind, origin: origin), surface: surface, context: P.context,
                                          token: P.token, now: P.opened)
        record.deadline = deadline
        book.records[surface] = record
        let answer = CpConfirmAnswer.choose(try #require(record.content.choices.first).step)
        #expect(book.book.answer(surface, token: P.token, answer: answer, now: at(2), runId: "run-1", requestIds: ["r1"]).sends != nil)
        if seen { book.book.finish(surface, token: P.token, runId: "run-1", end: .done, now: at(6)) }
        return (book, answer)
    }

    /// Try again at `seconds`, as run-2 with the new request r2.
    private static func tryAgain(_ step: (book: MemoryBook, answer: CpConfirmAnswer), on surface: CpConfirmSurface,
                                 at seconds: TimeInterval, corrected: CpBrainCorrection?, answer: CpConfirmAnswer? = nil,
                                 shownOrigin: String = P.origin, feedback: CpBrainCommandFeedback? = nil) -> CpPendingConfirmOutcome {
        step.book.book.answer(surface, token: P.token, answer: answer ?? step.answer, now: at(seconds), shownOrigin: shownOrigin,
                              feedback: feedback, corrected: corrected, runId: "run-2", requestIds: ["r2"])
    }

    /// The kept outcome of `requestId`, done at 6 s.
    private static func finished(_ requestId: String) -> CpBrainCommandFeedback {
        CpBrainCommandFeedback(scope: CpBrainFixture.scope, command: "accept", requestId: requestId, startedAt: at(2), endedAt: at(6),
                               failure: nil, done: true)
    }

    private static func sendsNothing(_ outcome: CpPendingConfirmOutcome) -> Bool { outcome.sends == nil && outcome.retries == nil }

    @Test("One tap sends the command once, as a new request; a quick second tap sends nothing", arguments: CpConfirmSurface.allCases,
          [CpConfirmKind.join, .leave, .accept, .snooze])
    func oneTapSendsOnce(_ surface: CpConfirmSurface, _ kind: CpConfirmKind) throws {
        let step = try Self.done(kind, on: surface)
        guard case .choose(let command) = step.answer else { Issue.record("no choice"); return }
        #expect(Self.tryAgain(step, on: surface, at: 8, corrected: Self.takenBack) == .send(command, origin: P.origin))
        let sent = try #require(step.book.records[surface])
        #expect(sent.sending?.requestIds == ["r2"] && sent.sending?.runId == "run-2")
        #expect(cpPendingConfirmPhase(sent, feedback: nil, now: Self.at(8.2), corrected: Self.takenBack) == .loading,
                "the old take-back, still in the kept answer, isn't the new run's")
        #expect(Self.tryAgain(step, on: surface, at: 8.2, corrected: Self.takenBack) == .busy)
        #expect(step.book.records[surface] == sent, "the step keeps loading")
    }

    /// The card draws the failure then too. `r1`: the kept outcome is this command's; `other`: another's, so the
    /// step counts as running, and as unanswered once its wait is over (8 s, 68 s).
    @Test("A take-back of a yes the step itself never saw: the tap sends a new request too",
          arguments: CpConfirmSurface.allCases,
          [("r1", TimeInterval(8)), ("other", 8), ("other", 2 + CpBrainCommandFeedback.pendingFor + 1)])
    func unseenDoneSendsToo(_ surface: CpConfirmSurface, _ kept: (String, TimeInterval)) throws {
        let step = try Self.done(on: surface, seen: false)
        #expect(Self.tryAgain(step, on: surface, at: kept.1, corrected: Self.takenBack, feedback: Self.finished(kept.0))
                == .send(.perform("accept"), origin: P.origin))
        #expect(step.book.records[surface]?.sending?.requestIds == ["r2"])
    }

    /// As before QA-522, for the choice and for Not yet alike: the question closes, or keeps loading while it runs.
    @Test("Without a take-back nothing is sent again: running, still being read, or done", arguments: CpConfirmSurface.allCases,
          [CpConfirmKind.join, .leave, .accept, .snooze])
    func noTakeBackSendsNothing(_ surface: CpConfirmSurface, _ kind: CpConfirmKind) throws {
        for cancels in [false, true] {
            let step = try Self.done(kind, on: surface)
            let kept = try #require(step.book.records[surface])
            #expect(cpPendingConfirmPhase(kept, feedback: nil, now: Self.at(8), readingAfter: "r1") == .finding, "still being read")
            #expect(cpPendingConfirmPhase(kept, feedback: nil, now: Self.at(8)) == .done, "the yes stands")
            #expect(Self.tryAgain(step, on: surface, at: 8, corrected: nil, answer: cancels ? .cancel : nil) == .expired)
            #expect(step.book.records[surface] == nil, "the question closes")
            let running = try Self.done(kind, on: surface, seen: false), before = running.book.records[surface]
            #expect(Self.tryAgain(running, on: surface, at: 8, corrected: nil, answer: cancels ? .cancel : nil) == .busy)
            #expect(before != nil && running.book.records[surface] == before, "it keeps loading")
        }
    }

    @Test("Another command's take-back opens nothing, nor does the old one for the newer run", arguments: CpConfirmSurface.allCases)
    func oldTakeBackSendsNothing(_ surface: CpConfirmSurface) throws {
        let earlier = CpBrainCorrection(requestId: "r0", note: "It didn't take · Try again")
        #expect(Self.sendsNothing(Self.tryAgain(try Self.done(on: surface), on: surface, at: 8, corrected: earlier)))
        let step = try Self.done(on: surface)
        #expect(Self.tryAgain(step, on: surface, at: 8, corrected: Self.takenBack).sends != nil)
        step.book.book.finish(surface, token: P.token, runId: "run-2", end: .done, now: Self.at(12))
        #expect(Self.sendsNothing(Self.tryAgain(step, on: surface, at: 14, corrected: Self.takenBack)), "r2 stands")
    }

    @Test("Cancel, a changed card and a step past its time still send nothing after a take-back", arguments: CpConfirmSurface.allCases)
    func closingStaysClosing(_ surface: CpConfirmSurface) throws {
        #expect(Self.tryAgain(try Self.done(on: surface), on: surface, at: 8, corrected: Self.takenBack, answer: .cancel) == .cancelled)
        #expect(Self.tryAgain(try Self.done(on: surface), on: surface, at: 8, corrected: Self.takenBack,
                              shownOrigin: "another") == .cardChanged)
        let over = 6 + CpBrainCommandFeedback.failureShownFor
        #expect(Self.tryAgain(try Self.done(on: surface), on: surface, at: over - 1, corrected: Self.takenBack).sends != nil)
        #expect(Self.tryAgain(try Self.done(on: surface), on: surface, at: over, corrected: Self.takenBack) == .expired)
    }

    /// A late tap is left to ChargePoint, as every other Try again (main, 2026-12-25), but only for the offer it was tapped on.
    @Test("After the offer's time the tap still names the original offer, never a newer one", arguments: CpConfirmSurface.allCases,
          [CpConfirmKind.accept, .snooze])
    func lateTapNamesTheOriginalOffer(_ surface: CpConfirmSurface, _ kind: CpConfirmKind) throws {
        func offer(startMs: Int64) throws -> (target: HaBrainTarget, origin: String) {
            let target = HaBrainTarget(phase: "ACCEPT_PENDING", stationIds: .value([101, 102]), deviceId: .value(101), port: .value(1),
                                       startMs: .value(startMs))
            return (target, try #require(CpBrainKeyOrigin(scope: "scope-a", target: target).encoded))
        }
        let original = try offer(startMs: 1_000), newer = try offer(startMs: 2_000)
        func late(shown: String) throws -> CpPendingConfirmOutcome {
            Self.tryAgain(try Self.done(kind, on: surface, origin: original.origin, deadline: Self.at(7)), on: surface, at: 8,
                          corrected: Self.takenBack, shownOrigin: shown)
        }
        let sent = try #require(try late(shown: original.origin).sends)
        #expect(CpBrainKeyOrigin.decode(sent.origin)?.target == original.target)
        #expect(try late(shown: newer.origin) == .cardChanged, "a newer offer of the same charger: nothing is sent")
    }

    @Test("The app hands the kept answer's take-back to the tap")
    func wiring() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let store = try String(contentsOf: root.appendingPathComponent("Shared/CpPendingConfirmStore.swift"), encoding: .utf8)
        let tap = try #require(store.range(of: "static func answer("))
        #expect(store[tap.upperBound...].contains("corrected: CpBrainViewCache.current()?.corrected"))
    }
}
