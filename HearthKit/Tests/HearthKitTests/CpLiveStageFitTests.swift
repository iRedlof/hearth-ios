import Foundation
import XCTest
@testable import HearthKit

/// QA-61, QA-62, QA-63: which lines the Live Activity draws, so its keys stay whole and every
/// stage says something. The island (Shared/CpLiveIslandViews.swift) draws what these decide; the
/// Lock Screen draws the one card (`CpCardView`, its own fit audited in `CpCardFitAuditTests`).
final class CpLiveStageFitTests: XCTestCase {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func state(_ status: String?, place: Int? = 3, charging: CpCharging? = nil) -> CpState {
        let offer = CpOffer(deviceId: 1, port: 1, charger: "HBR7 - 14 P2",
                            untilMs: Int64(now.addingTimeInterval(1687).timeIntervalSince1970 * 1000))
        return CpState(signedOut: false, account: cpAccount(hasSession: true, expired: false),
                       location: CpLocation(name: "Harbor Garage", address: "", deviceIds: [1],
                                            bounds: CpBounds(swLat: 0, swLon: 0, neLat: 0, neLon: 0)),
                       now: nil,
                       waitlist: status.map { .inLine(place: place, state: $0, stations: 43, offer: offer, auto: true) } ?? .notQueued,
                       charging: charging, autoOn: true, snoozesLeft: 1)
    }

    private func session(kwh: Double?, kw: Double?) -> CpCharging {
        CpCharging(sessionId: 9, powerKw: kw, energyKwh: kwh, minutes: 65, canStop: true, miles: 24,
                   vehicle: nil, charger: "HBR7 - 14 P2")
    }

    private func content(_ state: CpState, portNote: CpPortNote? = nil) throws -> CpLiveContent {
        try XCTUnwrap(cpLiveContent(state, origin: "fixture", checkedAt: now, portNote: portNote))
    }

    /// The offer with Accept's step open and tapped too early ("Tap again").
    private func tapAgain(portNote: CpPortNote? = CpPortNote("Other port free · full 6.6 kW", slowed: false)) throws -> CpLiveContent {
        var offer = try content(state("ACCEPT_PENDING"), portNote: portNote)
        offer.pendingStep = CpLiveStep(kind: "accept", token: "t")
        return try XCTUnwrap(cpLiveEarlyTapContent(shown: offer, token: "t"))
    }

    // MARK: QA-61: the keys are always whole

    func testTheTapAgainLineTakesTheLeadsPlaceInTheIsland() throws {
        let early = try tapAgain()
        XCTAssertFalse(cpLiveIslandShowsLead(early), "the caption replaces the lead line")
        var plain = early
        plain.pendingStep = nil
        XCTAssertTrue(cpLiveIslandShowsLead(plain))
    }

    // MARK: QA-62: charging with no numbers yet (F-81, Android parity)

    func testChargingWithNoNumbersShowsADashKwhAddedAndReadingPending() throws {
        let pending = try content(state(nil, charging: session(kwh: nil, kw: nil)))
        XCTAssertEqual(pending.phase, .charging)
        XCTAssertEqual(cpLiveHero(pending), "—")
        XCTAssertEqual(cpLiveUnitLine(pending), "kWh added")
        XCTAssertEqual(cpLiveDetailNote(pending), CpPortNote(cpLiveReadingPendingLine, slowed: false))
        XCTAssertEqual(cpLiveReadingPendingLine, "Reading pending")
    }

    func testTheBrainsUnavailableLineReplacesReadingPending() throws {
        let unavailable = CpPortNote("Charging numbers unavailable from ChargePoint", slowed: false)
        let told = try content(state(nil, charging: session(kwh: nil, kw: nil)), portNote: unavailable)
        XCTAssertEqual(cpLiveDetailNote(told), unavailable)
    }

    /// Review item 6 (Android: `charging && powerKw == null`): the brain sends a charging line only
    /// with the power (`cpChargingPortNote`), else its unavailable line; with no line the power is
    /// unknown, so "Reading pending" shows even when the energy is known.
    func testReadingPendingShowsWhilePowerIsUnknown() throws {
        let energyOnly = try content(state(nil, charging: session(kwh: 7.4, kw: nil)))
        XCTAssertEqual(cpLiveHero(energyOnly), "7.4")
        XCTAssertEqual(cpLiveDetailNote(energyOnly), CpPortNote(cpLiveReadingPendingLine, slowed: false))
    }

