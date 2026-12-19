import Foundation
import XCTest
@testable import HearthKit

/// QA-58: a charging card vanished at 14:29 with no end from Hearth (no phone "end" line) or the
/// brain (no "Live Activity end" in its journal): iOS or a swipe. The phone now says which, the
/// phase it showed and how long since its last update; and a wake during charging never ends it.
final class CpLiveGoneTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private var session: CpCharging {
        CpCharging(sessionId: 9, powerKw: 6.6, energyKwh: 7.4, minutes: 65, canStop: true,
                   miles: 24, vehicle: nil, charger: "SEA41 - 29 P3")
    }

    private func notQueued() -> CpState {
        CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                location: CpLocation(name: "Amazon Day 1", address: "", deviceIds: [1],
                                     bounds: CpBounds(swLat: 0, swLon: 0, neLat: 0, neLon: 0)),
                now: nil, waitlist: .notQueued, charging: nil, autoOn: false, snoozesLeft: 1)
    }

    private func charging() -> CpState {
        CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                location: CpLocation(name: "Amazon Day 1", address: "", deviceIds: [1],
                                     bounds: CpBounds(swLat: 0, swLon: 0, neLat: 0, neLon: 0)),
                now: nil, waitlist: .notQueued, charging: session, autoOn: false, snoozesLeft: 1)
    }

    // MARK: A wake during charging (review item 3: what a wake runs)

    private func wakeEnds(_ card: CpLiveCard, read: CpState, at: Date) -> CpLiveWakeEndPlan {
        cpLiveWakeEnds([card], state: read, accountName: "Test", origin: "", checkedAt: at, updatedAt: at)
    }

    func testABackgroundWakeDuringChargingNeverEndsTheCard() async throws {
        let shown = try XCTUnwrap(cpLiveContent(charging(), checkedAt: t0, updatedAt: t0))
        XCTAssertEqual(shown.phase, .charging)
        let card = CpLiveCard(id: "charging", accountName: "Test", content: shown, startedHereAt: nil)
        // The 14:27:42 wake: this process read the brain a moment ago (cached path), still charging.
        let readAt = t0.addingTimeInterval(381)
        XCTAssertEqual(cpLiveWakeStep(.backgroundRefresh, inApp: true, brainMode: true, activitiesShowing: 1,
                                      lastReadAge: 1, cacheDrives: true), .syncCached)
        var plan: CpLiveWakeEndPlan?
        let outcome = await cpLiveWakeRun(.syncCached, read: { XCTFail("no read on the cached path"); return false },
                                          sync: { plan = self.wakeEnds(card, read: self.charging(), at: readAt) })
        XCTAssertEqual(outcome, .synced)
        XCTAssertEqual(plan, CpLiveWakeEndPlan())
        // The sync's own end path (the controller's `owedEnd`) holds a charging state live.
        XCTAssertEqual(cpLiveOwedEnd(.end(final: nil), state: charging(), stateUpdatedAt: readAt, stateCheckedAt: readAt,
                                     shown: shown, startedHereAt: nil), .none)
    }

    func testAWakeWhoseReadFailsChangesNothing() async throws {
        let shown = try XCTUnwrap(cpLiveContent(charging(), checkedAt: t0, updatedAt: t0))
        let card = CpLiveCard(id: "charging", accountName: "Test", content: shown, startedHereAt: nil)
        var synced = false
        let outcome = await cpLiveWakeRun(.readThenSync, read: { false },
                                          sync: { synced = true; _ = self.wakeEnds(card, read: self.charging(), at: self.t0) })
        XCTAssertEqual(outcome, .readFailed)
        XCTAssertFalse(synced)
    }

    func testAnOlderReadWithNoChargingNeverEndsAChargingCard() throws {
        // The riskier input: an answer from before charging began (not queued, `charging` nil)
        // reaching a wake after the card already shows charging. Not live by itself, but older.
        let shown = try XCTUnwrap(cpLiveContent(charging(), checkedAt: t0, updatedAt: t0))
        let card = CpLiveCard(id: "charging", accountName: "Test", content: shown, startedHereAt: nil)
        let older = t0.addingTimeInterval(-300)
        XCTAssertEqual(wakeEnds(card, read: notQueued(), at: older), CpLiveWakeEndPlan())
        XCTAssertEqual(cpLiveOwedEnd(.end(final: nil), state: notQueued(), stateUpdatedAt: older, stateCheckedAt: older,
                                     shown: shown, startedHereAt: nil), .none)
        XCTAssertEqual(cpLiveEndVerdict(state: notQueued(), stateUpdatedAt: older, stateCheckedAt: older,
                                        shown: shown, startedHereAt: nil), .cardNewer)
    }

    // MARK: Following one card's end (review items 2, 4, 5)

    private func follow(_ states: [CpLiveObservedState], claim: @escaping @Sendable (Bool) async -> Bool = { _ in true }) async
        -> (records: [(dismissed: Bool, tokenHeld: Bool)], drops: Int) {
        let (stream, continuation) = AsyncStream<CpLiveObservedState>.makeStream()
        for state in states { continuation.yield(state) }
        continuation.finish()
        let log = FollowLog()
        await cpLiveFollowGone(stream, claim: claim, record: { await log.record($0, $1) }, drop: { await log.drop() })
        return (await log.records, await log.drops)
    }

    func testAFutureActivityStateIsIgnoredByTheObserver() async {
        let (records, drops) = await follow([.unknown, .active])
        XCTAssertTrue(records.isEmpty)
        XCTAssertEqual(drops, 0)
    }

    func testAnAlreadyClaimedChangeIsNotRecordedAgainButTheTokenStillLeaves() async {
        let (records, drops) = await follow([.ended], claim: { _ in false })
        XCTAssertTrue(records.isEmpty)
        XCTAssertEqual(drops, 1)
    }

    func testEndedThenDismissedIsTwoRecordsAndOneDrop() async {
        let (records, drops) = await follow([.active, .ended, .stale, .dismissed, .ended])
        XCTAssertEqual(records.map(\.dismissed), [false, true], "the observer stays until dismissed, then stops")
        XCTAssertEqual(records.map(\.tokenHeld), [true, false], "our token: held at the first, gone at the second")
        XCTAssertEqual(drops, 1)
    }

    func testDismissedAloneIsOneRecordAndOneDrop() async {
        let (records, drops) = await follow([.dismissed])
        XCTAssertEqual(records.map(\.dismissed), [true])
        XCTAssertEqual(records.map(\.tokenHeld), [true])
        XCTAssertEqual(drops, 1)
    }

    func testEndedThenTheStreamFinishingIsOneRecordAndOneDrop() async {
        let (records, drops) = await follow([.ended])
        XCTAssertEqual(records.map(\.dismissed), [false])
        XCTAssertEqual(drops, 1)
    }

    // MARK: Cards gone while the app was away (re-review items 1, 2, 3)

    private func listed(_ id: String, _ state: CpLiveObservedState, at: Date? = nil) -> CpLiveListed {
        CpLiveListed(id: id, state: state, phase: .charging, lastUpdateAt: at ?? t0)
    }

    /// Our sync ends a card (`.immediate`, F-68); `trackActivities` runs right after that sync and
    /// sees it gone and tracked, but its observer is live: the sweep leaves it to the observer.
    /// ActivityKit then reports `states`; each transition is one note (F-79), never "atLaunch".
    private func ownSyncEnd(_ states: [CpLiveObservedState], listedAs listedState: CpLiveObservedState) async
        -> (sweepNotes: [CpLiveGoneNote], records: [Bool], drops: Int, later: CpLiveGoneSweep) {
        let sweep = cpLiveGoneSweep(CpLiveGoneLedger(), registrarTracked: ["card"], observed: ["card"],
                                    listed: [listed("card", listedState)], now: t0.addingTimeInterval(30))
        let ledger = LedgerBox(sweep.ledger)
        let (records, drops) = await follow(states, claim: { dismissed in
            ledger.claim("card", dismissed ? .dismissed : .ended)
        })
        // A sweep after the observer recorded it and let go says nothing more.
        let later = cpLiveGoneSweep(ledger.value, registrarTracked: ["card"], observed: [],
                                    listed: [listed("card", listedState)], now: t0.addingTimeInterval(60))
        return (sweep.notes, records.map(\.dismissed), drops, later)
    }

    func testOurOwnEndedThenDismissedIsTwoNotesAndNoAtLaunch() async {
        let end = await ownSyncEnd([.ended, .dismissed], listedAs: .dismissed)
        XCTAssertEqual(end.sweepNotes, [], "no \"atLaunch\" while the observer follows it")
        XCTAssertEqual(end.records, [false, true], "\"ended\", then \"dismissed\"")
        XCTAssertEqual(end.drops, 1)
        XCTAssertEqual(end.later.notes, [])
        XCTAssertEqual(end.later.drops, ["card"], "its token still leaves")
    }

    func testOurOwnDismissedAloneIsOneNoteAndNoAtLaunch() async {
        let end = await ownSyncEnd([.dismissed], listedAs: .dismissed)
        XCTAssertEqual(end.sweepNotes, [])
        XCTAssertEqual(end.records, [true], "\"dismissed\" only")
        XCTAssertEqual(end.drops, 1)
        XCTAssertEqual(end.later.notes, [])
    }

    func testOurOwnEndedAloneIsOneNoteAndNoAtLaunch() async {
        let end = await ownSyncEnd([.ended], listedAs: .ended)
        XCTAssertEqual(end.sweepNotes, [])
        XCTAssertEqual(end.records, [false])
        XCTAssertEqual(end.later.notes, [])
    }

    func testAColdLaunchRecordsAPersistedCardOnceThenNever() throws {
        // A card tracked before the app was killed; ActivityKit no longer lists it.
        let before = cpLiveGoneSweep(CpLiveGoneLedger(), registrarTracked: [], observed: [],
                                     listed: [CpLiveListed(id: "card", state: .active, phase: .charging, lastUpdateAt: t0)],
                                     now: t0)
        XCTAssertEqual(before.showing, ["card"])
        let persisted = try JSONDecoder().decode(CpLiveGoneLedger.self, from: try JSONEncoder().encode(before.ledger))
        let cold = cpLiveGoneSweep(persisted, registrarTracked: [], observed: [], listed: [],
                                   now: t0.addingTimeInterval(456))
        XCTAssertEqual(cold.notes.count, 1)
        XCTAssertEqual(cold.notes.first?.reason, "atLaunch")
        XCTAssertEqual(cold.notes.first?.state, "charging", "the persisted phase")
        XCTAssertEqual(cold.notes.first?.code, "m<10", "the persisted last update's age")
        XCTAssertNil(cold.notes.first?.outcome)
        XCTAssertFalse(cold.ledger.tracked.contains { $0.id == "card" }, "then forgotten")
        let again = try JSONDecoder().decode(CpLiveGoneLedger.self, from: try JSONEncoder().encode(cold.ledger))
        XCTAssertEqual(cpLiveGoneSweep(again, registrarTracked: [], observed: [], listed: [],
                                       now: t0.addingTimeInterval(900)).notes, [], "a second launch: none")
    }

    func testACardStillListedUsesItsListedStateAndItsTokenLeaves() {
        let sweep = cpLiveGoneSweep(CpLiveGoneLedger(), registrarTracked: ["showing", "swiped", "vanished"], observed: [],
                                    listed: [listed("showing", .active), listed("swiped", .dismissed)],
                                    now: t0.addingTimeInterval(456))
        XCTAssertEqual(sweep.showing, ["showing"])
        XCTAssertEqual(sweep.notes.map(\.reason), ["atLaunch", "atLaunch"])
        XCTAssertEqual(sweep.notes.first?.outcome, "dismissed")
        XCTAssertEqual(sweep.notes.first?.state, "charging")
        XCTAssertEqual(sweep.notes.first?.code, "m<10")
        XCTAssertNil(sweep.notes.last?.state, "not listed, never tracked: nothing known")
        XCTAssertEqual(sweep.notes.last?.code, "noUpdate")
        XCTAssertEqual(sweep.drops, ["swiped", "vanished"])
    }

    func testAFutureActivityStateIsIgnoredByTheSweep() {
        let sweep = cpLiveGoneSweep(CpLiveGoneLedger(), registrarTracked: ["card"], observed: [],
                                    listed: [listed("card", .unknown)], now: t0)
        XCTAssertEqual(sweep.notes, [])
        XCTAssertEqual(sweep.drops, [], "no record and no token drop")
    }

    func testTheLedgerIsBounded() {
        var ledger = CpLiveGoneLedger()
        for index in 0..<25 { ledger = ledger.tracking(listed("card-\(index)", .active)) }
        XCTAssertEqual(ledger.tracked.count, CpLiveGoneLedger.trackedLimit)
        XCTAssertEqual(ledger.tracked.first?.id, "card-5", "the newest kept")
        for index in 0..<45 { ledger = ledger.claiming("card-\(index)|ended").ledger }
        XCTAssertEqual(ledger.recorded.count, CpLiveGoneLedger.recordedLimit)
        XCTAssertFalse(ledger.claiming("card-44|ended").claimed, "a recorded change is never claimed twice")
    }

    // MARK: The gone note

    func testTheGoneNoteSaysDismissedOrEndedThePhaseAndTheAge() {
        let dismissed = CpLiveGoneNote(dismissed: true, phase: .charging, lastUpdateAt: t0,
                                       now: t0.addingTimeInterval(456))
        XCTAssertEqual(dismissed.name, "gone")
        XCTAssertEqual(dismissed.reason, "dismissed")
        XCTAssertEqual(dismissed.state, "charging")
        XCTAssertEqual(dismissed.code, "m<10")
        let ended = CpLiveGoneNote(dismissed: false, phase: .inLine, lastUpdateAt: nil, now: t0)
        XCTAssertEqual(ended.reason, "ended")
        XCTAssertEqual(ended.code, "noUpdate")
    }

    func testTheAgeBucketsSayWhereTheEightHourCapIs() {
        let cases: [(TimeInterval, String)] = [(5, "s<60"), (59, "s<60"), (60, "m<10"), (599, "m<10"),
                                               (600, "m<60"), (3_599, "m<60"), (3_600, "h<8"),
                                               (8 * 3_600 - 1, "h<8"), (8 * 3_600, "h>=8"), (-30, "future")]
        for (age, code) in cases {
            let note = CpLiveGoneNote(dismissed: true, phase: .inLine, lastUpdateAt: t0, now: t0.addingTimeInterval(age))
            XCTAssertEqual(note.code, code, "\(age) s")
            XCTAssertLessThanOrEqual(note.code.count, CpPhoneDiagnosticPolicy.maxWordLength)
        }
    }
}

private actor FollowLog {
    private(set) var records: [(dismissed: Bool, tokenHeld: Bool)] = []
    private(set) var drops = 0
    func record(_ dismissed: Bool, _ tokenHeld: Bool) { records.append((dismissed, tokenHeld)) }
    func drop() { drops += 1 }
}

/// The ledger behind a test's claims, as the app's store keeps it.
private final class LedgerBox: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: CpLiveGoneLedger
    init(_ ledger: CpLiveGoneLedger) { stored = ledger }
    var value: CpLiveGoneLedger { lock.withLock { stored } }
    func claim(_ id: String, _ state: CpLiveObservedState) -> Bool {
        lock.withLock {
            let (next, claimed) = stored.claiming(CpLiveGoneLedger.key(id, state))
            stored = next
            return claimed
        }
    }
}
