import Foundation
import XCTest
@testable import HearthCore

/// F-69 ("Owed Live Activity end"): a late end must never kill a new, wanted activity. An activity
/// ends only when the state read has nothing live (not in line, not charging, or done), and only
/// when the activity is from before that state.
final class CpLiveOwedEndTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func state(_ status: String?, charging: CpCharging? = nil) -> CpState {
        CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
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

    /// The activity on screen, from the brain's state at `at`.
    private func shown(_ status: String = "WAITING", at: Date) throws -> CpLiveContent {
        try XCTUnwrap(cpLiveContent(state(status), checkedAt: at, updatedAt: at))
    }

    /// The app's decision for a read of `read` at `at`, with F-69 applied.
    private func decide(_ read: CpState, at: Date, over current: CpLiveContent,
                        startedHereAt: Date? = nil) -> CpLiveAction {
        let action = cpLiveDecide(read, origin: "", current: current, canStart: false, offerAlert: false,
                                  checkedAt: at, updatedAt: at)
        return cpLiveOwedEnd(action, state: read, stateUpdatedAt: at, stateCheckedAt: at, shown: current,
                             startedHereAt: startedHereAt)
    }

    // MARK: What counts as live

    func testInLineAndChargingAreLiveAndDoneOrNotQueuedAreNot() {
        XCTAssertTrue(cpLiveStateIsLive(state("WAITING")))
        XCTAssertTrue(cpLiveStateIsLive(state("ACCEPT_PENDING")))
        XCTAssertTrue(cpLiveStateIsLive(state(nil, charging: session)))
        XCTAssertFalse(cpLiveStateIsLive(state("PENDING_PLUG_OUT")))   // done
        XCTAssertFalse(cpLiveStateIsLive(state(nil)))
    }

    // MARK: The three cases

    func testAChargePointAppJoinLeavesTheActivityAlone() throws {
        // Joined in ChargePoint's own app: the brain's state is in line, so nothing ends, whatever
        // started the activity and however old it is.
        let old = try shown(at: t0)
        let action = decide(state("WAITING"), at: t0.addingTimeInterval(600), over: old, startedHereAt: t0)
        if case .end = action { XCTFail("an in-line state never ends the activity") }
        XCTAssertFalse(cpLiveEndIsOwed(stateLive: true, stateUpdatedAt: t0.addingTimeInterval(600),
                                       stateCheckedAt: nil, shown: old, startedHereAt: t0))
        // Charging too.
        XCTAssertFalse(cpLiveEndIsOwed(stateLive: cpLiveStateIsLive(state(nil, charging: session)),
                                       stateUpdatedAt: t0.addingTimeInterval(600), stateCheckedAt: nil,
                                       shown: old, startedHereAt: nil))
    }

    func testAfterALeaveTheOldActivityEnds() throws {
        let old = try shown(at: t0)
        XCTAssertEqual(decide(state(nil), at: t0.addingTimeInterval(60), over: old, startedHereAt: t0.addingTimeInterval(-5)),
                       .end(final: nil))
        // Push-started by the brain (no start of its own here): its content's time decides.
        XCTAssertEqual(decide(state(nil), at: t0.addingTimeInterval(60), over: old), .end(final: nil))
    }

    func testANewRunsActivityIsNeverEndedByALateEnd() throws {
        // The old run's "left" state (t0 + 60) is read late, after a new run's activity started.
        let left = t0.addingTimeInterval(60)
        // Push-started for the new run: content from its join at t0 + 120.
        let pushed = try shown(at: t0.addingTimeInterval(120))
        XCTAssertEqual(decide(state(nil), at: left, over: pushed), .none)
        // Started here for the new run, its content still the old run's (an update not yet drawn).
        let carried = try shown(at: t0)
        XCTAssertEqual(decide(state(nil), at: left, over: carried, startedHereAt: t0.addingTimeInterval(90)), .none)
        // Brain content whose time can't be compared is kept.
        let unknown = try XCTUnwrap(cpLiveContent(state("WAITING"), checkedAt: nil, updatedAt: t0))
        XCTAssertFalse(cpLiveEndIsOwed(stateLive: false, stateUpdatedAt: nil, stateCheckedAt: nil,
                                       shown: unknown, startedHereAt: nil))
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
        XCTAssertTrue(cpLiveEndIsOwed(stateLive: false, stateUpdatedAt: nil, stateCheckedAt: t0,
                                      shown: phone, startedHereAt: t0.addingTimeInterval(-1)))
        XCTAssertFalse(cpLiveEndIsOwed(stateLive: false, stateUpdatedAt: nil, stateCheckedAt: t0.addingTimeInterval(-1),
                                       shown: phone, startedHereAt: nil))
    }
}
