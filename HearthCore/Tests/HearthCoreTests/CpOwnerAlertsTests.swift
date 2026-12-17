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

    // MARK: - An offer that ran out with Auto off (QA-10)

    func testAnOfferThatRanOutSaysTheLineIsLost() {
        let alert = cpOfferRanOutAlert(site: "Work garage")
        XCTAssertEqual(alert.title, "Offer ran out")
        XCTAssertEqual(alert.body, "You're out of the line at Work garage.")
        XCTAssertEqual(alert.id, "cp.offerRanOut")
    }

    func testWithNoSiteItSaysTheLineOnly() {
        XCTAssertEqual(cpOfferRanOutAlert(site: nil).body, "You're out of the line.")
        XCTAssertEqual(cpOfferRanOutAlert(site: " ").body, "You're out of the line.")
    }

    // MARK: - Charging done (QA-07)

    func testChargingDoneNamesTheMoveByTime() {
        let alert = cpChargingDoneAlert(moveBy: "6:40 PM")
        XCTAssertEqual(alert.title, "Charging done")
        XCTAssertEqual(alert.body, "Move your car by 6:40 PM")
        XCTAssertEqual(alert.id, "cp.doneCharging")
    }

    func testChargingDoneWithNoMoveByAsksToFreeTheCharger() {
        XCTAssertEqual(cpChargingDoneAlert(moveBy: nil).body, "Move your car to free the charger.")
    }

    // MARK: - Drive now, one alert in place (2026-12-17)

    func testDriveNowNamesTheChargerAndThePlugInTime() {
        let alert = cpDriveNowAlert(charger: "MG-29", by: "11:04 AM", noSnoozesLeft: false)
        XCTAssertEqual(alert.title, "Drive now · MG-29")
        XCTAssertEqual(alert.body, "Spot held · plug in by 11:04 AM")
        XCTAssertEqual(alert.id, "cp.accepted", "in place of the accept's alert")
    }

    func testDriveNowSaysNoSnoozesLeftOnlyWhenThatIsWhy() {
        XCTAssertEqual(cpDriveNowAlert(charger: "MG-29", by: "11:04 AM", noSnoozesLeft: true).body,
                       "Spot held · plug in by 11:04 AM · no snoozes left")
    }

    // MARK: - An offer missed with Auto off, still in line (2026-12-17)

    func testAnOfferMissedInLineSaysThePlaceIsKept() {
        let alert = cpOfferMissedAlert(site: "Work garage")
        XCTAssertEqual(alert.title, "Offer missed")
        XCTAssertEqual(alert.body, "You're still in line at Work garage.")
        XCTAssertEqual(alert.id, "cp.missedOffer")
        XCTAssertEqual(cpOfferMissedAlert(site: nil).body, "You're still in line.")
    }

    // MARK: - Charging finished, plug state unknown (2026-12-17)

    func testChargingFinishedNamesTheChargerWithNoMoveLine() {
        let alert = cpChargingFinishedAlert(charger: "MG-29")
        XCTAssertEqual(alert.title, "Charging done")
        XCTAssertEqual(alert.body, "Charging finished at MG-29.")
        XCTAssertEqual(alert.id, "cp.doneCharging")
    }
}
