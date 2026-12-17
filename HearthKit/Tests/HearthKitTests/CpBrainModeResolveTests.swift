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
                                                             probe: { probes.note()
                                                                 return CpBrainVerdict(scope: "scope-other", mode: .on, checkedAt: Self.now) })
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

    /// Review: a refresh joined mid-flight for account A (`CpBrainModeRefreshGate`) can return A's
    /// verdict while B is signed in. A verdict for another account is no answer for this one.
    @Test func aVerdictForAnotherAccountIsNoAnswer() async {
        let kept = Box<CpBrainModeProbeBackoff?>(nil)
        let runs = await CpBrainModeResolve.runsChargePoint(cached: nil, canProbe: true, scope: "scope-B", now: Self.now,
                                                            backoff: nil, keepBackoff: { kept.set($0) },
                                                            probe: { CpBrainVerdict(scope: "scope-A", mode: .on, checkedAt: Self.now) })
        #expect(!runs, "A's verdict never puts B in brain mode")
        #expect(kept.value?.scope == "scope-B", "B backs off as for no answer")
    }

    /// The widget's next reload after a card it could not read: 60 s, or the backoff's end if later;
    /// after 3 failed probes in a row, its usual pace (it does not keep waking for an absent brain).
    @Test func anUnreadCardIsReadAgainAtTheLaterOfAMinuteAndTheBackoff() {
        let paced = Self.now.addingTimeInterval(900)
        #expect(CpBrainModeResolve.reloadAfterFailure(now: Self.now, scope: "s", backoff: nil, nextReload: paced)
                == Self.now.addingTimeInterval(CpBrainModeResolve.failedCardRetry))
        let one = CpBrainModeProbeBackoff(scope: "s", failures: 1, retryAt: Self.now.addingTimeInterval(45))
        #expect(CpBrainModeResolve.reloadAfterFailure(now: Self.now, scope: "s", backoff: one, nextReload: paced)
                == Self.now.addingTimeInterval(60))
        let two = CpBrainModeProbeBackoff(scope: "s", failures: 2, retryAt: Self.now.addingTimeInterval(120))
        #expect(CpBrainModeResolve.reloadAfterFailure(now: Self.now, scope: "s", backoff: two, nextReload: paced)
                == Self.now.addingTimeInterval(120))
        let three = CpBrainModeProbeBackoff(scope: "s", failures: 3, retryAt: Self.now.addingTimeInterval(300))
        #expect(CpBrainModeResolve.reloadAfterFailure(now: Self.now, scope: "s", backoff: three, nextReload: paced) == paced)
        #expect(CpBrainModeResolve.failedCardRetry == 60)
    }

    /// The app and the widget both write the backoff: a write never lowers what the other kept.
    @Test func backoffWritesMergeMonotonically() {
        let higher = CpBrainModeProbeBackoff(scope: "s", failures: 3, retryAt: Self.now.addingTimeInterval(300))
        let lower = CpBrainModeProbeBackoff(scope: "s", failures: 1, retryAt: Self.now.addingTimeInterval(60))
        #expect(CpBrainModeProbeBackoff.merged(stored: higher, incoming: lower, now: Self.now) == higher)
        #expect(CpBrainModeProbeBackoff.merged(stored: lower, incoming: higher, now: Self.now) == higher)
        let mixed = CpBrainModeProbeBackoff(scope: "s", failures: 2, retryAt: Self.now.addingTimeInterval(400))
        #expect(CpBrainModeProbeBackoff.merged(stored: higher, incoming: mixed, now: Self.now)
                == CpBrainModeProbeBackoff(scope: "s", failures: 3, retryAt: Self.now.addingTimeInterval(400)))
        #expect(CpBrainModeProbeBackoff.merged(stored: higher, incoming: nil, now: Self.now) == nil, "an answer clears it")
        let other = CpBrainModeProbeBackoff(scope: "t", failures: 1, retryAt: Self.now)
        #expect(CpBrainModeProbeBackoff.merged(stored: higher, incoming: other, now: Self.now) == other, "another account starts over")
    }

    /// Re-review: a clock set back leaves a stored retryAt far ahead. The merge drops a stored one
    /// more than 5 minutes after now, and the reload never waits past now + 5 minutes.
    @Test func aRetryFarInTheFutureNeverHoldsLongerThanFiveMinutes() {
        let future = CpBrainModeProbeBackoff(scope: "s", failures: 2, retryAt: Self.now.addingTimeInterval(86_400))
        let fresh = CpBrainModeProbeBackoff(scope: "s", failures: 1, retryAt: Self.now.addingTimeInterval(60))
        #expect(CpBrainModeProbeBackoff.merged(stored: future, incoming: fresh, now: Self.now) == fresh,
                "the far-future one is dropped, not merged")
        let paced = Self.now.addingTimeInterval(3_600)
        #expect(CpBrainModeResolve.reloadAfterFailure(now: Self.now, scope: "s", backoff: future, nextReload: paced)
                == Self.now.addingTimeInterval(300))
    }

    /// Re-review: the widget's reload uses only the signed-in account's backoff. A's three failures
    /// never put B's widget on the idle pace, nor A's retry time on B.
    @Test func anotherAccountsBackoffNeverPacesTheReload() {
        let accountA = CpBrainModeProbeBackoff(scope: "scope-A", failures: 3, retryAt: Self.now.addingTimeInterval(300))
        let paced = Self.now.addingTimeInterval(900)
        #expect(CpBrainModeResolve.reloadAfterFailure(now: Self.now, scope: "scope-B", backoff: accountA, nextReload: paced)
                == Self.now.addingTimeInterval(60))
        #expect(CpBrainModeResolve.reloadAfterFailure(now: Self.now, scope: "scope-A", backoff: accountA, nextReload: paced)
                == paced)
    }

    /// Transparency: the phone's Auto held for want of a verdict is said, once, on the ChargePoint
    /// page ("Auto waits for Home Assistant"), and only in that state.
    @Test func theAutoWaitsLineShowsOnlyWhileAutoIsHeldForAVerdict() {
        #expect(CpBrainModeResolve.autoWaitsLine(verdict: nil, haConfigured: true) == cpAutoWaitsForHaLine)
        #expect(cpAutoWaitsForHaLine == "Auto waits for Home Assistant")
        for mode in [CpBrainMode.on, .off, .unreachable, .notAllowed] {
            #expect(CpBrainModeResolve.autoWaitsLine(verdict: Self.verdict(mode), haConfigured: true) == nil, "\(mode)")
        }
        #expect(CpBrainModeResolve.autoWaitsLine(verdict: nil, haConfigured: false) == nil, "no HA: Auto runs")
    }

    /// The hold is logged once per hold: again only after Auto ran in between.
    @Test func theAutoHoldIsLoggedOncePerHold() {
        var log = CpAutoHoldLog()
        let logged = [true, true, true, false, true].map { log.note(held: $0) }
        #expect(logged == [true, false, false, false, true], "once per hold; a new hold after Auto ran")
    }

    /// Review (safety): with no kept verdict (a backoff holding, a new sign-in) the read falls to
    /// the phone's path with Auto. The phone's Auto may act only when a kept verdict says the phone
    /// runs ChargePoint (or there is no Home Assistant, so no brain): never for an account the brain
    /// may own, so the phone and the brain never both act.
    @Test func thePhonesAutoRunsOnlyOnAKeptPhoneVerdict() {
        #expect(!CpBrainModeResolve.phoneMayRunAuto(verdict: nil, haConfigured: true), "unknown: no phone Auto")
        #expect(!CpBrainModeResolve.phoneMayRunAuto(verdict: Self.verdict(.on), haConfigured: true))
        #expect(!CpBrainModeResolve.phoneMayRunAuto(verdict: Self.verdict(.unreachable), haConfigured: true))
        #expect(!CpBrainModeResolve.phoneMayRunAuto(verdict: Self.verdict(.notAllowed), haConfigured: true))
        #expect(CpBrainModeResolve.phoneMayRunAuto(verdict: Self.verdict(.off), haConfigured: true))
        #expect(CpBrainModeResolve.phoneMayRunAuto(verdict: nil, haConfigured: false), "no Home Assistant: no brain")
    }
}
