import Foundation
import HearthCore
import Testing
@testable import BrainCore

/// A hold that ends before its deadline (live 2026-12-10 05:00:46 PT, brain 0.2.15): the owner was
/// held at one charger, and ChargePoint replaced the hold with a new offer at another before the
/// plug-in deadline. The brain logged only "Run waitlist: ACCEPT_PENDING". It now says, once, that
/// the hold ended and what came after it. Android (`cpTrackPhase`) posts no notification for a
/// hold that ends before its deadline while you stay in line, so neither does the brain.
@Suite struct BrainHoldEndTests {
    static let heldCharger = "MG-29 P3"
    static let otherDevice: Int64 = 13_104_611
    static let otherCharger = "MG-7 P2"

    private func endedLines(_ h: RuntimeHarness) -> [String] {
        h.logs.lines.filter { $0.contains("ended before its deadline") }
    }

    /// Held, then a new offer at another charger before the hold's deadline: logged once, while
    /// ChargePoint keeps showing the offer and Auto accepts it.
    @Test func holdReplacedByAnOfferBeforeItsDeadlineIsLoggedOnce() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 600)))
        await h.runFor(120)
        #expect(endedLines(h).isEmpty, "the hold is still on")

        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.offer(now: h.clock.now(), secondsLeft: 600,
                                                                             deviceId: Self.otherDevice)))
        await h.runFor(180)

        let lines = endedLines(h)
        #expect(lines.count == 1, "once: \(lines)")
        #expect(lines.first?.contains("Hold at \(Self.heldCharger) ended before its deadline; "
            + "ChargePoint offered \(Self.otherCharger)") == true, "\(lines)")
        #expect(h.stub.count(.snooze) == 0, "Auto never snoozed the replaced hold")
        #expect(h.stub.count(.accept) == 1, "Auto takes the new offer as before")
        let alert = await h.runtime.snapshot().alert ?? ""
        #expect(!alert.contains("ended before"), "Android alerts nothing for it: \(alert)")
    }

    /// A hold that ends at plug-in (charging starts), even through one reading with no waitlist
    /// in between, is the normal end: nothing is said.
    @Test func holdEndingAtPlugInIsNotReported() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 600)))
        await h.runFor(120)

        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.charging))
        await h.runFor(300)

        #expect(endedLines(h).isEmpty, "\(endedLines(h))")
    }

    /// A hold that ends before its deadline back in line, or out of line (two readings agree, as
    /// Android confirms before it ends a run), is said once too.
    @Test func holdEndingEarlyWithoutAnOfferIsLoggedOnce() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 600)))
        await h.runFor(120)
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        await h.runFor(180)
        var lines = endedLines(h)
        #expect(lines.count == 1, "\(lines)")
        #expect(lines.first?.contains("Hold at \(Self.heldCharger) ended before its deadline; "
            + "you're back in line (WAITING)") == true, "\(lines)")

        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 600,
                                                                            deviceId: Self.otherDevice)))
        await h.runFor(120)
        h.stub.script(.userStatus, [.http(200, body: StubBodies.idle)])
        await h.runFor(60)
        #expect(endedLines(h).count == 1, "one reading out of line, then the hold again, is not proof")
        h.stub.setDefault(.userStatus, .http(200, body: StubBodies.idle))
        await h.runFor(900)
        lines = endedLines(h)
        #expect(lines.count == 2, "\(lines)")
        #expect(lines.last?.contains("Hold at \(Self.otherCharger) ended before its deadline; "
            + "ChargePoint no longer has you in line") == true, "\(lines)")
    }

    /// The brain's own snooze ends the hold early on purpose: nothing is said.
    @Test func holdTheBrainSnoozedIsNotReported() async throws {
        let h = try await RuntimeHarness.auto()
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 600)))
        await h.runFor(530)
        #expect(h.stub.count(.snooze) == 1)
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        await h.runFor(120)

        #expect(endedLines(h).isEmpty, "\(endedLines(h))")
    }

    /// A hold that ran out at its deadline is not one that ended before it.
    @Test func holdThatRanOutAtItsDeadlineIsNotThisReport() async throws {
        let h = try await RuntimeHarness.auto(auto: false)
        defer { h.cleanup() }
        h.stub.setDefault(.userStatus, .http(200, body: StubAutoBodies.held(now: h.clock.now(), secondsLeft: 300)))
        await h.runFor(330)
        h.stub.setDefault(.userStatus, .http(200, body: StubActionBodies.waiting))
        await h.runFor(120)

        #expect(endedLines(h).isEmpty, "\(endedLines(h))")
    }
}
