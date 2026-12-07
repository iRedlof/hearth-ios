import Foundation
import XCTest
@testable import HearthKit

/// The ChargePoint Live Activity's content: the approved widget's words, a payload under
/// ActivityKit's 4 KB, and when it starts, ends and alerts.
final class CpLiveActivityContentTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var site: CpLocation {
        CpLocation(name: "Amazon Day 1", address: "", deviceIds: [1], bounds: CpBounds(swLat: 0, swLon: 0, neLat: 0, neLon: 0))
    }

    private func state(_ status: String?, auto: Bool = true, snoozes: Int? = 1, charging: CpCharging? = nil,
                       signedOut: Bool = false, place: Int? = 3) -> CpState {
        let offer = CpOffer(deviceId: 1, port: 1, charger: "SEA41 - 29 P3",
                            untilMs: Int64(now.addingTimeInterval(1687).timeIntervalSince1970 * 1000))
        return CpState(signedOut: signedOut, account: cpAccount(hasSession: !signedOut, expired: false),
                       location: site, now: nil,
                       waitlist: status.map { .inLine(place: place, state: $0, stations: 43, offer: offer, auto: auto) } ?? .notQueued,
                       charging: charging, autoOn: auto, snoozesLeft: snoozes)
    }

    func testAnOfferReadsAsTheApprovedWidget() throws {
        let c = try XCTUnwrap(cpLiveContent(state("ACCEPT_PENDING")))
        XCTAssertEqual(c.phase, .offer)
        XCTAssertEqual(c.word, "You're up")
        XCTAssertEqual(c.unitLine, "to accept")
        XCTAssertTrue(c.byLine?.hasPrefix("By ") == true)
        XCTAssertEqual(c.noteLine, "1 snooze left")
        XCTAssertEqual(c.level, "P3")
        XCTAssertEqual(c.charger, "SEA41-29")
        XCTAssertEqual(c.site, "Amazon Day 1")
        XCTAssertEqual(c.goToLabel, "Go to level")
        XCTAssertEqual(c.keys.map(\.label), ["Accept", "Snooze"])
        XCTAssertEqual(c.bodyHero, "P3")
        XCTAssertEqual(c.bodyDetail, "SEA41-29")
        XCTAssertTrue(c.isTimed)
    }

    func testAnOfferWithNoSnoozesOffersLeaveInstead() throws {
        let c = try XCTUnwrap(cpLiveContent(state("ACCEPT_PENDING", snoozes: 0)))
        XCTAssertEqual(c.keys.map(\.command), ["accept", "leave"])
        XCTAssertEqual(c.noteLine, "No snoozes left")
    }

    func testAnUnconfirmedAllowanceIsSaid() throws {
        XCTAssertEqual(try XCTUnwrap(cpLiveContent(state("ACCEPT_PENDING", snoozes: nil))).noteLine, "Check snoozes")
    }

    func testAHoldOpensChargePoint() throws {
        let c = try XCTUnwrap(cpLiveContent(state("PENDING_PLUG_IN")))
        XCTAssertEqual(c.phase, .held)
        XCTAssertEqual(c.word, "On hold")
        XCTAssertEqual(c.unitLine, "to plug in")
        XCTAssertEqual(c.keys.map(\.label), ["Open app"])
    }

    func testSnoozedCountsBackToTheLine() throws {
        let c = try XCTUnwrap(cpLiveContent(state("PASS")))
        XCTAssertEqual(c.phase, .snoozed)
        XCTAssertEqual(c.word, "Snoozed")
        XCTAssertEqual(c.unitLine, "snooze left")
        XCTAssertTrue(c.byLine?.hasPrefix("Back at ") == true)
        XCTAssertNil(c.railByLine, "the body says when, not the rail")
        XCTAssertEqual(c.goToLabel, "Back in line at")
        XCTAssertNotNil(c.bodyHero)
        XCTAssertEqual(c.noteLine, "Place kept")
        XCTAssertTrue(c.keys.isEmpty)
    }

    func testInLineShowsThePlace() throws {
        let c = try XCTUnwrap(cpLiveContent(state("WAITING")))
        XCTAssertEqual(c.phase, .inLine)
        XCTAssertEqual(c.word, "In line")
        XCTAssertEqual(c.hero, "#3")
        XCTAssertEqual(c.unitLine, "place in line")
        XCTAssertFalse(c.isTimed)
        XCTAssertEqual(c.compactTrailing, "#3")
        XCTAssertEqual(c.bodyHero, "Auto on")
        XCTAssertEqual(c.bodyDetail, "Answers when you're up")
        XCTAssertFalse(c.bodyHeroIsQuiet)
        let off = try XCTUnwrap(cpLiveContent(state("WAITING", auto: false)))
        XCTAssertEqual(off.bodyHero, "Auto off")
        XCTAssertTrue(off.bodyHeroIsQuiet)
    }

    func testChargingShowsTheEnergy() throws {
        let session = CpCharging(sessionId: 9, powerKw: 6.6, energyKwh: 7.4, minutes: 65, canStop: true,
                                 miles: 24, vehicle: nil, charger: "SEA41 - 29 P3")
        let c = try XCTUnwrap(cpLiveContent(state("CHARGING", charging: session)))
        XCTAssertEqual(c.phase, .charging)
        XCTAssertEqual(c.word, "Charging")
        XCTAssertEqual(c.hero, "7.4")
        XCTAssertEqual(c.unitLine, "kWh added")
        XCTAssertEqual(c.compactTrailing, "7.4 kWh")
        XCTAssertEqual(c.level, "P3")
    }

    func testDoneIsTheApprovedCompleteCard() throws {
        let c = try XCTUnwrap(cpLiveContent(state("PENDING_PLUG_OUT")))
        XCTAssertEqual(c.phase, .done)
        XCTAssertEqual(c.word, "Complete")
        XCTAssertEqual(c.unitLine, "to move")
        XCTAssertEqual(c.goToLabel, "Complete")
        XCTAssertTrue(c.goToLabelIsStatus)
    }

    func testEveryWaitlistStatusHasAPhase() {
        XCTAssertEqual(cpLivePhase(status: "DIB_PENDING_PLUG_IN", charging: false), .held)
        XCTAssertEqual(cpLivePhase(status: "OVER_STAYED", charging: false), .done)
        XCTAssertEqual(cpLivePhase(status: "UNKNOWN", charging: false), .inLine)
        XCTAssertEqual(cpLivePhase(status: "WAITING", charging: true), .charging)
    }

    func testItStartsOnlyInLineWithAuto() {
        XCTAssertTrue(cpLiveShouldStart(state("WAITING")))
        XCTAssertFalse(cpLiveShouldStart(state("WAITING", auto: false)))
        XCTAssertFalse(cpLiveShouldStart(state(nil)))
        XCTAssertFalse(cpLiveShouldStart(state("WAITING", signedOut: true)))
    }

    func testItEndsOnLeavingOrSigningOut() {
        XCTAssertTrue(cpLiveShouldEnd(state(nil)))
        XCTAssertTrue(cpLiveShouldEnd(state("WAITING", signedOut: true)))
        XCTAssertFalse(cpLiveShouldEnd(state("ACCEPT_PENDING")))
    }

    func testOnlyAnArrivingOfferAlerts() throws {
        let waiting = try XCTUnwrap(cpLiveContent(state("WAITING")))
        let offer = try XCTUnwrap(cpLiveContent(state("ACCEPT_PENDING")))
        XCTAssertTrue(offer.alerts(after: waiting))
        XCTAssertTrue(offer.alerts(after: nil))
        XCTAssertFalse(offer.alerts(after: offer))
        XCTAssertFalse(waiting.alerts(after: offer))
    }

    func testThePayloadStaysUnderActivityKitsLimit() throws {
        let origin = String(repeating: "o", count: 600)
        let c = try XCTUnwrap(cpLiveContent(state("ACCEPT_PENDING"), origin: origin))
        XCTAssertEqual(c.origin, origin)
        XCTAssertLessThan(c.encodedSize, CpLiveContent.payloadLimitBytes)
    }

    func testAnOriginTooLargeToCarryLeavesTheKeysInert() throws {
        let c = try XCTUnwrap(cpLiveContent(state("ACCEPT_PENDING"), origin: String(repeating: "o", count: 4_000)))
        XCTAssertEqual(c.origin, "")
        XCTAssertLessThan(c.encodedSize, CpLiveContent.payloadBudgetBytes)
    }

    func testTheContentRoundTrips() throws {
        let c = try XCTUnwrap(cpLiveContent(state("ACCEPT_PENDING")))
        let decoded = try JSONDecoder().decode(CpLiveContent.self, from: JSONEncoder().encode(c))
        XCTAssertEqual(decoded, c)
    }
}
