import XCTest
@testable import HearthCore
import HearthCoreTestSupport

/// Seen on Android: ChargePoint sent ACCEPT_PENDING with no deadline (no startTimeUTC/duration) and
/// no deviceId/portNo. With "Right away" the engine decides to accept. These follow that offer
/// through the owned runtime, poll after poll, to prove what the iPhone sends and tells the user.
final class CpBlindAcceptTests: XCTestCase {
    /// An offer with nothing but its phase and token: no deadline, no charger, no port.
    static let bareOffer = "{\"user_status\":{\"waitlist\":{\"state\":{\"state\":\"ACCEPT_PENDING\",\"token\":\"offer\"},\"stations\":[{\"deviceId\":1},{\"deviceId\":2}]}}}"

    private func armedRuntime() throws -> (CpOwnedRuntime, CpStateStore, CpScriptedTransport, CpAlertLog, Date) {
        let instant = Date(timeIntervalSince1970: 200_000)
        let directory = try CpStoreFixture.directory(self)
        let value = CpStateStore(directory: directory)
        _ = try value.bootstrap(legacy: CpLegacyState(session: CpStoreFixture.session,
            location: CpStoreFixture.location, runWire: "1|0|0|7|0|||"), now: instant)
        let transport = CpScriptedTransport()
        transport.statusBody = Self.bareOffer
        transport.allowance = 1
        let alerts = CpAlertLog()
        let runtime = CpOwnedRuntime(store: value, directory: directory, transport: transport, now: { instant },
                                     onAlert: { alert, _ in alerts.add(alert) })
        return (runtime, value, transport, alerts, instant)
    }

    func testTheBareOfferIsReadAsAnOfferWithNoDeadlineOrCharger() throws {
        let observation = try cpOwnedObservation(statusJson: Self.bareOffer)
        XCTAssertEqual(observation.identity.phase, "ACCEPT_PENDING")
        XCTAssertNil(observation.identity.deadlineMs)
        XCTAssertNil(observation.identity.deviceID)
        XCTAssertNil(observation.identity.port)
    }

    /// Before the fix this sent acceptV2 and alerted "Accepted" on every poll while ChargePoint kept
    /// answering with the same bare offer. Now: no accept, one "your turn" alert, marked as sent.
    func testRightAwayDoesNotAcceptABareOfferAndTellsTheUserOnce() async throws {
        let (runtime, value, transport, alerts, instant) = try armedRuntime()
        XCTAssertEqual(try value.snapshot(now: instant).acceptMode, .rightAway, "The iOS default")
        for _ in 0..<4 { _ = try await runtime.refresh() }
        XCTAssertEqual(transport.sent.filter { $0 == "accept" }.count, 0, "Never accepted blind without a charger")
        XCTAssertEqual(alerts.all, [.offer], "Told once, not every poll")
        let run = try value.snapshot(now: instant).run
        XCTAssertTrue(run.offerPushed)
        XCTAssertTrue(run.armed)
        XCTAssertEqual(run.failedState, "", "Nothing failed, so nothing is parked")
    }

    /// A new offer episode (the phase left ACCEPT_PENDING) is announced again.
    func testTheNextBareOfferIsAnnouncedAgain() async throws {
        let (runtime, _, transport, alerts, _) = try armedRuntime()
        _ = try await runtime.refresh()
        transport.statusBody = CpScriptedTransport.waiting
        _ = try await runtime.refresh()
        transport.statusBody = Self.bareOffer
        _ = try await runtime.refresh()
        _ = try await runtime.refresh()
        XCTAssertEqual(alerts.all, [.offer, .offer])
        XCTAssertEqual(transport.sent.filter { $0 == "accept" }.count, 0)
    }

    /// With the charger and port known, "Right away" still accepts an offer with no deadline.
    func testAKnownChargerWithNoDeadlineIsStillAcceptedBlind() async throws {
        let (runtime, _, transport, alerts, _) = try armedRuntime()
        transport.statusBody = Self.chargerNoDeadline
        transport.statusAfterAccept = CpScriptedTransport.held
        _ = try await runtime.refresh()
        _ = try await runtime.refresh()
        XCTAssertEqual(transport.sent.filter { $0 == "accept" }.count, 1)
        XCTAssertEqual(alerts.all, [.accepted])
    }

