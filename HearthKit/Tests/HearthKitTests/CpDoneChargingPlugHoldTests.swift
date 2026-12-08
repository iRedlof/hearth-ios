import Foundation
import XCTest
@testable import HearthKit
import HearthCoreTestSupport

/// The "Done charging" alert (Android `note_move`) and plug-aware Auto ("Car's plug holds snooze",
/// Android `ChargePointAutoPlug.kt`): the pure triggers, then both through the real store.
final class CpDoneChargingPlugHoldTests: XCTestCase {
    private let now = CpStoreFixture.now

    // MARK: - Done charging trigger

    func testDoneChargingFiresOnceWhenTheSessionReachesPendingPlugOut() {
        XCTAssertTrue(cpDoneChargingReached(previousPhase: "CHARGING", phase: "PENDING_PLUG_OUT"))
        XCTAssertTrue(cpDoneChargingReached(previousPhase: "UNKNOWN", phase: "PENDING_PLUG_OUT"))
        XCTAssertFalse(cpDoneChargingReached(previousPhase: "PENDING_PLUG_OUT", phase: "PENDING_PLUG_OUT"),
                       "a second read of the same phase stays quiet")
        XCTAssertFalse(cpDoneChargingReached(previousPhase: nil, phase: "PENDING_PLUG_OUT"),
                       "the first read after sign-in is not news")
        XCTAssertFalse(cpDoneChargingReached(previousPhase: "PENDING_PLUG_OUT", phase: "NOT_QUEUED"))
        XCTAssertFalse(cpDoneChargingReached(previousPhase: "CHARGING", phase: "OVER_STAYED"))
    }

    func testDoneChargingFollowsItsSwitchAndDefaultsOn() {
        XCTAssertTrue(CpAlertPrefs().move)
        XCTAssertTrue(cpAlertAllowed(.doneCharging, prefs: CpAlertPrefs()))
        XCTAssertFalse(cpAlertAllowed(.doneCharging, prefs: CpAlertPrefs(move: false)))
        XCTAssertTrue(cpAlertAllowed(.pluggedIn, prefs: CpAlertPrefs(offer: false, accepted: false,
            snoozed: false, second: false, move: false)), "the plugged-in note is always sent")
        XCTAssertEqual(cpAlertEditKey(.doneCharging), "move")
        XCTAssertEqual(CpAlertPreference(rawValue: "move"), .move)
    }

    func testDoneChargingWordsAreAndroids() {
        let known = cpAlertContent(.doneCharging, who: "level 2 · 4", by: "2:15 PM")
        XCTAssertEqual(known.title, "Charging complete")
        XCTAssertEqual(known.body, "Level 2 · 4 · move by 2:15 PM")
        XCTAssertEqual(cpAlertContent(.doneCharging, who: "your charger", by: CP_ALERT_UNKNOWN_DEADLINE).body,
                       "Your charger · move soon")
        XCTAssertEqual(cpDoneChargingSubtitle(notificationsAllowed: true), "Plus a reminder to move the car")
        XCTAssertTrue(cpDoneChargingSubtitle(notificationsAllowed: false).hasPrefix("Notifications off"))
    }

    func testAlertsRowCountsDoneChargingAsEveryCharge() {
        XCTAssertEqual(cpAlertsRowSubtitle(CpAlertPrefs()), "2 every charge · 3 while Auto runs")
        XCTAssertEqual(cpAlertsRowSubtitle(CpAlertPrefs(move: false)), "1 every charge · 3 while Auto runs")
    }

    func testStorePostsDoneChargingOnTheTransitionOnlyAndHonoursTheSwitch() throws {
        let value = try store()
        var posted: [CpAlert] = []
        _ = try observed(value, observation("PASS"), at: now) { posted.append($0) }
        _ = try observed(value, observation("PENDING_PLUG_OUT"), at: now.addingTimeInterval(1)) { posted.append($0) }
        _ = try observed(value, observation("PENDING_PLUG_OUT"), at: now.addingTimeInterval(2)) { posted.append($0) }
        XCTAssertEqual(posted, [.doneCharging])

        let read = try value.snapshot(now: now.addingTimeInterval(3))
        let edited = try XCTUnwrap(value.edit(expected: read.settingsOrigin, edit: .alert(.move, false),
                                              now: now.addingTimeInterval(3)))
        XCTAssertFalse(edited.alerts.move, "the switch is kept with the other alert preferences")
        XCTAssertTrue(edited.alerts.offer)
    }