    func testChargingWithNumbersIsUnchanged() throws {
        let line = CpPortNote("Charging · 6.6 kW · move by 2:20 AM", slowed: false)
        let charging = try content(state(nil, charging: session(kwh: 7.4, kw: 6.6)), portNote: line)
        XCTAssertEqual(cpLiveHero(charging), "7.4")
        XCTAssertEqual(cpLiveUnitLine(charging), "kWh added")
        XCTAssertEqual(cpLiveDetailNote(charging), line)
        // Other phases keep their own words.
        let offer = try content(state("ACCEPT_PENDING"))
        XCTAssertEqual(cpLiveHero(offer), offer.hero)
        XCTAssertEqual(cpLiveUnitLine(offer), offer.unitLine)
        XCTAssertEqual(cpLiveDetailNote(offer), offer.portNote)
    }

    func testTheIslandNeverSaysChargingTwice() throws {
        for kwh in [nil, 7.4] as [Double?] {
            let charging = try content(state(nil, charging: session(kwh: kwh, kw: nil)))
            XCTAssertNotEqual(cpLiveIslandLeadLine(charging), charging.word, "kWh \(String(describing: kwh))")
            XCTAssertEqual(cpLiveIslandLeadLine(charging), "kWh added")
        }
        let offer = try content(state("ACCEPT_PENDING"))
        XCTAssertEqual(cpLiveIslandLeadLine(offer), offer.islandLead)
    }

    // MARK: Review item 5: the island's keys stay 34 pt; its "Checked" line gives way

    func testTheIslandDropsCheckedInTimedStagesWithKeys() throws {
        XCTAssertFalse(cpLiveIslandShowsStamp(try content(state("ACCEPT_PENDING"))))
        XCTAssertTrue(cpLiveIslandShowsStamp(try content(state("WAITING"))))
        XCTAssertTrue(cpLiveIslandShowsStamp(try content(state(nil, charging: session(kwh: 7.4, kw: 6.6)))))
    }

    /// Re-review minor 1: the island's detail line takes a second line only with no keys. An offer,
    /// hold or done stage can have keys without a timer (`untilMs == 0`), where a lead, two lines,
    /// 34 pt keys and the stamp are not measured against 160 pt.
    func testTheIslandNoteTakesTwoLinesOnlyWithNoKeys() throws {
        let unavailable = CpPortNote("Charging numbers unavailable from ChargePoint · move by 2:20 AM", slowed: false)
        let charging = try content(state(nil, charging: session(kwh: nil, kw: nil)), portNote: unavailable)
        // QA-73 F-101a: the island shows no keys while charging (as approved), so two lines.
        XCTAssertTrue(charging.keys.isEmpty)
        XCTAssertFalse(cpLiveIslandHasKeys(charging))
        XCTAssertEqual(cpLiveIslandNoteLines(charging), 2)
        var untimedOffer = try content(state("ACCEPT_PENDING"), portNote: CpPortNote("Other port free · full 6.6 kW", slowed: false))
        untimedOffer.deadline = nil
        XCTAssertFalse(untimedOffer.isTimed)
        XCTAssertFalse(untimedOffer.keys.isEmpty)
        XCTAssertTrue(cpLiveIslandShowsDetail(untimedOffer), "no time bar: the line shows")
        XCTAssertEqual(cpLiveIslandNoteLines(untimedOffer), 1, "beside keys, one line")
    }

    func testTheCompactIslandShowsAGlyphWhenItHasNoNumber() throws {
        XCTAssertEqual(cpLiveCompactGlyph(try content(state(nil, charging: session(kwh: nil, kw: nil)))), .charging)
        XCTAssertNil(cpLiveCompactGlyph(try content(state(nil, charging: session(kwh: 7.4, kw: 6.6)))), "the energy shows")
        XCTAssertEqual(cpLiveCompactGlyph(try content(state("WAITING", place: nil))), .inLine, "stage 1: joined, no place yet")
        XCTAssertNil(cpLiveCompactGlyph(try content(state("WAITING", place: 3))), "the place shows")
        XCTAssertNil(cpLiveCompactGlyph(try content(state("ACCEPT_PENDING"))), "the clock shows")
    }
}