    /// And a refused blind accept is parked on that offer and told once.
    func testARefusedBlindAcceptParksAndAlertsOnce() async throws {
        let (runtime, value, transport, alerts, instant) = try armedRuntime()
        transport.statusBody = Self.chargerNoDeadline
        transport.failures = ["accept": .status(500)]
        for _ in 0..<4 { _ = try await runtime.refresh() }
        XCTAssertEqual(transport.sent.filter { $0 == "accept" }.count, 1, "Not retried every poll")
        XCTAssertEqual(alerts.all, [.failed])
        let run = try value.snapshot(now: instant).run
        XCTAssertEqual(run.failedState, "ACCEPT_PENDING")
        XCTAssertNil(run.failedUntil)
    }

    /// The pure rule: only "Right away" with no deadline and no charger changes; the late-grace and
    /// parked-failure rules are untouched.
    /// A zero device or port is no charger: the engine and the widget agree (review, 2026-12-07).
    func testAZeroDeviceOrPortIsNotAKnownCharger() {
        XCTAssertTrue(cpChargerKnown(deviceId: 16235001, port: 1))
        XCTAssertFalse(cpChargerKnown(deviceId: 0, port: 1))
        XCTAssertFalse(cpChargerKnown(deviceId: 16235001, port: 0))
        XCTAssertFalse(cpChargerKnown(deviceId: nil, port: 1))
        XCTAssertFalse(cpChargerKnown(deviceId: 16235001, port: nil))
    }

    func testTheEngineRule() {
        let now: Int64 = 200_000_000
        let armed = CpRun(armed: true, startedAt: 7)
        func decide(_ run: CpRun, _ until: Int64?, known: Bool, mode: CpAcceptMode = .rightAway) -> CpAutoStep {
            cpAutoDecide(run, state: "ACCEPT_PENDING", untilMs: until, snoozesLeft: 1, charging: false, now: now,
                         acceptMarginMs: mode.marginMs, chargerKnown: known)
        }
        var pushed = armed; pushed.offerPushed = true
        XCTAssertEqual(decide(armed, nil, known: false), .alert(.offer, pushed))
        XCTAssertEqual(decide(pushed, nil, known: false), .idle)
        var second = armed; second.snoozeUsed = true
        var secondPushed = second; secondPushed.offerPushed = true
        XCTAssertEqual(decide(second, nil, known: false), .alert(.secondOffer, secondPushed))
        XCTAssertEqual(decide(armed, nil, known: true), .accept(armed))
        XCTAssertEqual(decide(armed, now + 600_000, known: false), .accept(armed), "A deadline is enough")
        XCTAssertEqual(decide(armed, now - CP_ACCEPT_LATE_GRACE_MS, known: false), .accept(armed))
        XCTAssertEqual(decide(armed, now - CP_ACCEPT_LATE_GRACE_MS - 1, known: true), .idle)
        XCTAssertEqual(decide(armed, nil, known: false, mode: .lastTwoMinutes), .idle, "Unchanged")
        let parked = cpRecordAutoFailure(armed, "ACCEPT_PENDING", nil, "Couldn't accept")
        XCTAssertEqual(decide(parked, nil, known: false), .idle)
        XCTAssertEqual(decide(parked, nil, known: true), .idle)
    }

    func testTheWidgetDoesNotHurryBackForABareOffer() throws {
        let now = Date(timeIntervalSince1970: 200_000)
        let armed = CpRun(armed: true, startedAt: 7)
        let bare = cpNextReload(run: armed, phase: "ACCEPT_PENDING", deadlineMs: nil, snoozesLeft: 1,
                                charging: false, acceptMode: .rightAway, chargerKnown: false, now: now)
        XCTAssertEqual(bare.timeIntervalSince(now), CP_RELOAD_ARMED_SECONDS)
        let known = cpNextReload(run: armed, phase: "ACCEPT_PENDING", deadlineMs: nil, snoozesLeft: 1,
                                 charging: false, acceptMode: .rightAway, now: now)
        XCTAssertEqual(known.timeIntervalSince(now), CP_RELOAD_AFTER_ACTION_SECONDS)
    }

    /// An offer naming its charger and port but no deadline.
    static let chargerNoDeadline = "{\"user_status\":{\"waitlist\":{\"state\":{\"state\":\"ACCEPT_PENDING\",\"token\":\"offer\",\"deviceId\":1,\"portNo\":1},\"stations\":[{\"deviceId\":1},{\"deviceId\":2}]}}}"
}