    // MARK: - Plug hold

    func testPlugHoldReplacesOnlyASnoozeAndTellsOncePerHold() {
        let run = CpRun(armed: true, startedAt: 7)
        var spent = run; spent.snoozeUsed = true
        let first = cpPlugHold(.snooze(spent), carAtCharger: true, untilMs: 5_000, notedUntil: nil)
        XCTAssertEqual(first.step, .alert(.pluggedIn, run), "the snooze is not spent")
        XCTAssertEqual(first.notedUntil, 5_000)
        let again = cpPlugHold(.snooze(spent), carAtCharger: true, untilMs: 5_000, notedUntil: 5_000)
        XCTAssertEqual(again.step, .idle)
        let nextHold = cpPlugHold(.snooze(spent), carAtCharger: true, untilMs: 9_000, notedUntil: 5_000)
        XCTAssertEqual(nextHold.step, .alert(.pluggedIn, run))
        XCTAssertEqual(cpPlugHold(.snooze(spent), carAtCharger: false, untilMs: 5_000, notedUntil: nil).step,
                       .snooze(spent), "not at the charger: Auto snoozes as before")
        XCTAssertEqual(cpPlugHold(.accept(run), carAtCharger: true, untilMs: 5_000, notedUntil: nil).step, .accept(run))
    }

    func testCarCountsAtTheChargerOnlyPluggedInAtWorkFromAFreshReading() {
        let at = now
        XCTAssertTrue(cpCarAtWork(car(), now: at))
        XCTAssertTrue(cpCarAtWork(car(place: "work"), now: at))
        XCTAssertFalse(cpCarAtWork(car(plugged: false), now: at))
        XCTAssertFalse(cpCarAtWork(car(pluggedKnown: false), now: at))
        XCTAssertFalse(cpCarAtWork(car(place: "Home"), now: at))
        XCTAssertFalse(cpCarAtWork(car(awake: nil), now: at), "status unknown: never counts")
        XCTAssertTrue(cpCarAtWork(car(awake: false, since: at.addingTimeInterval(-60)), now: at))
        XCTAssertFalse(cpCarAtWork(car(awake: false, since: at.addingTimeInterval(-6 * 60)), now: at),
                       "asleep longer than the freshness window: its plug reading is old")
        XCTAssertFalse(cpCarAtWork(nil, now: at))
    }

    func testPlugSwitchAndRowWords() {
        XCTAssertTrue(cpPlugAwareEnabled(stored: nil, carSetUp: true))
        XCTAssertFalse(cpPlugAwareEnabled(stored: nil, carSetUp: false))
        XCTAssertFalse(cpPlugAwareEnabled(stored: false, carSetUp: true))
        XCTAssertEqual(cpPlugRowSubtitle(auto: false, carSetUp: true, on: true, carName: "Stargate"), "Turn on Auto-waitlist first")
        XCTAssertEqual(cpPlugRowSubtitle(auto: true, carSetUp: false, on: false, carName: nil), "Needs the Car widget")
        XCTAssertEqual(cpPlugRowSubtitle(auto: true, carSetUp: true, on: true, carName: "Stargate"),
                       "Uses Stargate’s plug in Home Assistant")
        XCTAssertEqual(cpPlugRowSubtitle(auto: true, carSetUp: true, on: true, carName: nil),
                       "Uses your car’s plug in Home Assistant")
        XCTAssertTrue(cpPlugRowSubtitle(auto: true, carSetUp: true, on: false, carName: nil).hasPrefix("Off · "))
    }

    func testCarIsReadOnlyForAnArmedHoldWithItsDeadlineAhead() {
        XCTAssertTrue(cpHoldReadsCar(armed: true, phase: "PENDING_PLUG_IN", untilMs: 2_000, now: 1_000))
        XCTAssertFalse(cpHoldReadsCar(armed: false, phase: "PENDING_PLUG_IN", untilMs: 2_000, now: 1_000))
        XCTAssertFalse(cpHoldReadsCar(armed: true, phase: "ACCEPT_PENDING", untilMs: 2_000, now: 1_000))
        XCTAssertFalse(cpHoldReadsCar(armed: true, phase: "PENDING_PLUG_IN", untilMs: 900, now: 1_000))
        XCTAssertFalse(cpHoldReadsCar(armed: true, phase: "PENDING_PLUG_IN", untilMs: nil, now: 1_000))
    }

