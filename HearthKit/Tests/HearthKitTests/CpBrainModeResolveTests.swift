import Foundation
import Testing
@testable import HearthKit

/// QA-09: after an install or a new Home Assistant sign-in, the widget read with no brain-mode
/// verdict for the account in force. Only the app probed, so the widget fell to the phone's own
/// path and showed "Unavailable · Shared storage unavailable" until Hearth was opened. Now any
/// process with no verdict asks Home Assistant once, and only then.
@Suite struct CpBrainModeResolveTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private static func verdict(_ mode: CpBrainMode) -> CpBrainVerdict {
        CpBrainVerdict(scope: "scope-new", mode: mode, checkedAt: now)
    }

    private final class Probes: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var made: Int { lock.withLock { count } }
        func note() { lock.withLock { count += 1 } }
    }

    @Test func noVerdictYetIsProbedOnceAndItsAnswerDecides() async {
        let probes = Probes()
        let runs = await CpBrainModeResolve.runsChargePoint(cached: nil, canProbe: true) {
            probes.note()
            return Self.verdict(.on)
        }
        #expect(runs, "the widget reads Hearth Brain, never the phone's own path")
        #expect(probes.made == 1)
    }

    @Test(arguments: [CpBrainMode.on, .unreachable, .notAllowed, .off])
    func aCachedVerdictDecidesWithoutAProbe(mode: CpBrainMode) async {
        let probes = Probes()
        let runs = await CpBrainModeResolve.runsChargePoint(cached: Self.verdict(mode), canProbe: true) {
            probes.note()
            return nil
        }
        #expect(runs == (mode != .off))
        #expect(probes.made == 0, "a kept verdict costs no request")
    }

    @Test func aProbeWithNoAnswerLeavesThePhonesPath() async {
        #expect(await CpBrainModeResolve.runsChargePoint(cached: nil, canProbe: true) { nil } == false)
        #expect(await CpBrainModeResolve.runsChargePoint(cached: nil, canProbe: true) { Self.verdict(.off) } == false)
    }

    /// No Home Assistant, or a made-up one (the DEBUG harnesses): nothing is asked.
    @Test func withoutAHomeAssistantToAskNothingIsProbed() async {
        let probes = Probes()
        let runs = await CpBrainModeResolve.runsChargePoint(cached: nil, canProbe: false) {
            probes.note()
            return Self.verdict(.on)
        }
        #expect(!runs)
        #expect(probes.made == 0)
    }

    /// The widget's next reload after a card it could not read comes soon, not at the idle pace.
    @Test func anUnreadCardIsReadAgainWithinAMinute() {
        let next = CpBrainModeResolve.reloadAfterFailure(now: Self.now)
        #expect(next.timeIntervalSince(Self.now) == CpBrainModeResolve.failedCardRetry)
        #expect(CpBrainModeResolve.failedCardRetry <= 60)
    }
}
