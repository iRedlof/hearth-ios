import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// Snoozed, the details sheet and the Live Activity said "Snoozes left: Unknown": ChargePoint's
/// snooze count comes only with an offer's or a hold's detail (`BrainPhone.allowancePhases`), so a
/// `PASS` reading has none. The run knows its one pass is spent (`cpTrackPhase`), and the phone
/// view says 0 then, as Android's card does (`cpCardSnoozes`).
@Suite struct BrainSnoozedCountTests {
    @Test func afterAutoSnoozesTheHoldThePhoneViewSaysNoSnoozesLeft() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        h.stub.setDefault(.snoozeDetail, .http(200, body: StubActionBodies.snoozeDetail(left: 1)))
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600)))
        await h.runFor(40)
        #expect(h.stub.count(.accept) == 1)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 600)))
        await h.runFor(540)
        #expect(h.stub.count(.snooze) == 1, "Auto snoozed the hold")

        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.snoozed(now: h.clock.now(), secondsLeft: 1800)))
        await h.runFor(120)

        let view = try #require(await h.runtime.phoneView(at: h.clock.now()))
        guard case .inLine(_, "PASS", _, _, _) = view.state.waitlist else {
            Issue.record("not snoozed: \(view.state.waitlist)")
            return
        }
        #expect(await h.runtime.runRecord?.run.snoozeUsed == true)
        #expect(view.state.snoozesLeft == 0, "the pass is spent: 0, not unknown")
        let content = try #require(cpLiveContent(view.state, checkedAt: view.observedAt))
        #expect(content.snoozesLeft == 0)
        #expect(content.snoozedIslandLine == "0 snoozes left · Place kept")
    }

    @Test func aSnoozeWithNoRunStaysUnknown() async throws {
        let h = try await RuntimeHarness.auto(run: false)
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.snoozed(now: h.clock.now(), secondsLeft: 1800)))
        await h.runFor(120)
        let view = try #require(await h.runtime.phoneView(at: h.clock.now()))
        #expect(await h.runtime.runRecord == nil)
        #expect(view.state.snoozesLeft == nil, "with no run the brain does not know the pass was spent")
    }
}
