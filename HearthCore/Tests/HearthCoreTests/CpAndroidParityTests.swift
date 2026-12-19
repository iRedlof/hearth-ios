import Foundation
import XCTest
@testable import HearthCore
import HearthCoreTestSupport

/// The iPhone card acts as Android's `cpBeaconView` does (2026-12-08 parity review, A2–A5,
/// A9, A14–A16): the keys stay on the card while a command runs, after a deadline passes and
/// before the first reading, and the runtime, not the card, refuses a tap on a card that changed.
final class CpAndroidParityTests: XCTestCase {
    private let now = CpStoreFixture.now
    private static let location = CpLocation(name: "Main garage", address: "1 Fixture Way",
                                             deviceIds: [1, 2, 3], bounds: cpBounds(lat: 0, lon: 0))

    private func offerState(_ phase: String, untilFromNow: TimeInterval = 300, snoozes: Int? = 1,
                            autoOn: Bool = false) -> CpState {
        let until = Int64(now.addingTimeInterval(untilFromNow).timeIntervalSince1970 * 1000)
        return CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                       location: Self.location, now: nil,
                       waitlist: .inLine(place: nil, state: phase, stations: 3,
                                         offer: CpOffer(deviceId: 1, port: 1, charger: "SEA41-29 P3", untilMs: until),
                                         auto: false),
                       charging: nil, autoOn: autoOn, snoozesLeft: snoozes)
    }

    private func reading(_ state: CpState) -> CpStoredReading {
        CpStoredReading(CpProviderReading(waitlist: state.waitlist, charging: state.charging,
                                          snoozesLeft: state.snoozesLeft), observedAt: now)
    }

    private func overlays(_ state: CpState, providerActionable: Bool? = true, operationPending: Bool = false,
                          at time: Date? = nil) -> CpSnapshot {
        let time = time ?? now
        return cpApplyReadingOverlays(cpSnapshot(state, email: "driver@example.invalid", checkedAt: "9:41 AM", now: time),
                                      reading: reading(state), failure: nil, providerActionable: providerActionable,
                                      operationPending: operationPending, autoArmed: state.autoOn, signedIn: true, now: time)
    }

    // MARK: A2 — a command running

    func testRunningCommandKeepsTheKeyRow() {
        let display = overlays(offerState("ACCEPT_PENDING"), operationPending: true)
        XCTAssertEqual(display.keys.map(\.command), ["accept", "snooze"])
    }

    func testRunningJoinKeepsJoinAndJoinWithAuto() {
        let idle = CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                           location: Self.location, now: CpNow(free: 2, inUse: 1, offline: 0, stations: 3),
                           waitlist: .notQueued, charging: nil, autoOn: false)
        let display = overlays(idle, operationPending: true)
        XCTAssertEqual(display.actionLabel, "Join")
        XCTAssertTrue(display.offersJoinWithAuto)
    }

    // MARK: A4 — the provider's answer can't be acted on

    func testUnactionableReadingKeepsItsKeysForTheRuntimeToRefuse() {
        let display = overlays(offerState("ACCEPT_PENDING"), providerActionable: false)
        XCTAssertEqual(display.keys.map(\.command), ["accept", "snooze"])
        XCTAssertEqual(display.autoControl, .resume)
    }

    // MARK: A3 — the deadline passed

    func testElapsedOfferHeldAndSnoozeOfferOpenAppAndLeave() {
        for phase in ["ACCEPT_PENDING", "PENDING_PLUG_IN", "PASS"] {
            let display = overlays(offerState(phase, untilFromNow: -60))
            XCTAssertEqual(display.keys, [CpKey(command: "open", label: cpOpenAppKeyLabel),
                                          CpKey(command: "leave", label: "Leave")], phase)
            XCTAssertNil(display.deadline, phase)
            XCTAssertNil(display.goTo, phase)
            XCTAssertEqual(display.bigAnswer, "—", phase)
            // Android's elapsed rail: ChargePoint's state word, the dash, then "Time elapsed".
            XCTAssertEqual(display.railHeadline, ["ACCEPT_PENDING": "You're up", "PENDING_PLUG_IN": "On hold",
                                                  "PASS": "Snoozed"][phase], phase)
            XCTAssertEqual(display.sub, "Time elapsed", phase)
            // Android's pill does not look at the clock: it still resumes a paused run.
            XCTAssertEqual(display.autoControl, .resume, phase)
        }
    }

    /// QA-65 (stage 28): Android clears the body only for the TIMED queue states (`timedQueue`:
    /// ACCEPT_PENDING, held, PASS; ChargePointBeaconModel.kt:53-54). Every other state with a time
    /// keeps its body when the time passes: an overdue card keeps "Move your car", its charger and
    /// "Move by …". Each phase, before and after its time.
    func testOnlyTheTimedQueueStatesClearWhenTheirTimePasses() {
        let timed: Set = ["ACCEPT_PENDING", "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN", "PASS"]
        for phase in ["ACCEPT_PENDING", "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN", "PASS",
                      "CHARGING_FAULT", "DIB_PLUG_OUT", "PENDING_PLUG_OUT", "OVER_STAYED"] {
            for untilFromNow in [300.0, -60.0] {
                let state = offerState(phase, untilFromNow: untilFromNow)
                let drawn = cpSnapshot(state, email: "driver@example.invalid", checkedAt: "9:41 AM", now: now)
                let display = overlays(state)
                let label = "\(phase) \(untilFromNow > 0 ? "before" : "after") its time"
                if timed.contains(phase), untilFromNow < 0 {
                    XCTAssertEqual(display.bigAnswer, "—", label)
                    XCTAssertEqual(display.sub, cpTimeElapsedLine, label)
                } else {
                    XCTAssertEqual(display.bigAnswer, drawn.bigAnswer, label)
                    XCTAssertEqual(display.unit, drawn.unit, label)
                    XCTAssertEqual(display.sub, drawn.sub, label)
                    XCTAssertEqual(display.deadline, drawn.deadline, label)
                    XCTAssertEqual(display.keys, drawn.keys, label)
                    XCTAssertEqual(display.railHeadline, drawn.railHeadline, label)
                    XCTAssertNotEqual(display.sub, cpTimeElapsedLine, label)
                }
            }
        }
    }

    // MARK: A1 — a failed check on a timed rail

    func testAFailedCheckOnAnOfferKeepsItsKeysAndWrapsItsReason() {
        let state = offerState("ACCEPT_PENDING")
        let display = cpApplyReadingOverlays(cpSnapshot(state, email: nil, checkedAt: "9:41 AM", now: now),
            reading: reading(state), failure: CpStateFailure(message: "No connection", attemptedAt: now, kind: .network),
            providerActionable: true, operationPending: false, autoArmed: false, signedIn: true, now: now)
        XCTAssertTrue(display.stale)
        XCTAssertEqual(display.keys.map(\.command), ["accept", "snooze"])
        XCTAssertFalse(display.subIsDeadline, "the reason is not drawn as a deadline")
    }

    // MARK: A15 — Accept while Auto is on

    func testAcceptReadsAcceptNowWhileAutoIsOn() {
        let auto = cpSnapshot(offerState("ACCEPT_PENDING", autoOn: true), email: nil, checkedAt: "", now: now)
        XCTAssertEqual(auto.keys.first, CpKey(command: "accept", label: "Accept now"))
        let manual = cpSnapshot(offerState("ACCEPT_PENDING"), email: nil, checkedAt: "", now: now)
        XCTAssertEqual(manual.keys.first, CpKey(command: "accept", label: "Accept"))
    }

    // MARK: A14 — charging, but the session expired

    func testExpiredSessionWhileChargingOffersSignInAndOpenApp() {
        let state = CpState(signedOut: true, account: cpAccount(hasSession: true, expired: true),
                            location: Self.location, now: nil, waitlist: .notQueued,
                            charging: CpCharging(sessionId: 9, powerKw: 6.6, energyKwh: 7.4, minutes: 65, canStop: true),
                            autoOn: false)
        let display = cpSnapshot(state, email: nil, checkedAt: "", now: now)
        XCTAssertEqual(display.actionLabel, "Sign in")
        XCTAssertTrue(display.showOpen, "Sign in to ChargePoint beside Open app")
        let idle = CpState(signedOut: true, account: cpAccount(hasSession: true, expired: true),
                           location: Self.location, now: nil, waitlist: .notQueued, charging: nil, autoOn: false)
        XCTAssertFalse(cpSnapshot(idle, email: nil, checkedAt: "", now: now).showOpen)
    }

    // MARK: Store-backed

    private func store(runWire: String = "0|0|0|7|0|||") throws -> CpStateStore {
        let value = CpStateStore(directory: try CpStoreFixture.directory(self))
        _ = try value.bootstrap(legacy: CpLegacyState(session: CpStoreFixture.session,
            location: CpStoreFixture.location, runWire: runWire), now: now)
        return value
    }

    private func observation(_ phase: String, allowance: Int? = 1) throws -> CpObservation {
        let state: [String: Any] = ["state": phase, "token": "private-offer", "deviceId": 1, "portNo": 2,
                                    "startTimeUTC": 999, "duration": 301]
        let raw = String(decoding: try JSONSerialization.data(withJSONObject:
            ["user_status": ["waitlist": ["state": state, "stations": [["deviceId": 1], ["deviceId": 2]]]]]), as: UTF8.self)
        return try cpOwnedObservation(statusJson: raw,
            details: CpDetailEvidence(allowanceToken: allowance == nil ? nil : "private-offer",
                allowanceJson: allowance.map { "{\"response\":{\"remainingSnoozeCount\":\($0)}}" }))
    }

    private func observed(_ store: CpStateStore, _ value: CpObservation) throws -> CpStoreSnapshot {
        let owner = try XCTUnwrap(store.beginRead(expected: store.snapshot(now: now).context, now: now))
        return try XCTUnwrap(store.commitObservation(owner: owner, observation: value, observedAt: now, now: now))
    }

    private func claimed(_ result: CpClaimResult) throws -> CpOperationOwner {
        guard case let .claimed(owner) = result else { XCTFail("not claimed: \(result)"); throw CpFeedback.detailsChanged }
        return owner
    }

    func testRunningAcceptSaysSoOnItsKeyAndDimsTheRest() throws {
        let value = try store()
        let initial = try observed(value, observation("ACCEPT_PENDING"))
        _ = try claimed(value.claim(origin: XCTUnwrap(initial.renderedOrigin), action: .accept, now: now))
        let display = try value.snapshot(now: now).displaySnapshot(now: now)
        XCTAssertTrue(display.working)
        XCTAssertEqual(display.keys, [CpKey(command: "accept", label: "Accepting…"), CpKey(command: "snooze", label: "Snooze")])
    }

    func testConfiguredBeforeTheFirstReadingOffersJoinAndJoinWithAuto() throws {
        let display = try store().snapshot(now: now).displaySnapshot(now: now)
        XCTAssertEqual(display.actionLabel, "Join")
        XCTAssertEqual(display.autoControl, .join)
        XCTAssertTrue(display.offersJoinWithAuto)
    }

    func testFailedAutoSnoozePutsSnoozeNowFirst() throws {
        // Auto is on and its snooze of this very hold failed (`parkAutomaticFailure`).
        let deadline = 1_300_000
        let value = try store(runWire: "1|0|0|7|0|PENDING_PLUG_IN|\(deadline)|No automatic retry · Use a current manual action")
        let snapshot = try observed(value, observation("PENDING_PLUG_IN"))
        XCTAssertEqual(snapshot.reading.flatMap {
            if case .inLine(_, _, _, let offer?, _) = $0.provider.waitlist { return offer.untilMs } else { return nil }
        }, Int64(deadline))
        let display = try snapshot.displaySnapshot(now: now)
        XCTAssertEqual(display.keys, [CpKey(command: "snooze", label: "Snooze now"),
                                      CpKey(command: "open", label: cpOpenAppKeyLabel)])
    }

    // MARK: A9 — Snooze for 10, 30 or 60 minutes

    func testManualSnoozeSendsTheChosenLength() throws {
        let value = try store()
        let initial = try observed(value, observation("ACCEPT_PENDING"))
        let evidence = try observation("ACCEPT_PENDING")
        let owner = try claimed(value.claim(origin: XCTUnwrap(initial.renderedOrigin), action: .snooze,
                                            snoozeSeconds: 600, now: now))
        XCTAssertTrue(try value.validatePreflight(owner: owner, observation: evidence, now: now))
        let credential = try XCTUnwrap(value.requestCredential(authority: .operation(owner), purpose: .mutation(.snooze), now: now))
        let request = try cpOwnedRequest(credential, purpose: .mutation(.snooze))
        XCTAssertEqual(String(decoding: request.httpBody ?? Data(), as: UTF8.self), "snoozeTime=600")
    }

    func testSnoozeWithoutAChosenLengthKeepsTheHour() throws {
        let value = try store()
        let initial = try observed(value, observation("ACCEPT_PENDING"))
        let owner = try claimed(value.claim(origin: XCTUnwrap(initial.renderedOrigin), action: .snooze, now: now))
        XCTAssertTrue(try value.validatePreflight(owner: owner, observation: observation("ACCEPT_PENDING"), now: now))
        let credential = try XCTUnwrap(value.requestCredential(authority: .operation(owner), purpose: .mutation(.snooze), now: now))
        let request = try cpOwnedRequest(credential, purpose: .mutation(.snooze))
        XCTAssertEqual(String(decoding: request.httpBody ?? Data(), as: UTF8.self), "snoozeTime=\(CP_AUTO_SNOOZE_SECONDS)")
    }

    func testOnlyChargePointsOwnSnoozeLengthsAreTaken() throws {
        for seconds in [0, 900, 7200, -600] {
            let value = try store()
            let initial = try observed(value, observation("ACCEPT_PENDING"))
            XCTAssertEqual(try value.claim(origin: XCTUnwrap(initial.renderedOrigin), action: .snooze,
                                           snoozeSeconds: seconds, now: now), .rejected(.detailsChanged), "\(seconds)")
        }
        XCTAssertEqual(CP_SNOOZE_CHOICE_MINUTES, [10, 30, 60])
    }

    func testALengthIsOnlyForASnooze() throws {
        let value = try store()
        let initial = try observed(value, observation("ACCEPT_PENDING"))
        XCTAssertEqual(try value.claim(origin: XCTUnwrap(initial.renderedOrigin), action: .accept,
                                       snoozeSeconds: 600, now: now), .rejected(.detailsChanged))
    }
}
