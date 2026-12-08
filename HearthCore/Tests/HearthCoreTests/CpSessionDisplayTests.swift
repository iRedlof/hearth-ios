import Foundation
import XCTest
@testable import HearthCore
import HearthCoreTestSupport

/// What the card says when the session is gone: sign-in, and nothing kept from the last reading.
final class CpSessionDisplayTests: XCTestCase {
    private let now = CpStoreFixture.now
    private var afterDeadline: Date { now.addingTimeInterval(1_000) }

    private func store() throws -> CpStateStore {
        let value = CpStateStore(directory: try CpStoreFixture.directory(self))
        _ = try value.bootstrap(legacy: CpLegacyState(session: CpStoreFixture.session,
            location: CpStoreFixture.location, runWire: "0|0|0|7|0|||"), now: now)
        return value
    }

    /// An offer for charger 1 that runs out 300 s after `now`, with one snooze left.
    private func offer() throws -> CpObservation {
        let status = "{\"user_status\":{\"waitlist\":{\"state\":{\"state\":\"ACCEPT_PENDING\",\"token\":\"offer\",\"deviceId\":1,\"portNo\":2,\"startTimeUTC\":999,\"duration\":301},\"stations\":[{\"deviceId\":1},{\"deviceId\":2}]}}}"
        return try cpOwnedObservation(statusJson: status, inlineJson: "{\"positionInline\":1}",
            details: CpDetailEvidence(allowanceToken: "offer", allowanceJson: "{\"response\":{\"remainingSnoozeCount\":1}}"))
    }

    private func charging() throws -> CpObservation {
        let status = "{\"user_status\":{\"charging\":{\"sessionId\":42,\"state\":\"in_use\"}}}"
        return try cpOwnedObservation(statusJson: status, details: CpDetailEvidence(chargingSessionID: 42,
            chargingJson: "{\"charging_status\":{\"session_id\":42,\"energy_kwh\":3.2,\"miles_added\":11.0,\"stop_charge_supported\":true}}"))
    }

    private func observe(_ store: CpStateStore, _ observation: CpObservation) throws -> CpStoreSnapshot {
        let owner = try XCTUnwrap(store.beginRead(expected: store.snapshot(now: now).context, now: now))
        return try XCTUnwrap(store.commitObservation(owner: owner, observation: observation, observedAt: now, now: now))
    }

    /// The map host answers 401 to the next status read: ChargePoint signed the person out.
    private func signOutByChargePoint(_ store: CpStateStore) throws -> CpStoreSnapshot {
        let owner = try XCTUnwrap(store.beginRead(expected: store.snapshot(now: now).context, now: now))
        let credential = try XCTUnwrap(store.requestCredential(authority: .read(owner), purpose: .status, now: now))
        let admission = try XCTUnwrap(store.authorizeAndStart(credential: credential, purpose: .status, now: now) { _ in })
        XCTAssertTrue(try store.commitResponse(admission: admission,
            metadata: CpResponseMetadata(status: 401, host: "mc.chargepoint.com"), now: now))
        return try store.snapshot(now: now)
    }

    private func assertPlainSignIn(_ display: CpSnapshot, auto: CpAutoControl = .signin,
                                   file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(display.bigAnswer, "Sign in", file: file, line: line)
        // The reason is the bold line under "Sign in"; the helper says what signing in is for.
        XCTAssertEqual(display.unit, "Session expired", file: file, line: line)
        XCTAssertEqual(display.sub, "Sign in to join", file: file, line: line)
        XCTAssertEqual(display.actionLabel, "Sign in", file: file, line: line)
        XCTAssertEqual(display.account, "Signed out", file: file, line: line)
        XCTAssertEqual(display.autoControl, auto, file: file, line: line)
        XCTAssertFalse(display.autoOn, file: file, line: line)
        XCTAssertEqual(display.keys, [], file: file, line: line)
        XCTAssertNil(display.deadline, file: file, line: line)
        XCTAssertNil(display.goTo, file: file, line: line)
        XCTAssertNil(display.plugsFree, file: file, line: line)
        XCTAssertEqual(display.railNotes, [], file: file, line: line)
        XCTAssertEqual(display.stats, [], file: file, line: line)
        XCTAssertEqual(display.floors, [], file: file, line: line)
        XCTAssertFalse(display.working, file: file, line: line)
    }

