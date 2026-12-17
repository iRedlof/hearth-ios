import XCTest
@testable import HearthCore

/// The alerts the owner answers or acts on, in the words the brain, the iPhone and Android share
/// (2026-12-16 QA sweep). The Auto-on copy (`cpAlertContent`) is unchanged.
final class CpOwnerAlertsTests: XCTestCase {
    // MARK: - An offer with Auto off (QA-01)

    func testOfferWithAutoOffNamesTheChargerTheDeadlineAndTheSnoozes() {
        let alert = cpOfferYoursAlert(charger: "MG-29 P3", by: "2:15 PM", snoozesLeft: 2)
        XCTAssertEqual(alert.title, "You're up at MG-29 P3")
        XCTAssertEqual(alert.body, "Accept by 2:15 PM · 2 snoozes left")
        XCTAssertEqual(alert.id, "cp.offer")
    }

    func testOneSnoozeLeftIsSingular() {
        XCTAssertEqual(cpOfferYoursAlert(charger: "MG-29 P3", by: "2:15 PM", snoozesLeft: 1).body,
                       "Accept by 2:15 PM · 1 snooze left")
    }

    func testNoSnoozesLeftIsSaid() {
        XCTAssertEqual(cpOfferYoursAlert(charger: "MG-29 P3", by: "2:15 PM", snoozesLeft: 0).body,
                       "Accept by 2:15 PM · no snoozes left")
    }

    func testAnUnknownCountIsLeftOut() {
        XCTAssertEqual(cpOfferYoursAlert(charger: "MG-29 P3", by: "2:15 PM", snoozesLeft: nil).body,
                       "Accept by 2:15 PM")
        XCTAssertEqual(cpOfferYoursAlert(charger: "MG-29 P3", by: "2:15 PM", snoozesLeft: -1).body,
                       "Accept by 2:15 PM", "a count below 0 is no count")
    }

    func testASecondOfferKeepsItsOwnId() {
        XCTAssertEqual(cpOfferYoursAlert(charger: "MG-29 P3", by: "2:15 PM", snoozesLeft: 0, second: true).id,
                       "cp.second")
    }

    func testTheAutoOnCopyIsUnchanged() {
        XCTAssertEqual(cpAlertContent(.offer, who: "MG-29 P3", by: "2:15 PM"),
                       CpAlertContent(title: "Your turn", body: "I'll accept MG-29 P3 at the deadline.", id: "cp.offer"))
    }
}
