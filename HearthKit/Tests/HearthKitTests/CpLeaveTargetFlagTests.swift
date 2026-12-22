import Foundation
import HearthCore
import Testing
@testable import HearthKit

private typealias F = CpBrainFixture
private typealias L = CpLeaveReadsFirstTests

/// QA-183: Leave names what its card showed to a brain that says it takes that; any doubt reads first.
@Suite("Leave names its target only to a brain that takes one (QA-183)")
struct CpLeaveTargetFlagTests {
    final class Kept: @unchecked Sendable {
        private let lock = NSLock()
        private var value: CpLeaveTargetFlag?
        init(_ value: CpLeaveTargetFlag?) { self.value = value }
        var flag: CpLeaveTargetFlag? { lock.withLock { value } }
        func set(_ flag: CpLeaveTargetFlag) { lock.withLock { value = flag } }
    }

    /// A brain that answers every Leave with a target `reply`, and takes one without.
    final class Brain: @unchecked Sendable {
        private let lock = NSLock()
        private var log: [String] = []
        private let withTarget: HaBrainCommandReply
        private let row: Data
        private let now: Data
        init(_ now: HaBrainTarget, withTarget: HaBrainCommandReply, row: Data = CpBrainCommandTests.rows("finished", id: L.requestId)) throws {
            self.withTarget = withTarget; self.row = row
            self.now = try CpBrainCommandTests.snapshot(F.offered, target: now)
        }
        var calls: [String] { lock.withLock { log } }
        var asCalls: CpBrainCommandCalls {
            CpBrainCommandCalls(send: { word, id, _, target in
                self.lock.withLock { self.log.append(target == nil ? word : word + " with \(target!.phase)") }
                return target == nil ? .accepted(requestId: id) : self.withTarget
            }, snapshotJson: {
                self.lock.withLock {
                    let sent = self.log.contains { $0 != "read" }
                    self.log.append("read")
                    return sent ? self.row : self.now
                }
            })
        }
    }

    /// One tap, as the app sends it.
    static func tap(_ shown: HaBrainTarget?, _ brain: Brain, _ kept: Kept, scope: String = "a") async -> CpBrainCommandResult {
        await CpBrainCommandRun.run(.action("leave")!, target: shown, requestId: L.requestId, calls: brain.asCalls,
                                    leaveNamesTarget: kept.flag?.names(shown, scope: scope) == true,
                                    leaveTargetRefused: { kept.set(.refusing(shown, scope: scope)) }, sleep: { _ in })
    }

    @Test("Flagged: the shown target goes with Leave, exactly as drawn, and nothing is read first")
    func flagged() async throws {
        let brain = try Brain(L.offer(), withTarget: .accepted(requestId: L.requestId))
        #expect(await Self.tap(L.offer(), brain, Kept(CpLeaveTargetFlag(scope: "a", takes: true))) == .done)
        #expect(brain.calls == ["leave with ACCEPT_PENDING", "read"])
    }

    @Test("The brain's own refusal is shown and nothing is sent again")
    func refused() async throws {
        let note = "The offer changed — check again"
        let brain = try Brain(L.offer(), withTarget: .accepted(requestId: L.requestId),
                              row: CpBrainCommandTests.rows("failed", note: note, id: L.requestId))
        #expect(await Self.tap(L.waiting, brain, Kept(CpLeaveTargetFlag(scope: "a", takes: true))) == .failed(note))
        #expect(brain.calls == ["leave with WAITING", "read"])
    }

    @Test("Missing, false, another scope, or nothing shown: read first, no target")
    func readsFirst() async throws {
        let flags: [(CpLeaveTargetFlag?, HaBrainTarget?)] = [
            (nil, L.waiting), (CpLeaveTargetFlag(scope: "a", takes: false), L.waiting),
            (CpLeaveTargetFlag(scope: "b", takes: true), L.waiting), (CpLeaveTargetFlag(scope: "a", takes: true), nil)]
        for (flag, shown) in flags {
            let brain = try Brain(L.waiting, withTarget: .refused("bad target"))
            #expect(await Self.tap(shown, brain, Kept(flag)) == .done)
            #expect(brain.calls == ["read", "leave", "read"])
        }
    }

    @Test("A rolled-back brain: its refusal sends nothing, and the next tap works, whatever a later snapshot says")
    func rolledBack() async throws {
        for saysTrueAgain in [false, true] {
            let kept = Kept(CpLeaveTargetFlag(scope: "a", takes: true))
            let first = try Brain(L.waiting, withTarget: .refused("bad target"))
            #expect(await Self.tap(L.waiting, first, kept) == .failed("Leave wasn't sent"))
            #expect(first.calls == ["leave with WAITING"], "never sent again by itself")
            #expect(kept.flag?.names(L.offer(), scope: "a") == false, "off for the whole scope at once")
            if saysTrueAgain { kept.set(.noting(kept.flag, scope: "a", takes: true)) }
            #expect(kept.flag?.names(L.offer(), scope: "a") == saysTrueAgain)
            let next = try Brain(L.waiting, withTarget: .refused("bad target"))
            #expect(await Self.tap(L.waiting, next, kept) == .done)
            #expect(next.calls == ["read", "leave", "read"])
        }
    }