    // MARK: - Expired: sign-in, and nothing kept from the last reading

    func testExpiredSessionWithAnOpenOfferShowsSignInNotTheOffer() throws {
        let value = try store()
        let offered = try observe(value, offer())
        XCTAssertEqual(try offered.displaySnapshot(now: now).keys.first?.command, "accept")
        assertPlainSignIn(try signOutByChargePoint(value).displaySnapshot(now: now))
    }

    func testExpiredSessionWithAnElapsedOfferShowsSignInNotTimeElapsed() throws {
        let value = try store()
        _ = try observe(value, offer())
        let display = try signOutByChargePoint(value).displaySnapshot(now: afterDeadline)
        assertPlainSignIn(display)
        XCTAssertNotEqual(display.statusDescription, "Time elapsed. Refresh to check.")
    }

    func testExpiredSessionDoesNotShowAnOldPlaceInLine() throws {
        let value = try store()
        let waiting = "{\"user_status\":{\"waitlist\":{\"state\":{\"state\":\"WAITING\"},\"stations\":[{\"deviceId\":1},{\"deviceId\":2}]}}}"
        let inLine = try observe(value, cpOwnedObservation(statusJson: waiting, inlineJson: "{\"positionInline\":1}"))
        XCTAssertEqual(try inLine.displaySnapshot(now: now).bigAnswer, "#1")
        assertPlainSignIn(try signOutByChargePoint(value).displaySnapshot(now: afterDeadline))
    }

    func testExpiredSessionDoesNotShowAnOldChargingSession() throws {
        let value = try store()
        let live = try observe(value, charging())
        XCTAssertFalse(try live.displaySnapshot(now: now).stats.isEmpty)
        let display = try signOutByChargePoint(value).displaySnapshot(now: now)
        XCTAssertEqual(display.bigAnswer, "Sign in")
        XCTAssertEqual(display.actionLabel, "Sign in")
        XCTAssertEqual(display.stats, [])
        XCTAssertEqual(display.keys, [])
        XCTAssertEqual(display.railNotes, [])
    }

    func testExpiredSessionIsNotSpokenOverByAnOlderRefusalOrFailedCheck() throws {
        let value = try store()
        let offered = try observe(value, offer())
        try value.recordFeedback(origin: XCTUnwrap(offered.renderedOrigin), feedback: .offerChanged, now: now)
        let owner = try XCTUnwrap(value.beginRead(expected: offered.context, now: now))
        _ = try XCTUnwrap(value.failRead(owner: owner, message: "No connection", now: now, kind: .network))
        let display = try signOutByChargePoint(value).displaySnapshot(now: now)
        assertPlainSignIn(display)
        XCTAssertFalse(display.stale, "Signed out is the state, not a stale reading")
    }

    func testExpiredArmedRunKeepsItsStopControl() throws {
        let value = CpStateStore(directory: try CpStoreFixture.directory(self))
        _ = try value.bootstrap(legacy: CpLegacyState(session: CpStoreFixture.session,
            location: CpStoreFixture.location, runWire: "1|0|0|7|0|||"), now: now)
        _ = try observe(value, offer())
        let display = try signOutByChargePoint(value).displaySnapshot(now: now)
        XCTAssertEqual(display.bigAnswer, "Sign in")
        XCTAssertEqual(display.keys, [])
        XCTAssertNil(display.deadline)
        XCTAssertEqual(display.autoControl, .stop, "The chosen mode stays visible and can be stopped")
    }

