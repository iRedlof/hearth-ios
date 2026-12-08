import Foundation
import XCTest
@testable import HearthCore

/// When the ChargePoint Live Activity starts, updates, ends, and how an offer is announced once.
final class CpLiveActivityDecisionTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func state(_ status: String?, auto: Bool = true, signedOut: Bool = false,
                       charging: CpCharging? = nil) -> CpState {
        let offer = CpOffer(deviceId: 1, port: 1, charger: "SEA41 - 29 P3",
                            untilMs: Int64(now.addingTimeInterval(1687).timeIntervalSince1970 * 1000))
        return CpState(signedOut: signedOut, account: cpAccount(hasSession: !signedOut, expired: false),
                       location: CpLocation(name: "Amazon Day 1", address: "", deviceIds: [1],
                                            bounds: CpBounds(swLat: 0, swLon: 0, neLat: 0, neLon: 0)),
                       now: nil,
                       waitlist: status.map { .inLine(place: 3, state: $0, stations: 43, offer: offer, auto: auto) } ?? .notQueued,
                       charging: charging, autoOn: auto, snoozesLeft: 1)
    }

    private func content(_ status: String) throws -> CpLiveContent { try XCTUnwrap(cpLiveContent(state(status))) }

    private func decide(_ s: CpState, current: CpLiveContent?, canStart: Bool = true, offerAlert: Bool = false) -> CpLiveAction {
        cpLiveDecide(s, origin: "", current: current, canStart: canStart, offerAlert: offerAlert)
    }

    // MARK: Start

    func testJoiningWithAutoStartsIt() throws {
        XCTAssertEqual(decide(state("WAITING"), current: nil), .start(try content("WAITING")))
    }

    func testARefreshThatFindsAnOfferWithAutoOnStartsIt() throws {
        XCTAssertEqual(decide(state("ACCEPT_PENDING"), current: nil), .start(try content("ACCEPT_PENDING")))
    }

    /// A plain Join (or a join in ChargePoint's own app) puts the person in line with Auto off:
    /// the activity starts all the same, showing Auto off.
    func testInLineWithoutAutoStartsIt() throws {
        let expected = try XCTUnwrap(cpLiveContent(state("WAITING", auto: false)))
        XCTAssertFalse(expected.autoOn)
        XCTAssertEqual(decide(state("WAITING", auto: false), current: nil), .start(expected))
    }

    /// Every waitlist phase starts it, with Auto on and with Auto off.
    func testEveryWaitlistPhaseStartsItWithAutoOnOrOff() throws {
        let phases: [String: CpLivePhase] = ["WAITING": .inLine, "PENDING": .inLine, "ACCEPT_PENDING": .offer,
                                             "PENDING_PLUG_IN": .held, "PASS": .snoozed, "PENDING_PLUG_OUT": .done]
        for (status, phase) in phases {
            for auto in [true, false] {
                let s = state(status, auto: auto)
                XCTAssertTrue(cpLiveShouldStart(s), "\(status) auto \(auto)")
                guard case .start(let c) = decide(s, current: nil) else {
                    XCTFail("\(status) auto \(auto): expected a start"); continue
                }
                XCTAssertEqual(c.phase, phase, status)
                XCTAssertEqual(c.autoOn, auto, status)
            }
        }
    }

    /// With Auto off nobody answers an offer for the person: the activity carries Accept and Snooze.
    func testAnOfferWithAutoOffShowsAcceptAndSnooze() throws {
        let c = try XCTUnwrap(cpLiveContent(state("ACCEPT_PENDING", auto: false)))
        XCTAssertFalse(c.autoOn)
        XCTAssertEqual(c.keys.map(\.label), ["Accept", "Snooze"])
    }

    func testAProcessThatCannotStartOneLeavesItForTheAppWithAutoOff() {
        XCTAssertEqual(decide(state("WAITING", auto: false), current: nil, canStart: false), .none)
    }

    /// The end rules are unchanged by Auto: leaving ends it at once with Auto off too.
    func testLeavingWithAutoOffEndsItAtOnce() throws {
        let waiting = try XCTUnwrap(cpLiveContent(state("WAITING", auto: false)))
        XCTAssertEqual(decide(state(nil, auto: false), current: waiting), .end(final: nil))
    }

    func testChargingWithoutAWaitlistStartsNothing() {
        let session = CpCharging(sessionId: 9, powerKw: 6.6, energyKwh: 7.4, minutes: 65, canStop: true,
                                 miles: 24, vehicle: nil, charger: "SEA41 - 29 P3")
        XCTAssertFalse(cpLiveShouldStart(state(nil, charging: session)))
        XCTAssertFalse(cpLiveShouldStart(state(nil, auto: false, charging: session)))
    }

    func testAProcessThatCannotStartOneLeavesItForTheApp() {
        XCTAssertEqual(decide(state("WAITING"), current: nil, canStart: false), .none)
    }

    func testNotInLineStartsNothing() {
        XCTAssertEqual(decide(state(nil), current: nil), .none)
    }

    /// ActivityKit ends an activity after 8 hours; the next refresh still in line has none showing.
    func testStillInLineAfterTheEightHourCapStartsANewOne() throws {
        XCTAssertEqual(decide(state("WAITING"), current: nil), .start(try content("WAITING")))
    }

    // MARK: Update

    func testAChangeUpdatesIt() throws {
        let waiting = try content("WAITING")
        XCTAssertEqual(decide(state("ACCEPT_PENDING"), current: waiting), .update(try content("ACCEPT_PENDING"), alert: false))
    }

    func testNothingNewIsNotSent() throws {
        XCTAssertEqual(decide(state("WAITING"), current: try content("WAITING")), .none)
    }

    func testAnOfferRoutedToTheActivityAlertsOnItsUpdate() throws {
        let action = decide(state("ACCEPT_PENDING"), current: try content("WAITING"), offerAlert: true)
        XCTAssertEqual(action, .update(try content("ACCEPT_PENDING"), alert: true))
        XCTAssertFalse(cpOfferAlertFallsBack(action))
    }

    func testTurningAutoOffKeepsItUpdatingUntilTheLineIsLeft() throws {
        if case .update(let c, _) = decide(state("WAITING", auto: false), current: try content("WAITING")) {
            XCTAssertFalse(c.autoOn)
        } else { XCTFail("expected an update") }
    }

    // MARK: End

    func testLeavingEndsItAtOnce() throws {
        XCTAssertEqual(decide(state(nil), current: try content("WAITING")), .end(final: nil))
    }

    func testSigningOutEndsItAtOnce() throws {
        XCTAssertEqual(decide(state("WAITING", signedOut: true), current: try content("PENDING_PLUG_OUT")), .end(final: nil))
    }

    func testDoneAndGoneLeavesTheCompleteCardAWhile() throws {
        let done = try content("PENDING_PLUG_OUT")
        XCTAssertEqual(decide(state(nil), current: done), .end(final: done))
    }

    func testChargedAndGoneEnds() throws {
        let session = CpCharging(sessionId: 9, powerKw: 6.6, energyKwh: 7.4, minutes: 65, canStop: true,
                                 miles: 24, vehicle: nil, charger: "SEA41 - 29 P3")
        let charging = try XCTUnwrap(cpLiveContent(state("CHARGING", charging: session)))
        XCTAssertEqual(decide(state(nil), current: charging), .end(final: nil))
    }

    func testShouldStartAndShouldEnd() {
        XCTAssertTrue(cpLiveShouldStart(state("WAITING")))
        XCTAssertTrue(cpLiveShouldStart(state("WAITING", auto: false)))
        XCTAssertFalse(cpLiveShouldStart(state(nil)))
        XCTAssertTrue(cpLiveShouldEnd(state(nil)))
        XCTAssertTrue(cpLiveShouldEnd(state("WAITING", signedOut: true)))
        XCTAssertFalse(cpLiveShouldEnd(state("ACCEPT_PENDING")))
    }

    // MARK: One alert per offer

    func testAnOfferIsAnnouncedByTheActivityWhenOneCanAlert() {
        XCTAssertEqual(cpOfferAlertRoute(.offer, allowed: true, activityCanAlert: true), .activity)
        XCTAssertEqual(cpOfferAlertRoute(.secondOffer, allowed: true, activityCanAlert: true), .activity)
    }

    func testAnOfferIsAnnouncedByTheNotificationWithoutAnActivity() {
        XCTAssertEqual(cpOfferAlertRoute(.offer, allowed: true, activityCanAlert: false), .notification)
    }

    func testAnOfferTurnedOffInAlertsIsAnnouncedByNeither() {
        XCTAssertEqual(cpOfferAlertRoute(.offer, allowed: false, activityCanAlert: true), .none)
        XCTAssertEqual(cpOfferAlertRoute(.offer, allowed: false, activityCanAlert: false), .none)
    }

    func testOtherAlertsStayNotifications() {
        XCTAssertEqual(cpOfferAlertRoute(.accepted, allowed: true, activityCanAlert: true), .notification)
        XCTAssertEqual(cpOfferAlertRoute(.driveNow, allowed: true, activityCanAlert: true), .notification)
    }

    /// Routed to the activity but the update could not carry it: the notification goes instead.
    func testAnOfferThatTheActivityCouldNotCarryFallsBackToTheNotification() throws {
        XCTAssertTrue(cpOfferAlertFallsBack(.none))
        XCTAssertTrue(cpOfferAlertFallsBack(.start(try content("ACCEPT_PENDING"))))
        XCTAssertTrue(cpOfferAlertFallsBack(.update(try content("ACCEPT_PENDING"), alert: false)))
        XCTAssertTrue(cpOfferAlertFallsBack(.end(final: nil)))
    }
}
