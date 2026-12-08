import XCTest
@testable import HearthCore

/// The timed rail leads with ChargePoint's own state word ("You're Up!", "On Hold", "Not Charging",
/// "Charging Complete"), above the countdown, as Android's rail does (owner-approved 2026-12-04).
final class CpRailHeadlineTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private var location: CpLocation {
        CpLocation(name: "Main garage", address: "", deviceIds: [1], bounds: cpBounds(lat: 0, lon: 0))
    }

    private func state(_ status: String, snoozes: Int? = 1) -> CpState {
        var value = CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                            location: location, now: nil,
                            waitlist: .inLine(place: nil, state: status, stations: 1,
                                              offer: CpOffer(deviceId: 1, port: 1, charger: "MG - 29 P3",
                                                             untilMs: 1_700_000_600_000), auto: false),
                            charging: nil, autoOn: false)
        value.snoozesLeft = snoozes
        return value
    }

    func testEachTimedStateUsesChargePointsWord() {
        let words = ["ACCEPT_PENDING": "You're up", "PENDING_PLUG_IN": "On hold", "DIB_PENDING_PLUG_IN": "On hold",
                     "PASS": "Snoozed", "CHARGING_FAULT": "Not charging", "DIB_PLUG_OUT": "Unplugged",
                     "PENDING_PLUG_OUT": "Complete", "OVER_STAYED": "Overdue"]
        for (status, word) in words {
            XCTAssertEqual(cpRailHeadline(status), word, status)
        }
    }

    func testUntimedStatesHaveNoHeadline() {
        for status in ["WAITING", "PENDING", "BLOCKED", "NOT_QUEUED", "UNKNOWN", ""] {
            XCTAssertNil(cpRailHeadline(status), status)
        }
    }

    func testOfferReadsYoureUpByTimeAndDropsTheRepeatedTurnLine() {
        let snap = cpSnapshot(state("ACCEPT_PENDING"), email: "person@example.com", checkedAt: "9:41 AM", now: now)
        XCTAssertEqual(snap.railHeadline, "You're up")
        XCTAssertEqual(snap.unit, "to accept")
        XCTAssertTrue(snap.sub.hasPrefix("By "), snap.sub)
        XCTAssertFalse(snap.sub.hasPrefix("Respond by"))
        XCTAssertEqual(snap.railNotes, ["1 snooze left"])
        XCTAssertEqual(snap.accountName, "person")
    }

    func testHeldReadsOnHoldWithItsPlugInDeadline() {
        let snap = cpSnapshot(state("PENDING_PLUG_IN"), email: nil, checkedAt: "9:41 AM", now: now)
        XCTAssertEqual(snap.railHeadline, "On hold")
        XCTAssertEqual(snap.unit, "to plug in")
        XCTAssertTrue(snap.sub.hasPrefix("By "), snap.sub)
        XCTAssertFalse(snap.railNotes.contains("Held for you"))
        XCTAssertEqual(cpSnapshot(state("DIB_PENDING_PLUG_IN"), email: nil, checkedAt: "", now: now).unit, "to plug in again")
    }

    /// The word is not repeated under the clock: Snoozed reads "snooze left", "Back at", then ChargePoint's note.
    func testSnoozedNamesItsClockOnceAndKeepsChargePointsNote() {
        let snap = cpSnapshot(state("PASS"), email: nil, checkedAt: "", now: now)
        XCTAssertEqual(snap.railHeadline, "Snoozed")
        XCTAssertEqual(snap.unit, "snooze left")
        XCTAssertTrue(snap.sub.hasPrefix("Back at "), snap.sub)
        XCTAssertEqual(snap.railNotes, ["Place kept"])
        XCTAssertFalse([snap.unit, snap.sub].contains("Snoozed"))
    }

    func testDoneChargingSaysCompleteToMoveBy() {
        let snap = cpSnapshot(state("PENDING_PLUG_OUT"), email: nil, checkedAt: "", now: now)
        XCTAssertEqual(snap.railHeadline, "Complete")
        XCTAssertEqual(snap.unit, "to move")
        XCTAssertTrue(snap.sub.hasPrefix("By "), snap.sub)
    }

    func testNoTimedWordRepeatsItsHeadlineBelowIt() {
        for status in ["ACCEPT_PENDING", "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN", "PASS", "CHARGING_FAULT",
                       "DIB_PLUG_OUT", "PENDING_PLUG_OUT"] {
            let snap = cpSnapshot(state(status), email: nil, checkedAt: "", now: now)
            guard let word = snap.railHeadline else { XCTFail("no word for \(status)"); continue }
            XCTAssertFalse(snap.unit.isEmpty, status)
            XCTAssertFalse(([snap.unit, snap.sub] + snap.railNotes).contains(word), status)
        }
    }

    func testAnElapsedDeadlineDropsTheHeadlineWithTheClock() {
        let snap = cpSnapshot(state("ACCEPT_PENDING"), email: nil, checkedAt: "9:41 AM", now: now.addingTimeInterval(601))
        XCTAssertNil(snap.deadline)
        XCTAssertNil(snap.railHeadline)
        XCTAssertEqual(snap.sub, "Time elapsed · Refresh to check")
    }

    func testWithoutAPlaceNothingIsTimedOrWorded() {
        var value = state("ACCEPT_PENDING")
        value.location = nil
        XCTAssertNil(cpSnapshot(value, email: nil, checkedAt: "", now: now).railHeadline)
    }

    func testNoSnoozesLeftStaysTheOnlyNote() {
        let snap = cpSnapshot(state("ACCEPT_PENDING", snoozes: 0), email: nil, checkedAt: "", now: now)
        XCTAssertEqual(snap.railNotes, ["No snoozes left"])
    }

    /// An offer whose deadline has passed can't be accepted from the card: ChargePoint's app is the way on (Android parity).
    func testAnExpiredOfferOffersOpenAppAndLeaveNotAccept() {
        let snap = cpSnapshot(state("ACCEPT_PENDING"), email: nil, checkedAt: "", now: now.addingTimeInterval(601))
        XCTAssertEqual(snap.keys.map(\.command), ["open", "leave"])
    }

    func testALiveOfferStillOffersAccept() {
        let snap = cpSnapshot(state("ACCEPT_PENDING"), email: nil, checkedAt: "", now: now)
        XCTAssertEqual(snap.keys.first?.command, "accept")
    }
}
