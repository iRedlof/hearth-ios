import Foundation
import XCTest
@testable import HearthCore

/// The Dynamic Island's words (Option A, "Timer"): the bottom line's lead and aside, the trailing
/// label, and whether something is due (the compact mark's colour).
final class CpLiveIslandContentTests: XCTestCase {
    private let deadline = Date(timeIntervalSince1970: 1_800_000_000)

    private func content(_ phase: CpLivePhase, word: String, deadline: Date? = nil, level: String? = "P3",
                         charger: String? = "SEA41-27", snoozes: Int? = 1, place: Int? = nil,
                         kwh: Double? = nil) -> CpLiveContent {
        CpLiveContent(phase: phase, word: word, place: place, chargers: 43, deadline: deadline, level: level,
                      charger: charger, site: "Amazon Day 1", snoozesLeft: snoozes, kwh: kwh, autoOn: true)
    }

    func testYourTurnLeadKeepsTheSnoozeAllowance() throws {
        let c = content(.offer, word: "You're up", deadline: deadline)
        let by = try XCTUnwrap(c.byLine)
        XCTAssertEqual(c.islandLead, "to accept · \(by) · 1 snooze left")
        XCTAssertEqual(c.islandAside, "SEA41-27")
        XCTAssertEqual(c.islandValueLabel, "Go to level")
        XCTAssertTrue(c.isDue)
    }

    func testOnHoldLeadKeepsTheSnoozeAllowance() throws {
        let c = content(.held, word: "On hold", deadline: deadline)
        let by = try XCTUnwrap(c.byLine)
        XCTAssertEqual(c.islandLead, "to plug in · \(by) · 1 snooze left")
        XCTAssertEqual(c.islandAside, "SEA41-27")
        XCTAssertTrue(c.isDue)
    }

    func testOnHoldWithoutAConfirmedAllowanceSaysToCheck() throws {
        let c = content(.held, word: "On hold", deadline: deadline, snoozes: nil)
        let by = try XCTUnwrap(c.byLine)
        XCTAssertEqual(c.islandLead, "to plug in · \(by) · Check snoozes")
    }

    func testYourTurnWithNoSnoozesLeftSaysSo() throws {
        let c = content(.offer, word: "You're up", deadline: deadline, snoozes: 0)
        XCTAssertTrue(c.islandLead.hasSuffix(" · No snoozes left"))
    }

    func testSnoozedNamesTheClockAndKeepsThePlace() {
        let c = content(.snoozed, word: "Snoozed", deadline: deadline, level: nil, charger: nil, snoozes: 0)
        // The count is known once the pass is spent (the brain's `passSpent`): it is said.
        XCTAssertEqual(c.islandLead, "0 snoozes left · Place kept")
        let unknown = content(.snoozed, word: "Snoozed", deadline: deadline, level: nil, charger: nil, snoozes: nil)
        XCTAssertEqual(unknown.islandLead, "snooze left · Place kept", "no count: the clock's word, as before")
        XCTAssertEqual(c.islandAside, "Amazon Day 1")
        XCTAssertEqual(c.islandValueLabel, "Back in line at")
        XCTAssertFalse(c.isDue)
    }

    func testInLineWaitsAndCountsTheChargers() {
        let c = content(.inLine, word: "In line", level: nil, charger: nil, place: 1)
        XCTAssertEqual(c.islandLead, "Waiting for a charger")
        XCTAssertEqual(c.islandAside, "Amazon Day 1")
        XCTAssertEqual(c.islandValueLabel, "Chargers")
        XCTAssertFalse(c.isDue)
    }

    func testChargingNamesTheEnergyAndTheCharger() {
        let c = content(.charging, word: "Charging", snoozes: nil, kwh: 17.4)
        XCTAssertEqual(c.islandLead, "kWh added")
        XCTAssertEqual(c.islandAside, "SEA41-27")
        XCTAssertEqual(c.islandValueLabel, "Charging at")
        XCTAssertFalse(c.isDue)
    }

    func testChargingWithoutAReadingFallsBackToTheWord() {
        let c = content(.charging, word: "Charging", snoozes: nil)
        XCTAssertEqual(c.islandLead, "Charging")
    }

    func testCompleteIsDueAndHasNoSnoozeNote() throws {
        let c = content(.done, word: "Complete", deadline: deadline)
        let by = try XCTUnwrap(c.byLine)
        XCTAssertEqual(c.islandLead, "to move · \(by)")
        XCTAssertEqual(c.islandValueLabel, "Complete")
        XCTAssertTrue(c.isDue)
    }

    /// Without a level the charger is the trailing hero; the aside falls back to the site
    /// instead of repeating it.
    func testWithoutALevelTheAsideDoesNotRepeatTheCharger() {
        let c = content(.offer, word: "You're up", deadline: deadline, level: nil)
        XCTAssertEqual(c.bodyHero, "SEA41-27")
        XCTAssertEqual(c.islandAside, "Amazon Day 1")
    }

    func testNothingIsDueOnlyWhileWaitingOrCharging() {
        let due = CpLivePhase.allCases.filter { content($0, word: "x", deadline: deadline).isDue }
        XCTAssertEqual(Set(due), [.offer, .held, .done])
    }
}
