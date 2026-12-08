import Foundation
import XCTest
@testable import HearthCore
import HearthCoreTestSupport

/// "Accept offers": right away (the iPhone default) or in the last two minutes (Android's way).
final class CpAcceptModeTests: XCTestCase {
    private let armed = CpRun(armed: true, startedAt: 1000)
    private let nowMs: Int64 = 1_700_000_000_000
    private let now = CpStoreFixture.now

    private func decide(_ mode: CpAcceptMode, _ run: CpRun, _ state: String, _ until: Int64?,
                        snoozes: Int? = 1, charging: Bool = false) -> CpAutoStep {
        cpAutoDecide(run, state: state, untilMs: until, snoozesLeft: snoozes, charging: charging,
                     now: nowMs, acceptMarginMs: mode.marginMs)
    }

    // MARK: - The pure decision

    func testAnIPhoneThatWasNeverAskedAcceptsRightAway() {
        XCTAssertEqual(CpAcceptMode.iosDefault, .rightAway)
        XCTAssertEqual(CpAcceptMode(stored: nil), .rightAway)
        XCTAssertEqual(CpAcceptMode(stored: "a-mode-from-a-later-build"), .rightAway)
        XCTAssertEqual(CpAcceptMode(stored: "lastTwoMinutes"), .lastTwoMinutes)
        XCTAssertEqual(CpAcceptMode.lastTwoMinutes.marginMs, CP_AUTO_MARGIN_MS)
        XCTAssertEqual(CpAcceptMode.allCases.map(\.title), ["Right away", "In the last 2 minutes"])
    }

    func testRightAwayAcceptsAnOfferTheMomentItIsSeen() {
        for until: Int64? in [nowMs + 1_200_000, nowMs + 600_000, nowMs + 90_000, nowMs - 5_000, nil] {
            XCTAssertEqual(decide(.rightAway, armed, "ACCEPT_PENDING", until), .accept(armed),
                           "\(String(describing: until))")
        }
    }

    /// ChargePoint rejects an offer well past its deadline, so Right away doesn't try; a few seconds past
    /// is clock drift and still tried (shared rule with Android).
    func testRightAwayDoesNotAcceptAnOfferWellPastItsDeadline() {
        XCTAssertEqual(decide(.rightAway, armed, "ACCEPT_PENDING", nowMs - CP_ACCEPT_LATE_GRACE_MS - 1), .idle)
        XCTAssertEqual(decide(.rightAway, armed, "ACCEPT_PENDING", nowMs - 120_000), .idle)
        // A few seconds past is clock drift: still tried.
        XCTAssertEqual(decide(.rightAway, armed, "ACCEPT_PENDING", nowMs - CP_ACCEPT_LATE_GRACE_MS), .accept(armed))
        XCTAssertEqual(decide(.rightAway, armed, "ACCEPT_PENDING", nowMs), .accept(armed))
        XCTAssertEqual(decide(.rightAway, armed, "ACCEPT_PENDING", nil), .accept(armed))
    }

    func testRightAwayStillNeedsAnArmedRunAndRespectsAParkedFailure() {
        XCTAssertEqual(decide(.rightAway, CpRun(), "ACCEPT_PENDING", nowMs + 600_000), .idle)
        XCTAssertEqual(decide(.rightAway, armed, "ACCEPT_PENDING", nowMs + 600_000, charging: true), .done)
        let parked = cpRecordAutoFailure(armed, "ACCEPT_PENDING", nowMs + 600_000, "Couldn't accept")
        XCTAssertEqual(decide(.rightAway, parked, "ACCEPT_PENDING", nowMs + 600_000), .idle)
        XCTAssertEqual(decide(.rightAway, armed, "WAITING", nil), .idle)
    }

    func testRightAwayLeavesSnoozeAndDriveAlertAsTheyWere() {
        let snoozed = CpRun(armed: true, snoozeUsed: true, startedAt: 1000)
        let pushed = CpRun(armed: true, drivePushed: true, startedAt: 1000)
        let cases: [(CpRun, String, Int64?, Int?)] = [
            (armed, "PENDING_PLUG_IN", nowMs + 600_000, 1), (armed, "PENDING_PLUG_IN", nowMs + 60_000, 1),
            (armed, "DIB_PENDING_PLUG_IN", nowMs + 600_000, 1), (armed, "PENDING_PLUG_IN", nil, 1),
            (armed, "PENDING_PLUG_IN", nowMs + 600_000, 0), (snoozed, "PENDING_PLUG_IN", nowMs + 600_000, 1),
            (pushed, "PENDING_PLUG_IN", nowMs + 600_000, 0), (armed, "PASS", nowMs + 600_000, 1),
        ]
        for (run, state, until, snoozes) in cases {
            XCTAssertEqual(decide(.rightAway, run, state, until, snoozes: snoozes),
                           decide(.lastTwoMinutes, run, state, until, snoozes: snoozes), "\(state)")
        }
        XCTAssertEqual(decide(.rightAway, armed, "PENDING_PLUG_IN", nowMs + 600_000),
                       .wakeAt(nowMs + 600_000 - CP_AUTO_MARGIN_MS), "A hold is still snoozed near its deadline")
    }

