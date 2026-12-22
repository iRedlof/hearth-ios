import Foundation
import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import HearthCore
import HearthCoreTestSupport

final class CpOwnedRuntimeTests: XCTestCase {
    private func configured(armed: Bool = false) throws -> (CpStateStore, URL) {
        let directory = try CpStoreFixture.directory(self)
        let store = CpStateStore(directory: directory)
        _ = try store.bootstrap(legacy: CpLegacyState(session: CpStoreFixture.session,
            location: CpStoreFixture.location, runWire: armed ? "1|0|0|7|0|||" : "0|0|0|7|0|||"), now: CpStoreFixture.now)
        return (store, directory)
    }

    func testRefreshPublishesTypedOwnedEvidenceAndProviderFailureKeepsOriginalTime() async throws {
        let (store, directory) = try configured()
        let clock = CpFixtureClock()
        let transport = CpRuntimeTransport()
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { clock.now })
        let first = try await runtime.refresh(runAuto: false)
        XCTAssertEqual(first.actionLabel, "Join")
        XCTAssertNotNil(try store.snapshot(now: clock.now).renderedOrigin?.observationID)
        let observedAt = try store.snapshot(now: clock.now).reading?.observedAt
        transport.status = "{}"
        clock.advance(1)
        let failed = try await runtime.refresh(runAuto: false)
        XCTAssertTrue(failed.stale)
        XCTAssertEqual(try store.snapshot(now: clock.now).reading?.observedAt, observedAt)
        // Android keeps Join on a failed check; the runtime refuses the stale card's tap.
        XCTAssertEqual(failed.actionLabel, "Join")
        let origin = try XCTUnwrap(try store.snapshot(now: clock.now).renderedOrigin)
        XCTAssertEqual(try store.claim(origin: origin, action: .join, now: clock.now), .rejected(.detailsChanged))
    }

    func testDuplicateManualJoinDoesNotDispatchAgainAndDoesNotArmAuto() async throws {
        let (store, directory) = try configured()
        let clock = CpFixtureClock()
        let transport = CpRuntimeTransport()
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { clock.now })
        _ = try await runtime.refresh(runAuto: false)
        let origin = try XCTUnwrap(store.snapshot(now: clock.now).renderedOrigin)
        _ = try await runtime.perform(origin: origin, action: .join)
        _ = try? await runtime.perform(origin: origin, action: .join)
        XCTAssertEqual(transport.mutations, 1)
        XCTAssertFalse(try store.snapshot(now: clock.now).run.armed)
    }

    func testExplicitJoinAutoDoesNotSwitchToResumeWhenPreflightQueueChanges() async throws {
        let (store, directory) = try configured()
        let clock = CpFixtureClock()
        let transport = CpRuntimeTransport()
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { clock.now })
        _ = try await runtime.refresh(runAuto: false)
        let origin = try XCTUnwrap(store.snapshot(now: clock.now).renderedOrigin)
        transport.status = CpRuntimeTransport.waiting
        _ = try? await runtime.setAuto(origin: origin, desired: .join)
        XCTAssertEqual(transport.mutations, 0)
        XCTAssertFalse(try store.snapshot(now: clock.now).run.armed)
    }

    func testAdmittedTransportFailureBecomesUncertainAndNeverReplays() async throws {
        let (store, directory) = try configured(armed: true)
        let clock = CpFixtureClock()
        let transport = CpRuntimeTransport()
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { clock.now })
        _ = try await runtime.refresh(runAuto: false)
        let origin = try XCTUnwrap(store.snapshot(now: clock.now).renderedOrigin)
        transport.failMutation = true
        _ = try? await runtime.perform(origin: origin, action: .join)
        let uncertain = try store.snapshot(now: clock.now)
        XCTAssertEqual(uncertain.operation?.stage, .uncertain)
        _ = try? await runtime.perform(origin: origin, action: .join)
        XCTAssertEqual(transport.mutations, 1)
        _ = try await runtime.setAuto(origin: XCTUnwrap(uncertain.renderedOrigin), desired: .pause)
        XCTAssertFalse(try store.snapshot(now: clock.now).run.armed)
        XCTAssertNotNil(try store.snapshot(now: clock.now).operation)
        clock.advance(1)
        _ = try await runtime.refresh(runAuto: false)
        XCTAssertNil(try store.snapshot(now: clock.now).operation)
    }

    // MARK: QA-68: a join or leave whose 200 proves nothing is settled by one re-read, never re-sent

    private static let blockPage = "<html><body>Access to this page has been denied</body></html>"

    /// `after`: what ChargePoint's status says once the join arrived.
    private func join(reply: String, after: String) async throws -> (CpSnapshot, CpStoreSnapshot, CpRuntimeTransport, Int) {
        let (store, directory) = try configured()
        let clock = CpFixtureClock()
        let transport = CpRuntimeTransport()
        // Each reading of the clock moves it, as real time does between a reply and the next read.
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport,
                                     now: { clock.advance(0.001); return clock.now })
        _ = try await runtime.refresh(runAuto: false)
        transport.mutationBody = reply
        transport.onMutation = { [weak transport] in transport?.status = after }
        let before = transport.statusReads
        let shown = try await runtime.perform(origin: XCTUnwrap(store.snapshot(now: clock.now).renderedOrigin), action: .join)
        return (shown, try store.snapshot(now: clock.now), transport, transport.statusReads - before)
    }

    func testABlockPageJoinThatLandedReadsInLine() async throws {
        let (shown, stored, transport, reads) = try await join(reply: Self.blockPage, after: CpRuntimeTransport.waiting)
        XCTAssertEqual(transport.mutations, 1)
        XCTAssertEqual(reads, 2, "the preflight and one settling read")
        XCTAssertNil(stored.operation)
        XCTAssertNil(stored.ownershipFeedback)
        XCTAssertNotEqual(shown.actionLabel, "Join")
        XCTAssertEqual(stored.lastAction?.outcome, "No response", "Diagnostics keeps what the reply said")
    }

    func testABlockPageJoinThatDidNotLandSaysNoResponseNeverJoined() async throws {
        let (shown, stored, transport, reads) = try await join(reply: Self.blockPage, after: CpRuntimeTransport.empty)
        XCTAssertEqual(transport.mutations, 1, "never sent again")
        XCTAssertEqual(reads, 2)
        XCTAssertNil(stored.operation)
        XCTAssertEqual(stored.ownershipFeedback, .noResponse)
        XCTAssertEqual(shown.statusDescription, CpFeedback.noResponse.message)
    }

    // MARK: QA-41: the phone's own command leaves within 15 s of its tap, or never (F-61)

    /// `slow`: how long the reads before the command take.
    private func act(slow: TimeInterval, from status: String = CpRuntimeTransport.empty, fail: Bool = false,
                     _ tap: (CpOwnedRuntime, CpRenderedOrigin) async throws -> CpSnapshot)
        async throws -> (CpSnapshot, CpStoreSnapshot, CpRuntimeTransport, CpOwnedRuntime) {
        let (store, directory) = try configured()
        let clock = CpFixtureClock()
        let transport = CpRuntimeTransport()
        transport.status = status
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport,
                                     now: { clock.advance(0.001); return clock.now })
        _ = try await runtime.refresh(runAuto: false)
        transport.failMutation = fail
        transport.onNextStatus = { clock.advance(slow) }
        let shown = try await tap(runtime, XCTUnwrap(store.snapshot(now: clock.now).renderedOrigin))
        return (shown, try store.snapshot(now: clock.now), transport, runtime)
    }

    func testPastItsDeadlineAPhoneCommandIsNeverSentAndSaysSo() async throws {
        let (shown, stored, transport, runtime) = try await act(slow: 16) { try await $0.perform(origin: $1, action: .join) }
        XCTAssertEqual(transport.mutations, 0)
        XCTAssertNil(stored.operation)
        XCTAssertEqual(shown.statusDescription, "Join wasn't sent")
        XCTAssertEqual(shown.sub, "Join\nwasn't sent", "named on the pre-join card too")
        XCTAssertEqual(stored.lastAction?.requestSent, false)
        // The widget's own read after the tap still says so, and sends nothing.
        let redrawn = try await runtime.refresh()
        XCTAssertEqual(redrawn.statusDescription, "Join wasn't sent")
        XCTAssertEqual(transport.mutations, 0)
    }

    func testWithinItsDeadlineAPhoneCommandIsSentOnce() async throws {
        let (_, _, transport, _) = try await act(slow: 14) { try await $0.perform(origin: $1, action: .join) }
        XCTAssertEqual(transport.mutations, 1)
    }

    func testAnUnansweredReadPastTheDeadlineIsNotSentNeverDetailsChanged() async throws {
        let (store, directory) = try configured()
        let clock = CpFixtureClock()
        let transport = CpRuntimeTransport()
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport,
                                     now: { clock.advance(0.001); return clock.now })
        _ = try await runtime.refresh(runAuto: false)
        transport.onNextStatus = { [weak transport] in clock.advance(15.5); transport?.status = "{}" }
        let shown = try await runtime.perform(origin: XCTUnwrap(store.snapshot(now: clock.now).renderedOrigin), action: .join)
        XCTAssertEqual(transport.mutations, 0)
        XCTAssertEqual(shown.statusDescription, "Join wasn't sent")
    }

    func testALateAcceptNamesItsActionOnTheRunCard() async throws {
        let (shown, _, transport, _) = try await act(slow: 16, from: CpRuntimeTransport.offer) {
            try await $0.perform(origin: $1, action: .accept)
        }
        XCTAssertEqual(transport.mutations, 0)
        // The run card draws `statusLine`, never `sub`.
        XCTAssertEqual(shown.statusLine, "Accept wasn't sent")
    }

    func testOnceItMayHaveLeftALateAnswerIsUnknownNeverNotSent() async throws {
        let (shown, _, transport, _) = try await act(slow: 14, from: CpRuntimeTransport.waiting, fail: true) {
            try await $0.perform(origin: $1, action: .leave)
        }
        XCTAssertEqual(transport.mutations, 1, "never sent again")
        XCTAssertEqual(shown.statusLine, CpFeedback.noResponse.message)
    }

    func testTheDeadlineRunsFromTheTapNotFromWhenTheCommandStarts() async throws {
        let tap = CpStoreFixture.now.addingTimeInterval(-10)
        let (shown, _, transport, _) = try await act(slow: 6) {
            try await $0.perform(origin: $1, action: .join, deadline: CpSendDeadline(tap: tap))
        }
        XCTAssertEqual(transport.mutations, 0)
        XCTAssertEqual(shown.statusDescription, "Join wasn't sent")
    }

    func testAProcessStoppedBeforeItCouldSendReadsAsNotSent() throws {
        let (store, _) = try configured()
        let now = CpStoreFixture.now
        let owner = try XCTUnwrap(store.beginRead(expected: store.snapshot(now: now).context, now: now))
        _ = try store.commitObservation(owner: owner, observation: cpOwnedObservation(statusJson: CpRuntimeTransport.empty),
                                        observedAt: now, now: now)
        guard case .claimed = try store.claim(origin: XCTUnwrap(store.snapshot(now: now).renderedOrigin), action: .join, now: now)
        else { return XCTFail("not claimed") }
        let later = now.addingTimeInterval(121)
        _ = try store.beginRead(expected: store.snapshot(now: later).context, now: later)
        XCTAssertEqual(try store.snapshot(now: later).displaySnapshot(now: later).statusDescription, "Join wasn't sent")
    }

    func testEveryPhoneActionHasItsOwnNotSentLine() {
        let lines = CpOwnedAction.allCases.filter { $0 != .legacy }.map { cpNotSentLine($0.rawValue) }
        XCTAssertEqual(lines, ["Join", "Accept", "Snooze", "Rejoin", "Leave", "Stop", "Keep charging", "Done charging", "Auto"]
            .map { "\($0) wasn't sent" })
    }

    // MARK: Join + Auto on the phone, the join's reply unknown

    private func joinAuto(reply: String, after: String) async throws -> (CpSnapshot, CpStoreSnapshot, CpRuntimeTransport, CpOwnedRuntime) {
        let (store, directory) = try configured()
        let clock = CpFixtureClock()
        let transport = CpRuntimeTransport()
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport,
                                     now: { clock.advance(0.001); return clock.now })
        _ = try await runtime.refresh(runAuto: false)
        transport.mutationBody = reply
        transport.onMutation = { [weak transport] in transport?.status = after }
        let result = try await runtime.setAuto(origin: XCTUnwrap(store.snapshot(now: clock.now).renderedOrigin), desired: .join)
        XCTAssertEqual(result.activatedMode != nil, reply.isEmpty)
        return (result.snapshot, try store.snapshot(now: clock.now), transport, runtime)
    }

    func testAnUnknownJoinThatLandedSaysAutoDidNotStart() async throws {
        let (shown, stored, transport, runtime) = try await joinAuto(reply: Self.blockPage, after: CpRuntimeTransport.waiting)
        XCTAssertEqual(transport.mutations, 1)
        XCTAssertFalse(stored.run.armed, "Auto never starts by itself")
        XCTAssertFalse(shown.autoOn)
        XCTAssertEqual(shown.autoControl, .resume)
        XCTAssertEqual(shown.bigAnswer, "#3", "in line")
        XCTAssertEqual(shown.statusLine, "Joined · Auto didn't start")
        XCTAssertEqual(shown.statusLineShort, "Auto didn't start")
        var later = shown
        later.statusLine = "Not confirmed"
        XCTAssertNil(later.statusLineShort, "a new line never keeps the last one's short form")
        // The widget's own read after the tap still says it, and starts nothing.
        let redrawn = try await runtime.refresh()
        XCTAssertEqual(redrawn.statusLine, "Joined · Auto didn't start")
        XCTAssertFalse(redrawn.autoOn)
        XCTAssertEqual(transport.mutations, 1)
    }

    func testAnUnknownJoinThatDidNotLandNeverSaysJoined() async throws {
        let (shown, stored, _, _) = try await joinAuto(reply: Self.blockPage, after: CpRuntimeTransport.empty)
        XCTAssertFalse(stored.run.armed)
        XCTAssertEqual(shown.statusDescription, CpFeedback.noResponse.message)
    }

    func testAConfirmedJoinWithAutoStartsAutoWithNoLine() async throws {
        let (shown, stored, _, _) = try await joinAuto(reply: "", after: CpRuntimeTransport.waiting)
        XCTAssertTrue(stored.run.armed)
        XCTAssertNil(shown.statusLine)
    }

    func testChargePointsRealEmptyReplyConfirms() async throws {
        let (_, stored, transport, _) = try await join(reply: "", after: CpRuntimeTransport.waiting)
        XCTAssertEqual(transport.mutations, 1)
        XCTAssertNil(stored.operation)
        XCTAssertNil(stored.ownershipFeedback)
        XCTAssertNotEqual(stored.lastAction?.outcome, "No response")
    }

    func testIdleAutoRefreshDoesNotJoinWithoutExplicitUserJoin() async throws {
        let (store, directory) = try configured(armed: true)
        let transport = CpRuntimeTransport()
        let instant = CpStoreFixture.now
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { instant })
        _ = try await runtime.refresh()
        XCTAssertEqual(transport.mutations, 0)
        XCTAssertTrue(try store.snapshot(now: instant).run.armed)
    }

    // MARK: "Check ChargePoint now" (the Shortcuts trigger) does only what Auto would

    /// The intent runs `refresh(runAuto: true)` on a locked phone. With Auto off it only reads,
    /// even with an offer waiting: no Accept, no Snooze, and Auto stays off.
    func testCheckNowWithAutoOffNeverAnswersAnOffer() async throws {
        let (store, directory) = try configured(armed: false)
        let transport = CpRuntimeTransport()
        transport.status = CpRuntimeTransport.offer
        transport.allowance = 1
        let instant = CpStoreFixture.now
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { instant })
        _ = try await runtime.refresh(runAuto: true)
        XCTAssertEqual(transport.mutations, 0)
        XCTAssertFalse(try store.snapshot(now: instant).run.armed)
    }

    /// With Auto on it takes at most the one step Auto takes at any refresh.
    func testCheckNowWithAutoOnTakesAtMostAutosOneStep() async throws {
        let (store, directory) = try configured(armed: true)
        let transport = CpRuntimeTransport()
        transport.status = CpRuntimeTransport.offer
        transport.allowance = 1
        let instant = CpStoreFixture.now
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { instant })
        _ = try await runtime.refresh(runAuto: true)
        XCTAssertLessThanOrEqual(transport.mutations, 1, "one Auto step per check, as at any refresh")
    }

    func testResumeRequiresQueuedObservationAndPreservesSpentSnoozeHistory() async throws {
        let (store, directory) = try configured()
        let transport = CpRuntimeTransport()
        transport.status = CpRuntimeTransport.waiting
        let instant = CpStoreFixture.now
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { instant })
        _ = try await runtime.refresh(runAuto: false)
        let origin = try XCTUnwrap(store.snapshot(now: instant).renderedOrigin)
        let resumed = try await runtime.setAuto(origin: origin, desired: .resume)
        XCTAssertTrue(try store.snapshot(now: instant).run.armed)
        XCTAssertEqual(transport.mutations, 0)
        XCTAssertEqual(resumed.activatedMode, try store.snapshot(now: instant).context)
    }

    func testMalformedSuccessfulMutationBodyRetainsAdmittedUncertainty() async throws {
        let (store, directory) = try configured()
        let clock = CpFixtureClock()
        let transport = CpRuntimeTransport()
        transport.status = CpRuntimeTransport.offer
        transport.mutationBody = "{\"response\":{}}"
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { clock.now })
        _ = try await runtime.refresh(runAuto: false)
        let origin = try XCTUnwrap(store.snapshot(now: clock.now).renderedOrigin)
        _ = try await runtime.perform(origin: origin, action: .accept)
        XCTAssertEqual(transport.mutations, 1)
        XCTAssertEqual(try store.snapshot(now: clock.now).operation?.stage, .uncertain)
        XCTAssertEqual(try store.snapshot(now: clock.now).ownershipFeedback, .noResponse)
    }

    func testExplicitNegativeMutationAcknowledgementIsRefusedRatherThanUncertain() async throws {
        let (store, directory) = try configured()
        let clock = CpFixtureClock()
        let transport = CpRuntimeTransport()
        transport.status = CpRuntimeTransport.offer
        transport.mutationBody = "{\"result\":false}"
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { clock.now })
        _ = try await runtime.refresh(runAuto: false)
        _ = try await runtime.perform(origin: XCTUnwrap(store.snapshot(now: clock.now).renderedOrigin), action: .accept)
        XCTAssertNil(try store.snapshot(now: clock.now).operation)
        XCTAssertEqual(try store.snapshot(now: clock.now).ownershipFeedback, .unavailable)
    }

    func testMalformedNestedMutationAcknowledgementRetainsUncertainty() async throws {
        for response in [
            "{\"result\":true,\"response\":{\"success\":2}}",
            "{\"result\":true,\"response\":{\"success\":\"false\"}}",
            "{\"result\":true,\"response\":{\"error\":\"refused\",\"success\":true}}",
            "{\"result\":true,\"response\":false}"
        ] {
            let (store, directory) = try configured()
            let clock = CpFixtureClock()
            let transport = CpRuntimeTransport()
            transport.status = CpRuntimeTransport.offer
            transport.mutationBody = response
            let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { clock.now })
            _ = try await runtime.refresh(runAuto: false)
            _ = try await runtime.perform(origin: XCTUnwrap(store.snapshot(now: clock.now).renderedOrigin), action: .accept)
            XCTAssertEqual(transport.mutations, 1)
            XCTAssertEqual(try store.snapshot(now: clock.now).operation?.stage, .uncertain)
            XCTAssertEqual(try store.snapshot(now: clock.now).ownershipFeedback, .noResponse)
        }
    }

    /// The catch path after an admitted mutation: a 401 or 403 answer to the mutation itself is a
    /// refusal (nothing happened at ChargePoint), and any other non-2xx stays uncertain.
    func testAdmittedAcceptAnswered403IsRefusedNotUncertain() async throws {
        let (store, directory) = try configured()
        let clock = CpFixtureClock()
        let transport = CpRuntimeTransport()
        transport.status = CpRuntimeTransport.offer
        transport.mutationStatus = 403
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { clock.now })
        _ = try await runtime.refresh(runAuto: false)
        _ = try await runtime.perform(origin: XCTUnwrap(store.snapshot(now: clock.now).renderedOrigin), action: .accept)
        let current = try store.snapshot(now: clock.now)
        XCTAssertEqual(transport.mutations, 1)
        XCTAssertNil(current.operation, "A refusal clears the operation; it is not parked as uncertain")
        XCTAssertEqual(current.ownershipFeedback, .unavailable)
        XCTAssertEqual(current.lastAction?.outcome, cpActionOutcomeText(.refused(CP_REFUSED), action: .accept))
        XCTAssertEqual(current.lastAction?.status, 403)
        XCTAssertEqual(current.lastAction?.requestSent, true)
    }

    func testAdmittedJoinAnswered401IsRefusedNotUncertain() async throws {
        let (store, directory) = try configured()
        let clock = CpFixtureClock()
        let transport = CpRuntimeTransport()
        transport.status = CpRuntimeTransport.empty
        transport.mutationStatus = 401
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { clock.now })
        _ = try await runtime.refresh(runAuto: false)
        _ = try await runtime.perform(origin: XCTUnwrap(store.snapshot(now: clock.now).renderedOrigin), action: .join)
        let current = try store.snapshot(now: clock.now)
        XCTAssertEqual(transport.mutations, 1)
        XCTAssertNil(current.operation, "Join's 401 means nothing was joined")
        XCTAssertEqual(current.ownershipFeedback, .unavailable)
        XCTAssertEqual(current.lastAction?.outcome,
                       cpActionOutcomeText(.refused("ChargePoint replied 401"), action: .join))
        XCTAssertEqual(current.lastAction?.status, 401)
    }

    func testAdmittedMutationAnsweredWithOtherFailureStatusStaysUncertain() async throws {
        let (store, directory) = try configured()
        let clock = CpFixtureClock()
        let transport = CpRuntimeTransport()
        transport.status = CpRuntimeTransport.offer
        transport.mutationStatus = 500
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { clock.now })
        _ = try await runtime.refresh(runAuto: false)
        _ = try await runtime.perform(origin: XCTUnwrap(store.snapshot(now: clock.now).renderedOrigin), action: .accept)
        XCTAssertEqual(transport.mutations, 1)
        XCTAssertEqual(try store.snapshot(now: clock.now).operation?.stage, .uncertain)
        XCTAssertEqual(try store.snapshot(now: clock.now).ownershipFeedback, .noResponse)
    }

    func testErrorBearingStopReceiptCannotEstablishACommandResult() async throws {
        let (store, directory) = try configured()
        let clock = CpFixtureClock()
        let transport = CpRuntimeTransport()
        transport.status = "{\"user_status\":{\"charging\":{\"state\":\"CHARGING\",\"sessionId\":42}}}"
        transport.mutationBody = "{\"error_message\":\"refused\",\"ackId\":44}"
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { clock.now })
        _ = try await runtime.refresh(runAuto: false)
        _ = try await runtime.perform(origin: XCTUnwrap(store.snapshot(now: clock.now).renderedOrigin), action: .stop)
        XCTAssertEqual(transport.mutations, 1)
        XCTAssertEqual(try store.snapshot(now: clock.now).operation?.stage, .uncertain)
        XCTAssertNil(try store.snapshot(now: clock.now).operation?.acknowledgementID)
    }

    func testAutomaticUncertainAndRefusedAcceptNeverRepeatSameTargetAfterReconciliation() async throws {
        for malformed in [false, true] {
            let (store, directory) = try configured(armed: true)
            let clock = CpFixtureClock()
            let transport = CpRuntimeTransport()
            transport.status = CpRuntimeTransport.offer
            transport.mutationBody = malformed ? "{}" : "{\"result\":false}"
            let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { clock.now })
            _ = try await runtime.refresh()
            clock.advance(1)
            _ = try await runtime.refresh()
            XCTAssertEqual(transport.mutations, 1, "A fresh read must not authorize Auto to retry its failed target")
            let current = try store.snapshot(now: clock.now)
            XCTAssertTrue(current.run.armed)
            XCTAssertEqual(current.run.failedState, "ACCEPT_PENDING")
            XCTAssertNil(current.operation)
        }
    }

    func testAutomaticHeldSnoozeSpendsOneAllowanceAndNeverSnoozesAgain() async throws {
        let (store, directory) = try configured(armed: true)
        let clock = CpFixtureClock()
        let transport = CpRuntimeTransport()
        transport.status = CpRuntimeTransport.offer.replacingOccurrences(of: "ACCEPT_PENDING", with: "PENDING_PLUG_IN")
        transport.allowance = 1
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { clock.now })
        _ = try await runtime.refresh()
        clock.advance(1)
        _ = try await runtime.refresh()
        XCTAssertEqual(transport.mutations, 1)
        XCTAssertTrue(try store.snapshot(now: clock.now).run.snoozeUsed)
        XCTAssertTrue(try store.snapshot(now: clock.now).run.armed)
    }

    /// QA-104: an unknown count is not 0, so Auto's snooze of the hold is admitted and sent once
    /// (until 0.3.41 the admission refused it and nothing was sent).
    func testAutomaticHeldUnknownAllowanceSendsOneSnooze() async throws {
        let (store, directory) = try configured(armed: true)
        let clock = CpFixtureClock()
        let transport = CpRuntimeTransport()
        transport.status = CpRuntimeTransport.offer.replacingOccurrences(of: "ACCEPT_PENDING", with: "PENDING_PLUG_IN")
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { clock.now })
        _ = try await runtime.refresh()
        clock.advance(1)
        _ = try await runtime.refresh()
        XCTAssertEqual(transport.mutations, 1)
        XCTAssertTrue(try store.snapshot(now: clock.now).run.snoozeUsed)
    }

    /// An explicit 0 for the hold is never sent.
    func testAutomaticHeldZeroAllowanceDoesNotSendSnooze() async throws {
        let (store, directory) = try configured(armed: true)
        let clock = CpFixtureClock()
        let transport = CpRuntimeTransport()
        transport.status = CpRuntimeTransport.offer.replacingOccurrences(of: "ACCEPT_PENDING", with: "PENDING_PLUG_IN")
        transport.allowance = 0
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { clock.now })
        _ = try await runtime.refresh()
        XCTAssertEqual(transport.mutations, 0)
        XCTAssertFalse(try store.snapshot(now: clock.now).run.snoozeUsed)
    }

    func testStopAcknowledgement403CannotRefuseAlreadyAdmittedStop() async throws {
        let (store, directory) = try configured()
        let clock = CpFixtureClock()
        let transport = CpRuntimeTransport()
        transport.status = "{\"user_status\":{\"charging\":{\"state\":\"CHARGING\",\"sessionId\":42}}}"
        transport.mutationBody = "{\"ackId\":44}"
        transport.acknowledgementStatus = 403
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { clock.now })
        _ = try await runtime.refresh(runAuto: false)
        _ = try await runtime.perform(origin: XCTUnwrap(store.snapshot(now: clock.now).renderedOrigin), action: .stop)
        XCTAssertEqual(transport.mutations, 1)
        XCTAssertEqual(try store.snapshot(now: clock.now).operation?.stage, .uncertain)
    }

    func testRetiredAutoIntentCannotPublishActivationForExistingArmedReplacement() async throws {
        let (store, directory) = try configured(armed: true)
        let clock = CpFixtureClock()
        let transport = CpRuntimeTransport()
        let runtime = CpOwnedRuntime(store: store, directory: directory, transport: transport, now: { clock.now })
        _ = try await runtime.refresh(runAuto: false)
        let old = try XCTUnwrap(store.snapshot(now: clock.now).renderedOrigin)
        _ = try store.edit(expected: CpSettingsOrigin(context: old.context), edit: .signOut, now: clock.now)
        let attempt = try XCTUnwrap(store.beginSignIn(expected: store.snapshot(now: clock.now).settingsOrigin, now: clock.now))
        _ = try store.replaceSession(owner: attempt, candidate: CpStoreFixture.session, now: clock.now)
        _ = try store.edit(expected: store.snapshot(now: clock.now).settingsOrigin, edit: .location(CpStoreFixture.location), now: clock.now)
        let result = try await runtime.setAuto(origin: old, desired: .join)
        XCTAssertNil(result.activatedMode)
        XCTAssertEqual(transport.mutations, 0)
    }
}

