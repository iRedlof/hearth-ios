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

    /// QA-65 (stage 28) and ruling F-86a, on the DRAWN snapshot (after the overlays), for each of
    /// the 8 phases with a time, before it, at it (`untilMs == now`) and after it:
    /// - the elapsed treatment (body "—", "Time elapsed", no clock, Open app + Leave) is for the
    ///   timed states only: ACCEPT_PENDING, held, PASS, and the fault / plug-out prompts with a
    ///   deadline, whose Keep charging / I'm done the rules refuse once `deadlineMs <= now`;
    /// - F-86b (no capture says what `untilMs` means for the move states): OVER_STAYED reads
    ///   "Overdue / Now / Past move-by" before and after `untilMs`, never a time; PENDING_PLUG_OUT
    ///   reads its "By <untilMs>" before it, and after it keeps the move body (charger) with
    ///   "Past move-by", no time and no clock.
    private static let elapsing: Set = ["ACCEPT_PENDING", "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN", "PASS",
                                        "CHARGING_FAULT", "DIB_PLUG_OUT"]
    private static let moving: Set = ["PENDING_PLUG_OUT", "OVER_STAYED"]
    /// The drawn keys once past the time, with no session (F-86c): the fault / plug-out prompts
    /// offer Open app ONLY (nothing says ChargePoint takes a leave there); the timed queue states
    /// Open app + Leave.
    private static func expiredKeys(_ phase: String) -> [CpKey] {
        ["CHARGING_FAULT", "DIB_PLUG_OUT"].contains(phase) ? [CpKey(command: "open", label: cpOpenAppKeyLabel)] : cpElapsedKeys
    }
    private static let timedPhases = ["ACCEPT_PENDING", "PENDING_PLUG_IN", "DIB_PENDING_PLUG_IN", "PASS",
                                      "CHARGING_FAULT", "DIB_PLUG_OUT", "PENDING_PLUG_OUT", "OVER_STAYED"]

    private func drawn(_ state: CpState, providerActionable: Bool?, failure: CpStateFailure? = nil) -> CpSnapshot {
        cpApplyReadingOverlays(cpSnapshot(state, email: "driver@example.invalid", checkedAt: "9:41 AM", now: now),
                               reading: reading(state), failure: failure, providerActionable: providerActionable,
                               operationPending: false, autoArmed: state.autoOn, signedIn: true, now: now)
    }

    func testEachTimedPhaseBeforeAtAndAfterItsTime() {
        for phase in Self.timedPhases {
            for untilFromNow in [300.0, 0, -60] {
                let state = offerState(phase, untilFromNow: untilFromNow)
                let until = now.addingTimeInterval(untilFromNow)
                let past = untilFromNow <= 0 // `untilMs == now` is past: the rules refuse at it too
                let label = "\(phase) \(untilFromNow > 0 ? "before" : untilFromNow == 0 ? "at" : "after") its time"
                let display = drawn(state, providerActionable: true)
                if phase == "OVER_STAYED" {
                    // Before and after `untilMs` alike: no switch at it, no time shown.
                    XCTAssertEqual(display.railHeadline, "Overdue", label)
                    XCTAssertEqual(display.clockText, "Now", label)
                    XCTAssertEqual(display.sub, "Past move-by", label)
                    XCTAssertEqual(display.bigAnswer, "Move your car", label)
                    XCTAssertEqual(display.keys.map(\.command), ["open"], label)
                    XCTAssertFalse(display.sub.contains(cpClockString(until)), label)
                } else if !past {
                    XCTAssertEqual(display.deadline, until, label)
                    XCTAssertNotEqual(display.sub, cpTimeElapsedLine, label)
                    XCTAssertNotEqual(display.bigAnswer, "—", label)
                    if phase == "PENDING_PLUG_OUT" { XCTAssertTrue(display.sub.hasSuffix(cpClockString(until)), label) }
                } else if Self.elapsing.contains(phase) {
                    XCTAssertEqual(display.bigAnswer, "—", label)
                    XCTAssertEqual(display.sub, cpTimeElapsedLine, label)
                    XCTAssertNil(display.deadline, "no clock: \(label)")
                    XCTAssertEqual(display.keys, Self.expiredKeys(phase), label)
                } else {
                    // PENDING_PLUG_OUT past `untilMs`: the move body, no time, no clock.
                    XCTAssertEqual(display.sub, "Past move-by", label)
                    XCTAssertEqual(display.railHeadline, "Complete", label)
                    XCTAssertEqual(display.bigAnswer, "Done charging", label)
                    XCTAssertEqual(display.goTo, "SEA41-29 P3", "the charger stays: \(label)")
                    XCTAssertNil(display.deadline, "no clock: \(label)")
                    XCTAssertNil(display.clockText, label)
                    XCTAssertFalse(display.sub.contains(cpClockString(until)), label)
                    XCTAssertEqual(display.keys.map(\.command), ["open"], label)
                }
                // Never a key the rules will refuse once the time is past.
                if past, ["CHARGING_FAULT", "DIB_PLUG_OUT"].contains(phase) {
                    XCTAssertFalse(display.keys.contains { ["still", "done"].contains($0.command) }, label)
                }
            }
        }
    }

    /// With no provider answer (`providerActionable: nil`) the overlay does not run: the snapshot
    /// itself still never offers refused keys past the time, and keeps the move body.
    func testWithNoProviderAnswerTheSnapshotItselfFollowsTheRule() {
        for phase in Self.timedPhases {
            let state = offerState(phase, untilFromNow: -60)
            let display = drawn(state, providerActionable: nil)
            // OVER_STAYED keeps its deadline so "Now" is still drawn (F-86b); the rest drop it.
            if phase == "OVER_STAYED" { XCTAssertNotNil(display.deadline, phase) } else { XCTAssertNil(display.deadline, phase) }
            if ["CHARGING_FAULT", "DIB_PLUG_OUT", "ACCEPT_PENDING"].contains(phase) {
                XCTAssertEqual(display.keys, Self.expiredKeys(phase), phase)
            }
            if Self.moving.contains(phase) {
                XCTAssertEqual(display.sub, "Past move-by", phase)
                XCTAssertEqual(display.railHeadline, phase == "OVER_STAYED" ? "Overdue" : "Complete", phase)
            } else {
                XCTAssertEqual(display.sub, "Time elapsed · Refresh to check", phase)
            }
        }
    }

    /// F-86b, as DRAWN: `CpBeaconView` draws `clockText` only while `deadline` is set, so OVER_STAYED
    /// keeps both past `untilMs`: every field that decides what is drawn is the same before and after.
    func testOverstayedIsDrawnTheSameBeforeAndAfterItsTime() {
        for actionable in [true, nil] as [Bool?] {
            let before = drawn(offerState("OVER_STAYED", untilFromNow: 300), providerActionable: actionable)
            // (CpStoreFixture.now is ~940 s after the epoch: -600 keeps `untilMs` above 0.)
            for untilFromNow in [0.0, -60, -600] {
                let after = drawn(offerState("OVER_STAYED", untilFromNow: untilFromNow), providerActionable: actionable)
                let label = "OVER_STAYED \(untilFromNow) s, actionable=\(String(describing: actionable))"
                XCTAssertNotNil(before.deadline, label)
                XCTAssertNotNil(after.deadline, "the view draws clockText only with a deadline: \(label)")
                XCTAssertEqual(after.clockText, "Now", label)
                XCTAssertEqual(after.clockText, before.clockText, label)
                XCTAssertEqual(after.railHeadline, before.railHeadline, label)
                XCTAssertEqual(after.bigAnswer, before.bigAnswer, label)
                XCTAssertEqual(after.unit, before.unit, label)
                XCTAssertEqual(after.sub, before.sub, label)
                XCTAssertEqual(after.subIsDeadline, before.subIsDeadline, label)
                XCTAssertEqual(after.keys, before.keys, label)
                XCTAssertEqual(after.goTo, before.goTo, label)
                XCTAssertEqual(after.railNotes, before.railNotes, label)
                XCTAssertEqual(after.stale, before.stale, label)
            }
        }
    }

    /// An offer with a charging SESSION open, past its time: the session's own key stays (Leave
    /// needs no session, so it would be refused).
    func testAnExpiredOfferWithASessionKeepsTheSessionsKey() {
        for canStop in [true, false] {
            let charging = CpCharging(sessionId: 7, powerKw: 6.6, energyKwh: 3, minutes: 30, canStop: canStop,
                                      miles: nil, seconds: 1800, vehicle: nil, charger: "SEA41-29 P3")
            let base = offerState("ACCEPT_PENDING", untilFromNow: -60)
            let state = CpState(signedOut: false, account: base.account, location: base.location, now: nil,
                                waitlist: base.waitlist, charging: charging, autoOn: false, snoozesLeft: 1)
            for actionable in [true, nil] as [Bool?] {
                let display = drawn(state, providerActionable: actionable)
                let label = "canStop=\(canStop) actionable=\(String(describing: actionable))"
                XCTAssertEqual(display.keys.map(\.command), [canStop ? "stop" : "open"], label)
            }
        }
    }

    /// An offer whose deadline can't be read offers "Check again". With a charging session open its
    /// second key is the session's (Stop, or Open app), never a refused Leave.
    func testAnUnknownDeadlineOfferWithASessionKeepsTheSessionsKey() {
        let base = offerState("ACCEPT_PENDING", untilFromNow: 300)
        let unknown: CpWaitlist = .inLine(place: nil, state: "ACCEPT_PENDING", stations: 3,
                                          offer: CpOffer(deviceId: 1, port: 1, charger: "SEA41-29 P3", untilMs: 0), auto: false)
        for canStop in [true, false] as [Bool?] {
            let charging = canStop.map {
                CpCharging(sessionId: 7, powerKw: 6.6, energyKwh: 3, minutes: 30, canStop: $0, miles: nil, seconds: 1800,
                           vehicle: nil, charger: "SEA41-29 P3")
            }
            let state = CpState(signedOut: false, account: base.account, location: base.location, now: nil,
                                waitlist: unknown, charging: charging, autoOn: false, snoozesLeft: 1)
            let keys = cpSnapshot(state, email: nil, checkedAt: "9:41 AM", now: now).keys.map(\.command)
            XCTAssertEqual(keys, [cpCheckAgainCommand, canStop == true ? "stop" : "open"], "canStop=\(String(describing: canStop))")
        }
        let none = CpState(signedOut: false, account: base.account, location: base.location, now: nil,
                           waitlist: unknown, charging: nil, autoOn: false, snoozesLeft: 1)
        XCTAssertEqual(cpSnapshot(none, email: nil, checkedAt: "9:41 AM", now: now).keys.map(\.command),
                       [cpCheckAgainCommand, "leave"], "no session: Check again + Leave, as before")
    }

    /// A fault or plug-out question with a charging SESSION open, past its time: the session's own
    /// key (Stop, or Open app) stays. Leave needs no session (`cpPermits`), so it would be refused.
    func testAFaultWithASessionPastItsTimeKeepsTheSessionsKeys() {
        for canStop in [true, false] {
            for phase in ["CHARGING_FAULT", "DIB_PLUG_OUT"] {
                let charging = CpCharging(sessionId: 7, powerKw: 0, energyKwh: 3, minutes: 30, canStop: canStop,
                                          miles: nil, seconds: 1800, vehicle: nil, charger: "SEA41-29 P3")
                let base = offerState(phase, untilFromNow: -60)
                let state = CpState(signedOut: false, account: base.account, location: base.location, now: nil,
                                    waitlist: base.waitlist, charging: charging, autoOn: false, snoozesLeft: 1)
                for actionable in [true, nil] as [Bool?] {
                    let display = drawn(state, providerActionable: actionable)
                    let label = "\(phase) session canStop=\(canStop) actionable=\(String(describing: actionable))"
                    XCTAssertEqual(display.keys.map(\.command), [canStop ? "stop" : "open"], label)
                    XCTAssertFalse(display.keys.contains { $0.command == "leave" }, label)
                }
            }
        }
    }

    /// A failed check on an expired reading: the timed states still read as elapsed; the move
    /// states show the reason in place of "Move by …" (it is not drawn as a deadline).
    func testAFailureCombinedWithExpiry() {
        let failure = CpStateFailure(message: "No connection", attemptedAt: now, kind: .network)
        for phase in Self.timedPhases {
            let display = drawn(offerState(phase, untilFromNow: -60), providerActionable: true, failure: failure)
            XCTAssertTrue(display.stale, phase)
            // OVER_STAYED keeps its deadline so it is drawn the same as before its time (F-86b).
            if phase == "OVER_STAYED" { XCTAssertNotNil(display.deadline, phase) } else { XCTAssertNil(display.deadline, phase) }
            XCTAssertFalse(display.subIsDeadline, phase)
            if Self.elapsing.contains(phase) {
                XCTAssertEqual(display.sub, cpTimeElapsedLine, phase)
                XCTAssertEqual(display.keys, Self.expiredKeys(phase), phase)
            } else {
                XCTAssertEqual(display.sub, failure.presentation.line, phase)
                XCTAssertEqual(display.keys.map(\.command), ["open"], phase)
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
