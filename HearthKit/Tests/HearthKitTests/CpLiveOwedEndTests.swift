import Foundation
import XCTest
@testable import HearthKit

/// F-69 ("Owed Live Activity end"): a late end must never kill a new, wanted activity. An activity
/// ends only when the state read has nothing live (not in line, not charging, or done), and only
/// when the activity is from before that state. F-72: a background wake never ends another
/// account's card. Each case below reaches the guard: `cpLiveDecide` alone would end the card.
final class CpLiveOwedEndTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    private let account = "Test"

    private func state(_ status: String?, charging: CpCharging? = nil, signedOut: Bool = false) -> CpState {
        CpState(signedOut: signedOut, account: cpAccount(hasSession: !signedOut, expired: false),
                location: CpLocation(name: "Amazon Day 1", address: "", deviceIds: [1],
                                     bounds: CpBounds(swLat: 0, swLon: 0, neLat: 0, neLon: 0)),
                now: nil,
                waitlist: status.map { .inLine(place: 2, state: $0, stations: 43, offer: nil, auto: false) } ?? .notQueued,
                charging: charging, autoOn: false, snoozesLeft: 1)
    }

    private var session: CpCharging {
        CpCharging(sessionId: 9, powerKw: 6.6, energyKwh: 7.4, minutes: 65, canStop: true,
                   miles: 24, vehicle: nil, charger: "SEA41 - 29 P3")
    }

    /// Content the brain drew for its state at `at`.
    private func shown(_ status: String = "WAITING", at: Date) throws -> CpLiveContent {
        try XCTUnwrap(cpLiveContent(state(status), checkedAt: at, updatedAt: at))
    }

    private func card(_ id: String, _ content: CpLiveContent, account: String? = "Test",
                      startedHereAt: Date? = nil) -> CpLiveCard {
        CpLiveCard(id: id, accountName: account, content: content, startedHereAt: startedHereAt)
    }

    /// The ends a wake makes for a read of `read` with the brain's time `at` (nil: an older brain).
    private func ends(_ cards: [CpLiveCard], read: CpState, at: Date?, checkedAt: Date? = nil) -> CpLiveWakeEndPlan {
        cpLiveWakeEnds(cards, state: read, accountName: account, origin: "", checkedAt: checkedAt ?? at, updatedAt: at)
    }

    // MARK: What counts as live

    func testInLineAndChargingAreLiveAndDoneOrNotQueuedAreNot() {
        XCTAssertTrue(cpLiveStateIsLive(state("WAITING")))
        XCTAssertTrue(cpLiveStateIsLive(state("ACCEPT_PENDING")))
        XCTAssertTrue(cpLiveStateIsLive(state(nil, charging: session)))
        XCTAssertFalse(cpLiveStateIsLive(state("PENDING_PLUG_OUT")))   // done
        XCTAssertFalse(cpLiveStateIsLive(state(nil)))
    }

    // MARK: The ruling's three cases

    func testAChargePointAppJoinLeavesTheActivityAlone() throws {
        // Joined in ChargePoint's own app: the brain says in line. The verdict is the guard's own,
        // whatever the card's times.
        let old = try shown(at: t0)
        XCTAssertEqual(cpLiveEndVerdict(state: state("WAITING"), stateUpdatedAt: t0.addingTimeInterval(600),
                                        stateCheckedAt: nil, shown: old, startedHereAt: t0), .stateLive)
        XCTAssertEqual(cpLiveEndVerdict(state: state(nil, charging: session), stateUpdatedAt: t0.addingTimeInterval(600),
                                        stateCheckedAt: nil, shown: old, startedHereAt: nil), .stateLive)
        // Reaching the guard: a "not in line" decision held against a live state is not an end.
        XCTAssertEqual(cpLiveOwedEnd(.end(final: nil), state: state("WAITING"), stateUpdatedAt: t0.addingTimeInterval(600),
                                     stateCheckedAt: nil, shown: old, startedHereAt: nil), .none)
    }

    func testAfterALeaveTheOldActivityEnds() throws {
        let old = try shown(at: t0)
        let plan = ends([card("old", old, startedHereAt: t0.addingTimeInterval(-5))], read: state(nil), at: t0.addingTimeInterval(60))
        XCTAssertEqual(plan.ends, [CpLiveWakeEnd(id: "old", final: nil)])
    }

    func testANewRunsActivityIsNeverEndedByALateEnd() throws {
        // The old run's "left" (t0 + 60) is read late. A card this phone started for a new run at
        // t0 + 90, still drawing the old run's content: `cpLiveDecide` would end it.
        let carried = try shown(at: t0)
        let plan = ends([card("new", carried, startedHereAt: t0.addingTimeInterval(90))], read: state(nil), at: t0.addingTimeInterval(60))
        XCTAssertEqual(plan.ends, [])
        XCTAssertEqual(cpLiveEndVerdict(state: state(nil), stateUpdatedAt: t0.addingTimeInterval(60), stateCheckedAt: nil,
                                        shown: carried, startedHereAt: t0.addingTimeInterval(90)), .startedAfter)
    }

    // MARK: Review item 7: every showing card

    func testAWakeEndsEveryOldCardAndKeepsTheNewOne() throws {
        let left = t0.addingTimeInterval(60)
        let cards = [card("old-a", try shown(at: t0)),
                     card("new", try shown(at: t0), startedHereAt: t0.addingTimeInterval(90)),
                     card("old-b", try shown("PASS", at: t0.addingTimeInterval(30)))]
        XCTAssertEqual(ends(cards, read: state(nil), at: left).ends.map(\.id), ["old-a", "old-b"])
    }

    // MARK: Review: cases that reach the guard

    func testA204TokenlessCardForANewerRunIsKept() throws {
        // #204: the brain's tokenless card would be replaced or ended at the foreground. Its
        // content's time can't be compared (an older brain sent no state time with "left"):
        // `cpLiveDecide` says end; the guard keeps it.
        let tokenless = try shown(at: t0)
        let decided = cpLiveDecide(state(nil), origin: "", current: tokenless, canStart: true, offerAlert: false,
                                   checkedAt: nil, updatedAt: nil)
        XCTAssertEqual(decided, .end(final: nil))
        XCTAssertNil(cpLiveTokenlessReplacement(decided, state: state(nil), stateUpdatedAt: nil, stateCheckedAt: nil,
                                                shown: tokenless))
        // With a comparable, later "left" it ends as before.
        let later = cpLiveDecide(state(nil), origin: "", current: tokenless, canStart: true, offerAlert: false,
                                 checkedAt: t0.addingTimeInterval(60), updatedAt: t0.addingTimeInterval(60))
        XCTAssertEqual(cpLiveTokenlessReplacement(later, state: state(nil), stateUpdatedAt: t0.addingTimeInterval(60),
                                                  stateCheckedAt: t0.addingTimeInterval(60), shown: tokenless),
                       .end(final: nil))
    }

    func testAnotherAccountsCardIsNeverEndedByAWake() throws {
        // F-72: the account-mismatch end is the foreground's alone. A wake reading account "Test"
        // (not in line) leaves the other account's card, however old it is.
        let other = card("other", try shown(at: t0), account: "Other")
        XCTAssertEqual(ends([other], read: state(nil), at: t0.addingTimeInterval(3_600)).ends, [])
        XCTAssertEqual(cpLiveCardHandling(sameAccount: false, rules: cpLiveSyncRules(origin: .wake, inForeground: true)), .leave)
        XCTAssertEqual(cpLiveCardHandling(sameAccount: false, rules: cpLiveSyncRules(origin: .app, inForeground: false)), .leave)
        XCTAssertEqual(cpLiveCardHandling(sameAccount: false, rules: cpLiveSyncRules(origin: .app, inForeground: true)), .endOtherAccount)
        XCTAssertEqual(cpLiveCardHandling(sameAccount: true, rules: cpLiveSyncRules(origin: .wake, inForeground: false)), .decide)
    }

    func testANilStateTimeKeepsTheCardAndSaysSo() throws {
        // An older brain (no state time) with no reading time either: kept, and flagged for its
        // one log line.
        let pushed = try shown(at: t0)
        let plan = ends([card("pushed", pushed)], read: state(nil), at: nil, checkedAt: nil)
        XCTAssertEqual(plan.ends, [])
        XCTAssertEqual(plan.timeUnknown, ["pushed"])
    }

    func testSigningOutEndsTheCardThroughTheSignedOutPath() throws {
        // Signed out: `cpLiveDecide`'s signed-out end (no final card), with or without times.
        let pushed = try shown(at: t0)
        let out = state(nil, signedOut: true)
        XCTAssertEqual(ends([card("pushed", pushed)], read: out, at: nil, checkedAt: nil).ends,
                       [CpLiveWakeEnd(id: "pushed", final: nil)])
        XCTAssertEqual(ends([card("pushed", pushed)], read: out, at: t0.addingTimeInterval(5)).ends,
                       [CpLiveWakeEnd(id: "pushed", final: nil)])
        // Never a newer run's card, though.
        XCTAssertEqual(ends([card("new", pushed, startedHereAt: t0.addingTimeInterval(90))], read: out,
                            at: t0.addingTimeInterval(5)).ends, [])
    }

    func testOnlyEndsAreFiltered() throws {
        let old = try shown(at: t0)
        let update = CpLiveAction.update(try shown("PASS", at: t0.addingTimeInterval(5)), alert: false)
        XCTAssertEqual(cpLiveOwedEnd(update, state: state("PASS"), stateUpdatedAt: t0, stateCheckedAt: t0,
                                     shown: old, startedHereAt: nil), update)
        XCTAssertEqual(cpLiveOwedEnd(.none, state: state(nil), stateUpdatedAt: t0, stateCheckedAt: t0,
                                     shown: old, startedHereAt: nil), .none)
    }

    func testThePhonesOwnReadWithNoBrainTimesKeepsTodaysEnd() throws {
        // Phone mode: reading times only; the same or a later reading ends it.
        let phone = try XCTUnwrap(cpLiveContent(state("WAITING"), checkedAt: t0))
        XCTAssertEqual(cpLiveEndVerdict(state: state(nil), stateUpdatedAt: nil, stateCheckedAt: t0,
                                        shown: phone, startedHereAt: t0.addingTimeInterval(-1)), .owed)
        XCTAssertEqual(cpLiveEndVerdict(state: state(nil), stateUpdatedAt: nil, stateCheckedAt: t0.addingTimeInterval(-1),
                                        shown: phone, startedHereAt: nil), .cardNewer)
    }
}