private final class CpFixtureClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = CpStoreFixture.now
    var now: Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value = value.addingTimeInterval(seconds) } }
}

private final class CpRuntimeTransport: CpOwnedTransport, @unchecked Sendable {
    static let empty = "{\"user_status\":{\"waitlist\":{\"state\":{\"state\":\"NOT_QUEUED\"},\"stations\":[]}}}"
    static let waiting = "{\"user_status\":{\"waitlist\":{\"state\":{\"state\":\"WAITING\"},\"stations\":[{\"deviceId\":1},{\"deviceId\":2}]}}}"
    static let offer = "{\"user_status\":{\"waitlist\":{\"state\":{\"state\":\"ACCEPT_PENDING\",\"token\":\"offer\",\"deviceId\":1,\"portNo\":1,\"startTimeUTC\":999,\"duration\":61},\"stations\":[{\"deviceId\":1},{\"deviceId\":2}]}}}"
    private let lock = NSLock()
    private var raw = empty
    private var failing = false
    private var count = 0
    private var reply = "{\"result\":true,\"response\":{\"success\":true}}"
    private var left: Int?
    private var ackStatus = 200
    private var replyStatus = 200
    private var reads = 0
    /// Set before the command, from the test's own task only.
    nonisolated(unsafe) var onMutation: @Sendable () -> Void = {}
    /// Runs once, when the next status read is asked: what a slow read changes.
    nonisolated(unsafe) var onNextStatus: (@Sendable () -> Void)?
    var statusReads: Int { lock.withLock { reads } }
    var status: String { get { lock.withLock { raw } } set { lock.withLock { raw = newValue } } }
    var failMutation: Bool { get { lock.withLock { failing } } set { lock.withLock { failing = newValue } } }
    var mutations: Int { lock.withLock { count } }
    var mutationBody: String { get { lock.withLock { reply } } set { lock.withLock { reply = newValue } } }
    var allowance: Int? { get { lock.withLock { left } } set { lock.withLock { left = newValue } } }
    var acknowledgementStatus: Int { get { lock.withLock { ackStatus } } set { lock.withLock { ackStatus = newValue } } }
    var mutationStatus: Int { get { lock.withLock { replyStatus } } set { lock.withLock { replyStatus = newValue } } }
    func prepare(_ request: URLRequest) throws -> any CpPreparedRequest {
        let path = request.url!.path
        let mutates = path.hasSuffix("/join") || path.contains("V2") || path.hasSuffix("/leave") || path.hasSuffix("/stopSession")
        let body: String
        if mutates { body = mutationBody }
        else if path.contains("/get_notification_detail/") {
            body = allowance.map { "{\"response\":{\"remainingSnoozeCount\":\($0)}}" } ?? "{}"
        }
        else if path.hasSuffix("/sessions/42") { body = "{\"charging_status\":{\"session_id\":42,\"stop_charge_supported\":true}}" }
        else if path.hasSuffix("/inlinestatus") { body = "{\"positionInline\":3}" }
        else {
            let object = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            if object?["user_status"] != nil {
                lock.withLock { reads += 1 }
                let slow = onNextStatus; onNextStatus = nil; slow?()
            }
            body = object?["user_status"] != nil ? status : "{}"
        }
        return CpRuntimePrepared(url: request.url!, body: body, fail: mutates && failMutation,
            status: path.hasSuffix("/ack") ? acknowledgementStatus : mutates ? mutationStatus : 200) { [self] in
            if mutates { lock.withLock { count += 1 }; onMutation() }
        }
    }
}

private struct CpRuntimePrepared: CpPreparedRequest {
    let url: URL
    let body: String
    let fail: Bool
    var status = 200
    let onStart: @Sendable () -> Void
    func start() { onStart() }
    func cancel() {}
    func response() async throws -> (Data, HTTPURLResponse) {
        if fail { throw URLError(.networkConnectionLost) }
        return (Data(body.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
    }
}