    /// Android's own offer cases (ChargePointAutoTest 2, 3, 4, 12), in "In the last 2 minutes".
    func testLastTwoMinutesIsAndroidsOfferTiming() {
        let m = CP_AUTO_MARGIN_MS
        XCTAssertEqual(decide(.lastTwoMinutes, armed, "ACCEPT_PENDING", nowMs + 600_000), .wakeAt(nowMs + 600_000 - m))
        XCTAssertEqual(decide(.lastTwoMinutes, armed, "ACCEPT_PENDING", nowMs + 90_000), .accept(armed))
        XCTAssertEqual(decide(.lastTwoMinutes, armed, "ACCEPT_PENDING", nowMs - 5_000), .accept(armed))
        XCTAssertEqual(decide(.lastTwoMinutes, armed, "ACCEPT_PENDING", nil), .idle)
        // And it is exactly what the engine does when no accept lead is given at all.
        for until: Int64? in [nowMs + 600_000, nowMs + 90_000, nowMs - 5_000, nil] {
            XCTAssertEqual(decide(.lastTwoMinutes, armed, "ACCEPT_PENDING", until),
                           cpAutoDecide(armed, state: "ACCEPT_PENDING", untilMs: until, snoozesLeft: 1,
                                        charging: false, now: nowMs))
        }
    }

    // MARK: - Kept with the other ChargePoint preferences

    private func store(armed: Bool = true) throws -> (CpStateStore, URL) {
        let directory = try CpStoreFixture.directory(self)
        let value = CpStateStore(directory: directory)
        _ = try value.bootstrap(legacy: CpLegacyState(session: CpStoreFixture.session,
            location: CpStoreFixture.location, runWire: armed ? "1|0|0|7|0|||" : "0|0|0|7|0|||",
            alerts: CpStoreFixture.alerts, udid: CpStoreFixture.udid), now: now)
        return (value, directory)
    }

    func testTheChoiceIsStoredAndLeavesEverythingElseAlone() throws {
        let (value, directory) = try store()
        let before = try value.snapshot(now: now)
        XCTAssertEqual(before.acceptMode, .rightAway)
        let edited = try XCTUnwrap(value.edit(expected: before.settingsOrigin, edit: .acceptMode(.lastTwoMinutes), now: now))
        XCTAssertEqual(edited.acceptMode, .lastTwoMinutes)
        XCTAssertNotEqual(edited.context.settingsRevision, before.context.settingsRevision)
        XCTAssertEqual(edited.context.modeRevision, before.context.modeRevision, "Auto stays armed as it was")
        XCTAssertEqual(edited.session, before.session)
        XCTAssertEqual(edited.alerts, before.alerts)
        XCTAssertEqual(edited.run, before.run)
        let reopened = try CpStateStore(directory: directory).snapshot(now: now)
        XCTAssertEqual(reopened.acceptMode, .lastTwoMinutes)
        // Choosing what is already chosen changes nothing, so an open Settings page stays current.
        let same = try XCTUnwrap(value.edit(expected: edited.settingsOrigin, edit: .acceptMode(.lastTwoMinutes), now: now))
        XCTAssertEqual(same.context, edited.context)
        // An unrelated alert switch keeps it.
        let alert = try XCTUnwrap(value.edit(expected: same.settingsOrigin, edit: .alert(.offer, true), now: now))
        XCTAssertEqual(alert.acceptMode, .lastTwoMinutes)
        XCTAssertEqual(try value.recoverSignedOut(now: now).acceptMode, .lastTwoMinutes)
    }

    func testAStaleSettingsPageCannotChangeTheChoice() throws {
        let (value, _) = try store()
        let before = try value.snapshot(now: now)
        _ = try XCTUnwrap(value.edit(expected: before.settingsOrigin, edit: .alert(.offer, true), now: now))
        XCTAssertNil(try value.edit(expected: before.settingsOrigin, edit: .acceptMode(.lastTwoMinutes), now: now))
        XCTAssertEqual(try value.snapshot(now: now).acceptMode, .rightAway)
    }

