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

    /// The resolve with no backoff kept (the cases before the review).
    private static func resolve(cached: CpBrainVerdict?, canProbe: Bool,
                                probe: () async -> CpBrainVerdict?) async -> Bool {
        await CpBrainModeResolve.runsChargePoint(cached: cached, canProbe: canProbe, scope: "scope-new", now: now,
                                                 backoff: nil, keepBackoff: { _ in }, probe: probe)
    }

    @Test func noVerdictYetIsProbedOnceAndItsAnswerDecides() async {
        let probes = Probes()
        let runs = await Self.resolve(cached: nil, canProbe: true) {
            probes.note()
            return Self.verdict(.on)
        }
        #expect(runs, "the widget reads Hearth Brain, never the phone's own path")
        #expect(probes.made == 1)
    }

    @Test(arguments: [CpBrainMode.on, .unreachable, .notAllowed, .off])
    func aCachedVerdictDecidesWithoutAProbe(mode: CpBrainMode) async {
        let probes = Probes()
        let runs = await Self.resolve(cached: Self.verdict(mode), canProbe: true) {
            probes.note()
            return nil
        }
        #expect(runs == (mode != .off))
        #expect(probes.made == 0, "a kept verdict costs no request")
    }

    @Test func aProbeWithNoAnswerLeavesThePhonesPath() async {
        #expect(await Self.resolve(cached: nil, canProbe: true) { nil } == false)
        #expect(await Self.resolve(cached: nil, canProbe: true) { Self.verdict(.off) } == false)
    }

    /// No Home Assistant, or a made-up one (the DEBUG harnesses): nothing is asked.
    @Test func withoutAHomeAssistantToAskNothingIsProbed() async {
        let probes = Probes()
        let runs = await Self.resolve(cached: nil, canProbe: false) {
            probes.note()
            return Self.verdict(.on)
        }
        #expect(!runs)
        #expect(probes.made == 0)
    }

    /// Review: Home Assistant not answering kept no verdict, so every fetch probed again (the
    /// widget every 60 s). A failed probe is now kept as a backoff for the account: 1, 2, then 5
    /// minutes between probes, cleared by an answer. Meanwhile a kept verdict still decides.
    @Test func aProbeWithNoAnswerBacksOffOneTwoThenFiveMinutes() async {
        let kept = Box<CpBrainModeProbeBackoff?>(nil)
        let probes = Probes()
        func resolve(at seconds: TimeInterval) async -> Bool {
            await CpBrainModeResolve.runsChargePoint(cached: nil, canProbe: true, scope: "scope-new",
                                                     now: Self.now.addingTimeInterval(seconds), backoff: kept.value,
                                                     keepBackoff: { kept.set($0) }) {
                probes.note()
                return nil
            }
        }
        _ = await resolve(at: 0)
        #expect(probes.made == 1)
        #expect(kept.value?.retryAt == Self.now.addingTimeInterval(60))
        for seconds in [1.0, 30, 59] { _ = await resolve(at: seconds) }
        #expect(probes.made == 1, "no probe inside the first minute")
        _ = await resolve(at: 60)
        #expect(probes.made == 2)
        #expect(kept.value?.retryAt == Self.now.addingTimeInterval(60 + 120))
        _ = await resolve(at: 179)
        #expect(probes.made == 2)
        _ = await resolve(at: 180)
        #expect(kept.value?.retryAt == Self.now.addingTimeInterval(180 + 300))
        _ = await resolve(at: 480)
        #expect(kept.value?.retryAt == Self.now.addingTimeInterval(480 + 300), "5 minutes from then on")
        #expect(probes.made == 4)
        #expect(CpBrainModeProbeBackoff.steps == [60, 120, 300])
    }

    @Test func anAnswerClearsTheBackoffAndAnotherAccountsBackoffHoldsNothing() async {
        let kept = Box<CpBrainModeProbeBackoff?>(CpBrainModeProbeBackoff(scope: "scope-new", failures: 3,
                                                                          retryAt: Self.now.addingTimeInterval(300)))
        let probes = Probes()
        // Inside the backoff: no probe, the phone's path.
        let held = await CpBrainModeResolve.runsChargePoint(cached: nil, canProbe: true, scope: "scope-new", now: Self.now,
                                                            backoff: kept.value, keepBackoff: { kept.set($0) },
                                                            probe: { probes.note(); return Self.verdict(.on) })
        #expect(!held)
        #expect(probes.made == 0)
        // Another account (a new sign-in): its own first probe at once, and its answer clears it.
        let other = await CpBrainModeResolve.runsChargePoint(cached: nil, canProbe: true, scope: "scope-other", now: Self.now,
                                                             backoff: kept.value, keepBackoff: { kept.set($0) },
                                                             probe: { probes.note(); return Self.verdict(.on) })
        #expect(other)
        #expect(probes.made == 1)
        #expect(kept.value == nil)
        // A kept verdict decides inside a backoff too, with no probe.
        let backoff = CpBrainModeProbeBackoff(scope: "scope-new", failures: 1, retryAt: Self.now.addingTimeInterval(60))
        let cached = await CpBrainModeResolve.runsChargePoint(cached: Self.verdict(.on), canProbe: true, scope: "scope-new",
                                                              now: Self.now, backoff: backoff, keepBackoff: { _ in },
                                                              probe: { probes.note(); return nil })
        #expect(cached)
        #expect(probes.made == 1)
    }

    private final class Box<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value
        init(_ value: Value) { stored = value }
        var value: Value { lock.withLock { stored } }
        func set(_ next: Value) { lock.withLock { stored = next } }
    }

    /// The widget's next reload after a card it could not read comes soon, not at the idle pace.
    @Test func anUnreadCardIsReadAgainWithinAMinute() {
        let next = CpBrainModeResolve.reloadAfterFailure(now: Self.now)
        #expect(next.timeIntervalSince(Self.now) == CpBrainModeResolve.failedCardRetry)
        #expect(CpBrainModeResolve.failedCardRetry <= 60)
    }
}
