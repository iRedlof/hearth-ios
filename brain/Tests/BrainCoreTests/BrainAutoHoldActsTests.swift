import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// F-83a N1: Auto's ACTING behaviour is 0.3.34's, whatever the lease publishes. A DataDome hold
/// that starts mid-step (here the reading's own snooze-detail read trips it, after the map read
/// answered) must not stop Auto's accept or snooze: the gate lets an act through in a hold, and
/// 0.3.34 sends it. Only the published owner stops (no lease in a hold). On the REAL gate.
@Suite(.serialized) struct BrainAutoHoldActsTests {
    static let token = StubActionBodies.encodedToken

    /// The snooze detail answers DataDome's 403 once `trip` is set, then ChargePoint's count.
    final class Detail: @unchecked Sendable {
        private let lock = NSLock()
        private var armed = false
        private var tripped = false
        func arm() { lock.withLock { armed = true } }
        func install(on stub: StubChargePoint) {
            stub.respond(.snoozeDetail) { [self] _ in
                let block = lock.withLock { () -> Bool in
                    guard armed, !tripped else { return false }
                    tripped = true
                    return true
                }
                return block ? .http(403, body: StubBodies.dataDomeBlock)
                    : .http(200, body: StubActionBodies.chargePointDetail(left: 1))
            }
        }
    }

    /// A run with Auto on through a real production gate; the manual clock moves whenever the
    /// gate waits on it (its pacing).
    static func gated(_ acceptMode: CpAcceptMode, detail: Detail) async throws
        -> (RuntimeHarness, ChargePointGate, Task<Void, Never>) {
        let clock = ManualClock(t0)
        let gate = ChargePointGate(policy: .forRole(.production), book: GateBook(), clock: clock)
        let driver = Task {
            while !Task.isCancelled {
                if clock.sleeperCount > 0 { clock.advance(1) }
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
        }
        let stub = StubChargePoint()
        detail.install(on: stub)
        let h = try await RuntimeHarness.auto(acceptMode: acceptMode, stub: stub,
                                              transport: gate.transport(stub.transport, account: harnessAccount),
                                              clock: clock, admission: gate)
        return (h, gate, driver)
    }

    @Test func aHoldStartingMidStepStillSendsAutosAccept() async throws {
        let detail = Detail()
        let (h, gate, driver) = try await Self.gated(.rightAway, detail: detail)
        defer { driver.cancel(); h.cleanup() }
        await h.runFor(31)
        detail.arm()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600,
                                                                             token: Self.token)))
        await h.runFor(40)
        let held = await gate.ipHold != nil
        #expect(held, "the reading's snooze-detail read tripped the hold")
        let accepts = h.stub.count(.accept)
        #expect(accepts == 1, "Auto still accepts, as 0.3.34 does")
        let owner = await h.runtime.summaryParts().status.autoOwner
        #expect(!owner, "but no owner is published in the hold")
    }

    @Test func aHoldStartingMidStepStillSendsAutosSnooze() async throws {
        let detail = Detail()
        let (h, gate, driver) = try await Self.gated(.rightAway, detail: detail)
        defer { driver.cancel(); h.cleanup() }
        await h.runFor(31)
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600,
                                                                             token: Self.token)))
        await h.runFor(40)
        #expect(h.stub.count(.accept) == 1, "Auto accepted the offer")
        // Held, already inside the 2-minute lead: the hold's count read trips DataDome mid-step.
        detail.arm()
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 100,
                                                                            token: Self.token)))
        await h.runFor(40)
        let held = await gate.ipHold != nil
        #expect(held, "the hold's snooze-detail read tripped the hold")
        let snoozes = h.stub.count(.snooze)
        #expect(snoozes == 1, "Auto still snoozes, as 0.3.34 does: the place is kept")
        let owner = await h.runtime.summaryParts().status.autoOwner
        #expect(!owner, "but no owner is published in the hold")
    }
}
