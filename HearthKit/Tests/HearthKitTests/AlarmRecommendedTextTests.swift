import XCTest
@testable import HearthKit

/// The wording both apps share on the Alarm card: an action's progress and failure on the pressed
/// key, the rail's one-line detail, and the front-door row's last-known and missing-entity lines.
final class AlarmRecommendedTextTests: XCTestCase {
    private let started = Date(timeIntervalSince1970: 100)

    private func snapshot(error: String? = nil) -> AlarmSnapshot {
        var snap = AlarmSnapshot.sample
        snap.entityID = "alarm_control_panel.home"; snap.lockID = "lock.front"
        snap.doorError = error
        return snap
    }

    private func applying(_ action: String, entity: String = "alarm_control_panel.home",
                          error: String? = nil) -> AlarmSnapshot {
        alarmApplyingOperation(snapshot(), AlarmOperation(entityID: entity, action: action,
                                                          startedAt: started, error: error))
    }

    func testPendingActionShowsWorkingOnThePressedKeyOnlyAndKeepsTheRailLine() {
        let pending = applying("armHome")
        XCTAssertEqual(pending.alarmKeyTitle(for: "armHome"), "Working…")
        XCTAssertNil(pending.alarmKeyTitle(for: "armAway"))
        XCTAssertNil(pending.alarmKeyTitle(for: "unlock"))
        XCTAssertFalse(pending.operationFailed)
        XCTAssertEqual(pending.railDetail, "Disarmed at 7:00 AM")
    }

    func testFailedActionSaysWhatFailedAndOffersTryAgain() {
        let failed = applying("armAway", error: "Service rejected: check Home Assistant")
        XCTAssertTrue(failed.operationFailed)
        XCTAssertEqual(failed.alarmKeyTitle(for: "armAway"), "Try again")
        XCTAssertNil(failed.alarmKeyTitle(for: "armHome"))
        XCTAssertEqual(failed.railDetail, "Didn't arm")
        let door = applying("unlock", entity: "lock.front", error: "Service rejected: check Home Assistant")
        XCTAssertEqual(door.railDetail, "Didn't unlock")
        XCTAssertEqual(door.alarmKeyTitle(for: "unlock"), "Try again")
    }

    func testFailureWordsNameTheAction() {
        XCTAssertEqual(alarmFailureWord("armHome"), "Didn't arm")
        XCTAssertEqual(alarmFailureWord("armNight"), "Didn't arm")
        XCTAssertEqual(alarmFailureWord("disarm"), "Didn't disarm")
        XCTAssertEqual(alarmFailureWord("lock"), "Didn't lock")
        XCTAssertEqual(alarmFailureWord("unknown"), "Didn't update")
    }

    func testNoOperationLeavesEveryKeyItsOwnLabel() {
        let snap = snapshot()
        XCTAssertNil(snap.alarmKeyTitle(for: "armHome"))
        XCTAssertFalse(snap.operationFailed)
        XCTAssertEqual(snap.railDetail, "Disarmed at 7:00 AM")
    }

    func testRailSaysOldDataInOneLine() {
        XCTAssertEqual(beaconRailDetail("Last known · Refresh to check\nlast checked 9:30 AM"), "Not checked recently")
    }

    func testLastKnownDoorSaysSoBesideItsTime() {
        var snap = snapshot(error: "Can't reach Home Assistant")
        snap.doorStale = true; snap.doorSince = "Last checked 9:41 AM"
        XCTAssertFalse(snap.doorMissing)
        XCTAssertEqual(snap.doorStatusWord, "Locked")
        XCTAssertEqual(snap.doorDetailLine, "Last known · 9:41 AM")
    }

    func testLiveDoorKeepsItsSinceLine() {
        XCTAssertEqual(snapshot().doorDetailLine, "since 7:44 PM")
        var none = snapshot(); none.doorSince = nil
        XCTAssertNil(none.doorDetailLine)
    }

    func testMissingDoorSaysNotFoundAndWhereToFixIt() {
        var snap = snapshot(error: "Not found: check the entity")
        snap.doorStale = true; snap.doorSince = "Last checked 9:41 AM"
        XCTAssertTrue(snap.doorMissing)
        XCTAssertEqual(snap.doorStatusWord, "Not found")
        XCTAssertEqual(snap.doorDetailLine, "Pick another in Settings")
    }

    func testCompactRowUsesTheSameLinesAsTheSingleRow() {
        var missing = snapshot(error: "Not found: check the entity")
        missing.doorStale = true; missing.doorSince = "Last checked 9:41 AM"
        XCTAssertEqual(missing.doorCompactStatusLines, ["Not found · Pick another in Settings", "Not found"])
        var stale = snapshot(error: "Can't reach Home Assistant")
        stale.doorStale = true; stale.doorSince = "Last checked 9:41 AM"
        XCTAssertEqual(stale.doorCompactStatusLines,
                       ["Locked · Last known · 9:41 AM", "Locked · Last known", "Locked"])
        XCTAssertEqual(snapshot().doorCompactStatusLines,
                       ["Locked · since 7:44 PM", "Locked · 7:44 PM", "Locked"])
        var none = snapshot(); none.doorSince = nil
        XCTAssertEqual(none.doorCompactStatusLines, ["Locked"])
    }

    func testSignedOutDoorIsNotMissing() {
        XCTAssertFalse(snapshot(error: "Signed out: sign in again").doorMissing)
    }
}
