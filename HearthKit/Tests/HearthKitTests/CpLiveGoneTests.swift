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

    private func charging() -> CpState {
        CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                location: CpLocation(name: "Amazon Day 1", address: "", deviceIds: [1],
                                     bounds: CpBounds(swLat: 0, swLon: 0, neLat: 0, neLon: 0)),
                now: nil, waitlist: .notQueued, charging: session, autoOn: false, snoozesLeft: 1)
    }

    // MARK: A wake during charging

    func testABackgroundWakeDuringChargingNeverEndsTheCard() throws {
        let shown = try XCTUnwrap(cpLiveContent(charging(), checkedAt: t0, updatedAt: t0))
        XCTAssertEqual(shown.phase, .charging)
        // The 14:27:42 wake read the brain still charging, minutes after the card's last update.
        let readAt = t0.addingTimeInterval(381)
        let card = CpLiveCard(id: "charging", accountName: "Test", content: shown, startedHereAt: nil)
        let plan = cpLiveWakeEnds([card], state: charging(), accountName: "Test", origin: "",
                                  checkedAt: readAt, updatedAt: readAt)
        XCTAssertEqual(plan, CpLiveWakeEndPlan())
        XCTAssertEqual(cpLiveEndVerdict(state: charging(), stateUpdatedAt: readAt, stateCheckedAt: readAt,
                                        shown: shown, startedHereAt: nil), .stateLive)
        // Its sync updates or leaves it; never an end.
        let decided = cpLiveDecide(charging(), origin: "", current: shown, canStart: false, offerAlert: false,
                                   checkedAt: readAt, updatedAt: readAt)
        if case .end = decided { XCTFail("a charging read never ends the card") }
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