    func testSignedOutMappingRepeatsNothingFromTheLastReading() {
        let session = CpCharging(sessionId: 42, powerKw: 7.2, energyKwh: 3.2, minutes: 30, canStop: true,
                                 miles: 11, seconds: 1_800, vehicle: "Car", charger: "MG - 29 P3")
        let offer = CpOffer(deviceId: 1, port: 2, charger: "MG - 29 P3", untilMs: 2_000_000, startMs: 1_000_000)
        for charging in [nil, session] {
            let state = CpState(signedOut: true, account: cpAccount(hasSession: true, expired: true),
                location: CpStoreFixture.location, now: CpNow(free: 3, inUse: 4, offline: 0, stations: 7),
                waitlist: .inLine(place: 1, state: "ACCEPT_PENDING", stations: 2, offer: offer, auto: false),
                charging: charging, autoOn: true, snoozesLeft: 1)
            let display = cpSnapshot(state, email: "person@example.invalid", checkedAt: "9:41 AM", now: now)
            // Android greys the Auto pill out while a session is charging, signed in or not.
            assertPlainSignIn(display, auto: charging == nil ? .signin : .disabled)
            XCTAssertEqual(display.freeDetail, [])
        }
    }
}

/// A reading that nothing has refreshed must not go on looking current.
final class CpAgedReadingDisplayTests: XCTestCase {
    private let now = CpStoreFixture.now

    private func stored(_ status: String, inline: String? = "{\"positionInline\":1}") throws -> CpStoreSnapshot {
        let value = CpStateStore(directory: try CpStoreFixture.directory(self))
        let initial = try value.bootstrap(legacy: CpLegacyState(session: CpStoreFixture.session,
            location: CpStoreFixture.location, runWire: "0|0|0|7|0|||"), now: now)
        let owner = try XCTUnwrap(value.beginRead(expected: initial.context, now: now))
        return try XCTUnwrap(value.commitObservation(owner: owner,
            observation: cpOwnedObservation(statusJson: status, inlineJson: inline), observedAt: now, now: now))
    }

    private static let waiting = "{\"user_status\":{\"waitlist\":{\"state\":{\"state\":\"WAITING\"},\"stations\":[{\"deviceId\":1},{\"deviceId\":2}]}}}"
    private static let offer = "{\"user_status\":{\"waitlist\":{\"state\":{\"state\":\"ACCEPT_PENDING\",\"token\":\"offer\",\"deviceId\":1,\"portNo\":2,\"startTimeUTC\":999,\"duration\":301},\"stations\":[{\"deviceId\":1},{\"deviceId\":2}]}}}"

    func testAPlaceInLineIsShownWhileItIsRecent() throws {
        let inLine = try stored(Self.waiting)
        let justBefore = now.addingTimeInterval(CP_PLACE_STALE_SECONDS - 1)
        XCTAssertEqual(try inLine.displaySnapshot(now: justBefore).bigAnswer, "#1")
        XCTAssertEqual(try inLine.displaySnapshot(now: justBefore).unit, "place in line")
    }

    func testAnOldPlaceInLineIsNotRepeatedAsANumber() throws {
        let inLine = try stored(Self.waiting)
        let display = try inLine.displaySnapshot(now: now.addingTimeInterval(CP_PLACE_STALE_SECONDS))
        XCTAssertEqual(display.bigAnswer, "In line")
        XCTAssertEqual(display.unit, "")
        XCTAssertEqual(display.sub, "Last checked \(cpClockString(now))")
        XCTAssertEqual(display.keys.map(\.command), ["leave"], "Leave is re-checked when tapped, so it stays")
        XCTAssertEqual(CP_PLACE_STALE_SECONDS, 45 * 60)
    }

    func testAnOldReadingWithoutAPlaceOrWithAnOfferKeepsItsOwnWords() throws {
        let later = now.addingTimeInterval(CP_PLACE_STALE_SECONDS)
        XCTAssertEqual(try stored(Self.waiting, inline: nil).displaySnapshot(now: later).bigAnswer, "In line")
        let offered = try stored(Self.offer).displaySnapshot(now: later)
        XCTAssertEqual(offered.sub, "Time\nelapsed", "An offer that ran out says so, not 'In line'")
    }