    @Test("Try again with the same id never says it wasn't sent: the first one may have gone through")
    func resendIsUnknown() async throws {
        func again(_ brain: Brain, names: Bool, ago: TimeInterval = 0) async -> CpBrainCommandResult {
            await CpBrainCommandRun.run(.action("leave")!, target: L.waiting, requestId: L.requestId, calls: brain.asCalls,
                dispatch: CpBrainDispatch(clock: WidgetDispatchClock(tap: Date(timeIntervalSinceNow: -ago)), resend: true),
                leaveNamesTarget: names, sleep: { _ in })
        }
        let unknown = CpBrainCommandResult.failed(CpBrainCommandText.timeout)
        #expect(await again(try Brain(L.waiting, withTarget: .refused("bad target")), names: true) == unknown)
        #expect(await again(try Brain(L.waiting, withTarget: .refused("x")), names: false, ago: 16) == unknown)
        let unread = try L.Brain(L.waiting, failing: URLError(.timedOut))
        #expect(await CpBrainCommandRun.run(.action("leave")!, target: L.waiting, requestId: L.requestId, calls: unread.asCalls,
                                            dispatch: CpBrainDispatch(resend: true), sleep: { _ in }) == unknown)
        #expect(cpConfirmSendEnd(result: unknown) == .unsettled, "the step reads as no answer, not as a failure")
    }

    @Test("An id the brain knows as another command keeps its own line, and the flag")
    func reusedId() async throws {
        let kept = Kept(CpLeaveTargetFlag(scope: "a", takes: true))
        let brain = try Brain(L.waiting, withTarget: .refused(CP_REQUEST_ID_REUSED))
        #expect(await Self.tap(L.waiting, brain, kept) == .failed(CpBrainCommandText.requestIdReused))
        #expect(kept.flag?.names(L.waiting, scope: "a") == true)
    }

    @Test("Another refusal keeps the flag and its own line")
    func otherRefusals() async throws {
        let kept = Kept(CpLeaveTargetFlag(scope: "a", takes: true))
        let brain = try Brain(L.waiting, withTarget: .watchOnly)
        #expect(await Self.tap(L.waiting, brain, kept) == .failed(CpBrainCommandText.watchOnly))
        #expect(kept.flag?.names(L.waiting, scope: "a") == true)
    }

    @Test("The flag is the snapshot's capabilities.leaveTarget; missing or damaged is false")
    func decoded() {
        func takes(_ text: String) -> Bool { CpBrainViewDecoder.takesLeaveTarget(Data(text.utf8)) }
        #expect(takes(#"{"capabilities":{"leaveTarget":true}}"#))
        for text in [#"{"capabilities":{"joinAuto":true}}"#, #"{"capabilities":{"leaveTarget":false}}"#,
                     #"{"capabilities":{"leaveTarget":"yes"}}"#, "{}", ""] { #expect(!takes(text)) }
    }

    @Test("Out of line on the re-read: the step closes and the card is the current one, with its own keys")
    func outOfLineShowsNow() async throws {
        let origin = CpBrainKeyOrigin(scope: F.scope, target: L.waiting).encoded ?? ""
        let request = try #require(CpConfirmRequest(kind: .leave, origin: origin, autoMode: nil))
        var step = cpOpenPendingConfirm(request, surface: .widget, context: CpConfirmContext(site: "MG1", address: "", chargers: 4, snoozesLeft: nil, autoArmed: false), token: "t", now: F.t0)
        step = step.sending(.perform("leave"), runId: "run", requestIds: [L.requestId], now: F.t0)
        step.sending = step.sending?.failed(CpBrainCommandText.cardChanged, at: F.t0)
        let read = await F.read(try CpBrainCommandTests.snapshot(F.phases[0].1, target: nil), store: nil)
        let store = CpBrainCommandTests.feedbackStore(CpBrainCommandTests.folder())
        try store.begin(scope: F.scope, command: "leave", requestId: L.requestId, at: F.t0)
        try store.finish(requestId: L.requestId, result: .failed(CpBrainCommandText.cardChanged), at: F.t0)
        let failed = try #require(store.current(scope: F.scope))
        let card = CpBrainCard.actionable(read, scope: F.scope, feedback: failed, now: F.t0)
        let plain = CpBrainCard.actionable(read, scope: F.scope, feedback: nil, now: F.t0)
        #expect(cpPendingConfirmShown(step, surface: .widget, now: F.t0, shownOrigin: card.brainOrigin) == nil)
        #expect(card.bigAnswer == plain.bigAnswer && card.unit == plain.unit)
        #expect(card.actionLabel == "Join" && card.keys == plain.keys && !card.working)
    }
}