    func testStoreHoldsOffTheSnoozeWhileTheCarIsPluggedInAndSnoozesOtherwise() throws {
        // The hold's deadline is 1300 s; 1181 s is inside Auto's two-minute snooze margin.
        let time = now.addingTimeInterval(181)
        let value = try store()
        let held = try observed(value, observation("PENDING_PLUG_IN", allowance: 1), at: time)
        var posted: [CpAlert] = []
        XCTAssertNil(try value.autoTick(origin: XCTUnwrap(held.renderedOrigin), now: time, carAtCharger: true) { kind, _ in
            posted.append(kind)
        }, "no snooze is claimed while the car is plugged in")
        XCTAssertEqual(posted, [.pluggedIn])
        let again = try observed(value, observation("PENDING_PLUG_IN", allowance: 1), at: time.addingTimeInterval(1))
        XCTAssertNil(try value.autoTick(origin: XCTUnwrap(again.renderedOrigin), now: time.addingTimeInterval(1),
                                        carAtCharger: true) { kind, _ in posted.append(kind) })
        XCTAssertEqual(posted, [.pluggedIn], "told once a hold")
        XCTAssertFalse(try value.snapshot(now: time.addingTimeInterval(1)).run.snoozeUsed)

        let unplugged = try observed(value, observation("PENDING_PLUG_IN", allowance: 1), at: time.addingTimeInterval(2))
        XCTAssertNotNil(try value.autoTick(origin: XCTUnwrap(unplugged.renderedOrigin), now: time.addingTimeInterval(2),
                                           carAtCharger: false), "unplugged: Auto snoozes as before")
    }

    // MARK: - Helpers

    private func store() throws -> CpStateStore {
        let value = CpStateStore(directory: try CpStoreFixture.directory(self))
        _ = try value.bootstrap(legacy: CpLegacyState(session: CpStoreFixture.session,
            location: CpStoreFixture.location, runWire: "1|0|0|7|0|||"), now: now)
        return value
    }

    private func observation(_ phase: String, allowance: Int? = nil) throws -> CpObservation {
        var state: [String: Any] = ["state": phase]
        if !["NOT_QUEUED", "WAITING", "UNKNOWN"].contains(phase) {
            state.merge(["token": "offer", "deviceId": 1, "portNo": 2, "startTimeUTC": 999, "duration": 301]) { _, new in new }
        }
        let raw = String(decoding: try JSONSerialization.data(withJSONObject:
            ["user_status": ["waitlist": ["state": state, "stations": [["deviceId": 1], ["deviceId": 2]]]]]), as: UTF8.self)
        return try cpOwnedObservation(statusJson: raw,
            details: CpDetailEvidence(allowanceToken: allowance == nil ? nil : "offer",
                allowanceJson: allowance.map { "{\"response\":{\"remainingSnoozeCount\":\($0)}}" }))
    }

    private func observed(_ store: CpStateStore, _ value: CpObservation, at time: Date,
                          alert: (CpAlert) -> Void = { _ in }) throws -> CpStoreSnapshot {
        let owner = try XCTUnwrap(store.beginRead(expected: store.snapshot(now: time).context, now: time))
        return try XCTUnwrap(store.commitObservation(owner: owner, observation: value, observedAt: time, now: time) { kind, _ in
            alert(kind)
        })
    }

    private func car(plugged: Bool = true, pluggedKnown: Bool = true, place: String? = "Work",
                     awake: Bool? = true, since: Date? = nil) -> Car {
        Car(name: "Stargate", battery: 60, range: 200, unit: "mi", chargeState: nil, plugged: plugged,
            chargerKw: nil, fullAt: nil, limit: nil, locked: true, open: [], tireWarning: false, sentry: false,
            place: place, inside: nil, tempUnit: "", awake: awake, since: since, pluggedKnown: pluggedKnown)
    }
}