    func testTheWidgetIsGivenTheMomentsTheSameReadingChanges() throws {
        let inLine = try stored(Self.waiting)
        XCTAssertEqual(inLine.displayChangeDates(after: now), [now.addingTimeInterval(CP_PLACE_STALE_SECONDS)])
        XCTAssertEqual(inLine.displayChangeDates(after: now.addingTimeInterval(CP_PLACE_STALE_SECONDS)), [])
        let offered = try stored(Self.offer)   // runs out at 1 300 s
        XCTAssertEqual(offered.displayChangeDates(after: now),
                       [Date(timeIntervalSince1970: 1_300), now.addingTimeInterval(CP_PLACE_STALE_SECONDS)])
        XCTAssertEqual(try offered.displaySnapshot(now: Date(timeIntervalSince1970: 1_300)).sub, "Time\nelapsed")
        XCTAssertEqual(try stored(CpScriptedTransport.idle, inline: nil).displayChangeDates(after: now), [])
    }

    // MARK: - The countdown moves between checks

    func testCountdownStepsLandOnWholeStepsBeforeTheDeadline() {
        let deadline = Date(timeIntervalSince1970: 1_300)
        let steps = cpCountdownStepDates(until: deadline, after: Date(timeIntervalSince1970: 1_000))
        XCTAssertEqual(steps.first, Date(timeIntervalSince1970: 1_015), "14:45 left")
        XCTAssertEqual(steps.last, Date(timeIntervalSince1970: 1_285), "0:15 left; the deadline itself is its own entry")
        XCTAssertEqual(steps.count, 19)
        XCTAssertEqual(steps, steps.sorted())
        // Started between steps: the first one still lands on a whole step of time left.
        XCTAssertEqual(cpCountdownStepDates(until: deadline, after: Date(timeIntervalSince1970: 1_007)).first,
                       Date(timeIntervalSince1970: 1_015))
        XCTAssertEqual(CP_COUNTDOWN_STEP_SECONDS, 15)
    }

    func testCountdownStepsAreBoundedAndNeverPastTheDeadline() {
        let start = Date(timeIntervalSince1970: 1_000)
        let far = cpCountdownStepDates(until: start.addingTimeInterval(4 * 60 * 60), after: start)
        XCTAssertEqual(far.count, CP_COUNTDOWN_MAX_STEPS)
        XCTAssertEqual(far.first, start.addingTimeInterval(CP_COUNTDOWN_STEP_SECONDS))
        XCTAssertEqual(far.last, start.addingTimeInterval(Double(CP_COUNTDOWN_MAX_STEPS) * CP_COUNTDOWN_STEP_SECONDS))
        XCTAssertEqual(cpCountdownStepDates(until: start, after: start), [])
        XCTAssertEqual(cpCountdownStepDates(until: start.addingTimeInterval(-60), after: start), [])
        XCTAssertEqual(cpCountdownStepDates(until: start.addingTimeInterval(10), after: start), [])
    }

    func testTheWidgetIsGivenAnEntryForEachCountdownStep() throws {
        let offered = try stored(Self.offer)   // runs out at 1 300 s
        let dates = try offered.timelineEntryDates(after: now)
        let steps = cpCountdownStepDates(until: Date(timeIntervalSince1970: 1_300), after: now)
        XCTAssertFalse(steps.isEmpty)
        XCTAssertEqual(dates, (steps + offered.displayChangeDates(after: now)).sorted())
        XCTAssertEqual(Set(dates).count, dates.count, "No moment twice")
        for step in steps {
            XCTAssertEqual(try offered.displaySnapshot(now: step).deadline, Date(timeIntervalSince1970: 1_300))
        }
        // Nothing counting down: only the moments the reading itself changes.
        let inLine = try stored(Self.waiting)
        XCTAssertEqual(try inLine.timelineEntryDates(after: now), inLine.displayChangeDates(after: now))
        XCTAssertEqual(try stored(CpScriptedTransport.idle, inline: nil).timelineEntryDates(after: now), [])
    }

    func testACountdownDrawnForALaterEntryStartsFromThatEntry() {
        let deadline = Date(timeIntervalSince1970: 1_300)
        let entry = Date(timeIntervalSince1970: 1_015)
        XCTAssertEqual(cpCountdownInterval(until: deadline, now: entry), entry...deadline)
        XCTAssertNil(cpCountdownInterval(until: deadline, now: deadline))
    }
}