    func testNextReloadFollowsTheStoredChoice() async throws {
        let instant = Date(timeIntervalSince1970: 200_000)
        let directory = try CpStoreFixture.directory(self)
        let value = CpStateStore(directory: directory)
        let initial = try value.bootstrap(legacy: CpLegacyState(session: CpStoreFixture.session,
            location: CpStoreFixture.location, runWire: "1|0|0|7|0|||"), now: instant)
        _ = try XCTUnwrap(value.edit(expected: initial.settingsOrigin, edit: .acceptMode(.lastTwoMinutes), now: instant))
        let transport = CpScriptedTransport()
        transport.statusBody = CpScriptedTransport.offer   // 1 190 s left
        let runtime = CpOwnedRuntime(store: value, directory: directory, transport: transport, now: { instant })
        _ = try await runtime.refresh(runAuto: false)
        let waiting = try value.snapshot(now: instant)
        XCTAssertEqual(waiting.nextReload(now: instant).timeIntervalSince(instant), CP_RELOAD_ARMED_SECONDS)
        let rightAway = try XCTUnwrap(value.edit(expected: waiting.settingsOrigin, edit: .acceptMode(.rightAway), now: instant))
        XCTAssertEqual(rightAway.nextReload(now: instant).timeIntervalSince(instant), CP_RELOAD_AFTER_ACTION_SECONDS)
    }

    // MARK: - The run that sees an offer

    private func armedRuntime(_ mode: CpAcceptMode?, status: String) throws
        -> (CpOwnedRuntime, CpStateStore, CpScriptedTransport, CpAlertLog, Date) {
        let instant = Date(timeIntervalSince1970: 200_000)
        let directory = try CpStoreFixture.directory(self)
        let value = CpStateStore(directory: directory)
        let initial = try value.bootstrap(legacy: CpLegacyState(session: CpStoreFixture.session,
            location: CpStoreFixture.location, runWire: "1|0|0|7|0|||"), now: instant)
        if let mode {
            _ = try XCTUnwrap(value.edit(expected: initial.settingsOrigin, edit: .acceptMode(mode), now: instant))
        }
        let transport = CpScriptedTransport()
        transport.statusBody = status
        transport.allowance = 1
        let alerts = CpAlertLog()
        let runtime = CpOwnedRuntime(store: value, directory: directory, transport: transport, now: { instant },
                                     onAlert: { alert, _ in alerts.add(alert) })
        return (runtime, value, transport, alerts, instant)
    }

    func testByDefaultAnArmedRunAcceptsOnTheRunThatSeesTheOffer() async throws {
        let (runtime, value, transport, alerts, instant) = try armedRuntime(nil, status: CpScriptedTransport.offer)
        transport.statusAfterAccept = CpScriptedTransport.held
        let display = try await runtime.refresh()
        XCTAssertEqual(transport.sent.filter { $0 == "accept" }.count, 1, "Accepted with 19 minutes still to run")
        XCTAssertEqual(alerts.all, [.accepted])
        XCTAssertEqual(display.bigAnswer, "Held for you")
        XCTAssertTrue(try value.snapshot(now: instant).run.armed)
        // The hold is then left to the snooze / drive-alert rules, which did not change.
        XCTAssertEqual(transport.sent.filter { $0 == "snooze" }.count, 0)
    }

    func testRightAwayAcceptsOnceAndDoesNotRepeatOnTheNextRun() async throws {
        let (runtime, _, transport, _, _) = try armedRuntime(.rightAway, status: CpScriptedTransport.offer)
        transport.statusAfterAccept = CpScriptedTransport.held
        _ = try await runtime.refresh()
        _ = try await runtime.refresh()
        XCTAssertEqual(transport.sent.filter { $0 == "accept" }.count, 1)
    }

    func testLastTwoMinutesWaitsAndAnnouncesTheOfferAsAndroidDoes() async throws {
        let (runtime, value, transport, alerts, instant) = try armedRuntime(.lastTwoMinutes, status: CpScriptedTransport.offer)
        let display = try await runtime.refresh()
        XCTAssertEqual(transport.sent.filter { $0 == "accept" }.count, 0, "19 minutes left: not yet")
        XCTAssertEqual(alerts.all, [.offer])
        XCTAssertEqual(display.bigAnswer, "You're up")
        XCTAssertTrue(try value.snapshot(now: instant).run.offerPushed)
    }

    func testAnUnarmedRunNeverAcceptsInEitherMode() async throws {
        for mode in CpAcceptMode.allCases {
            let instant = Date(timeIntervalSince1970: 200_000)
            let directory = try CpStoreFixture.directory(self)
            let value = CpStateStore(directory: directory)
            let initial = try value.bootstrap(legacy: CpLegacyState(session: CpStoreFixture.session,
                location: CpStoreFixture.location, runWire: "0|0|0|7|0|||"), now: instant)
            _ = try XCTUnwrap(value.edit(expected: initial.settingsOrigin, edit: .acceptMode(mode), now: instant))
            let transport = CpScriptedTransport()
            transport.statusBody = CpScriptedTransport.offer
            _ = try await CpOwnedRuntime(store: value, directory: directory, transport: transport,
                                         now: { instant }).refresh()
            XCTAssertEqual(transport.sent.filter { $0 == "accept" }.count, 0, "\(mode)")
        }
    }
}
