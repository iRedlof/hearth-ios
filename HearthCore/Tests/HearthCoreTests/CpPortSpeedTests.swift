import Foundation
import XCTest
@testable import HearthCore

/// The other port's speed lines (brain 0.3.9, owner-approved mock 2026-12-12), and the wire of the
/// new optional fields: an older brain sends none of them, an older phone ignores them.
final class CpPortSpeedTests: XCTestCase {
    func testTheOfferLinesInTheMocksWords() {
        XCTAssertEqual(cpOfferPortNote(shared: true, otherPort: .inUse, portKw: 6.6),
                       CpPortNote("Other port in use · about 3.3 kW", slowed: true))
        XCTAssertEqual(cpOfferPortNote(shared: true, otherPort: .available, portKw: 6.6),
                       CpPortNote("Other port free · full 6.6 kW", slowed: false))
        XCTAssertEqual(cpOfferPortNote(shared: false, otherPort: .inUse, portKw: 6.6),
                       CpPortNote("Full 6.6 kW", slowed: false))
        XCTAssertNil(cpOfferPortNote(shared: nil, otherPort: .inUse, portKw: 6.6), "unknown sharing: no line")
        XCTAssertNil(cpOfferPortNote(shared: true, otherPort: nil, portKw: 6.6), "unknown other port: no line")
        XCTAssertNil(cpOfferPortNote(shared: false, otherPort: nil, portKw: nil), "unknown power: no line")
    }

    func testTheChargersOwnPowerAndHalfOfIt() {
        XCTAssertEqual(cpOfferPortNote(shared: true, otherPort: .inUse, portKw: 7.2)?.text,
                       "Other port in use · about 3.6 kW")
        XCTAssertEqual(cpOfferPortNote(shared: true, otherPort: .inUse, portKw: 5.0)?.text,
                       "Other port in use · about 2.5 kW")
        XCTAssertEqual(cpOfferPortNote(shared: false, otherPort: nil, portKw: 6.0)?.text, "Full 6 kW")
        XCTAssertEqual(cpSharedHalfKw(6.6), 3.3)
    }

    func testChargingLines() {
        let nbsp = "\u{00A0}"
        XCTAssertEqual(cpChargingPortNote(kw: 6.6, moveBy: "2:15 PM", slowed: false, otherPortInUse: false),
                       CpPortNote("Charging · 6.6 kW · move\(nbsp)by\(nbsp)2:15\(nbsp)PM", slowed: false))
        XCTAssertEqual(cpChargingPortNote(kw: 6.6, moveBy: nil, slowed: false, otherPortInUse: true)?.text,
                       "Charging · 6.6 kW")
        XCTAssertEqual(cpChargingPortNote(kw: 3.3, moveBy: "2:15 PM", slowed: true, otherPortInUse: true),
                       CpPortNote("Charging slowed to 3.3 kW · other\(nbsp)port\(nbsp)in\(nbsp)use", slowed: true))
        XCTAssertEqual(cpChargingPortNote(kw: 3.3, moveBy: nil, slowed: true, otherPortInUse: false)?.text,
                       "Charging slowed to 3.3 kW")
        XCTAssertNil(cpChargingPortNote(kw: nil, moveBy: "2:15 PM", slowed: false, otherPortInUse: false))
    }

    /// F-66 (QA-44/QA-76): an open session at 0 kW for 5 min after energy was delivered. Never "car
    /// full": it could be a pause or a schedule. The move-by part as on the charging line.
    func testTheNotDrawingLine() {
        let nbsp = "\u{00A0}"
        XCTAssertEqual(cpNotDrawingPortNote(moveBy: nil),
                       CpPortNote("Not drawing power · 0 kW", slowed: false, notDrawing: true))
        XCTAssertEqual(cpNotDrawingPortNote(moveBy: "2:15 PM"),
                       CpPortNote("Not drawing power · 0 kW · move\(nbsp)by\(nbsp)2:15\(nbsp)PM", slowed: false,
                                  notDrawing: true))
        XCTAssertEqual(CP_NOT_DRAWING_SECONDS, 300)
        XCTAssertFalse(cpNotDrawingPortNote(moveBy: nil).text.lowercased().contains("full"))
    }

    /// `notDrawing` (#279 review): its own field, so a change of it is a visible change, never a
    /// number. On the wire only when true: every other note, and an older phone, reads as before.
    func testNotDrawingIsItsOwnFieldOnTheWireOnlyWhenTrue() throws {
        let plain = String(decoding: try JSONEncoder().encode(CpPortNote("Charging · 6.6 kW", slowed: false)),
                           as: UTF8.self)
        XCTAssertFalse(plain.contains("notDrawing"), plain)
        let stopped = try JSONEncoder().encode(cpNotDrawingPortNote(moveBy: nil))
        XCTAssertTrue(String(decoding: stopped, as: UTF8.self).contains("\"notDrawing\":true"))
        XCTAssertEqual(try JSONDecoder().decode(CpPortNote.self, from: stopped), cpNotDrawingPortNote(moveBy: nil))
        let old = try JSONDecoder().decode(CpPortNote.self, from: Data(#"{"text":"Charging · 0 kW","slowed":false}"#.utf8))
        XCTAssertEqual(old, CpPortNote("Charging · 0 kW", slowed: false))
        XCTAssertNil(old.notDrawing)
        XCTAssertNil(cpChargingPortNote(kw: 0, moveBy: nil, slowed: false, otherPortInUse: false)?.notDrawing)
    }

    func testTheAlerts() {
        XCTAssertEqual(cpMoveByAlert(by: "2:15 PM", charger: "SEA41-16").title, "Move your car by 2:15 PM")
        XCTAssertEqual(cpSlowedAlert(kw: 3.3, otherPortInUse: true, charger: "SEA41-16").title,
                       "Charging slowed to 3.3 kW · other port in use")
        XCTAssertEqual(cpSlowedAlert(kw: 3.3, otherPortInUse: false, charger: "SEA41-16").title,
                       "Charging slowed to 3.3 kW")
    }

    func testChargePointsOtherPortWords() {
        XCTAssertEqual(CpOtherPort(chargePoint: "inuse"), .inUse)
        XCTAssertEqual(CpOtherPort(chargePoint: "IN_USE"), .inUse)
        XCTAssertEqual(CpOtherPort(chargePoint: "available"), .available)
        XCTAssertNil(CpOtherPort(chargePoint: "unknown"))
    }

    /// A display and a Live Activity from a brain before 0.3.9 decode with no line; one with it
    /// carries it.
    func testTheNewFieldsAreOptionalOnTheWire() throws {
        var snapshot = CpSnapshot.sample
        let old = try JSONEncoder().encode(snapshot)
        XCTAssertFalse(String(decoding: old, as: UTF8.self).contains("portNote"), "an unset line is left out")
        XCTAssertNil(try JSONDecoder().decode(CpSnapshot.self, from: old).portNote)
        snapshot.portNote = CpPortNote("Full 6.6 kW", slowed: false)
        snapshot.zeroIncluded = true
        let new = try JSONDecoder().decode(CpSnapshot.self, from: try JSONEncoder().encode(snapshot))
        XCTAssertEqual(new.portNote, CpPortNote("Full 6.6 kW", slowed: false))
        XCTAssertEqual(new.zeroIncluded, true)

        var live = CpLiveContent(phase: .offer, word: "You're up", site: "Main garage", autoOn: true)
        XCTAssertNil(try JSONDecoder().decode(CpLiveContent.self, from: try JSONEncoder().encode(live)).portNote)
        live.portNote = CpPortNote("Other port in use · about 3.3 kW", slowed: true)
        XCTAssertEqual(try JSONDecoder().decode(CpLiveContent.self, from: try JSONEncoder().encode(live)).portNote,
                       live.portNote)
    }

    func testTheSettingsPatchCarriesTheNewKeys() throws {
        let body = try CpBrainSettingsPatch(avoidShared: true, includeShared: [3, 1, 3], fullSpeedOnly: false).body()
        XCTAssertEqual(String(decoding: body, as: UTF8.self),
                       #"{"avoidShared":true,"fullSpeedOnly":false,"includeShared":[1,3]}"#)
        XCTAssertThrowsError(try CpBrainSettingsPatch(includeShared: [0]).body())
    }

    func testTheStationsListReadsTheSharedFields() throws {
        let json = #"{"location":{"id":"loc-1","name":"Main garage"},"checkedAt":null,"sharedCheckedAt":"2026-12-12T09:00:00-08:00","#
            + #""sharedRead":2,"stations":[{"deviceId":1,"name":"SEA41 - 16 P1","level":"P1","ports":2,"#
            + #""maxPowerKw":6.6,"twoPort":true,"excluded":false,"autoExcluded":true,"includedShared":false,"#
            + #""shared":{"source":"measured","measuredAt":"2026-12-03T10:00:00-08:00","kw":3.3}},"#
            + #"{"deviceId":2,"name":"SEA41 - 17 P1","level":"P1","ports":2,"maxPowerKw":6.6,"twoPort":true,"#
            + #""excluded":false}]}"#
        let read = try XCTUnwrap(CpBrainLocationStations(json: Data(json.utf8)))
        XCTAssertNotNil(read.sharedCheckedAt)
        let first = try XCTUnwrap(read.stations?.first)
        XCTAssertEqual(first.shared?.source, .measured)
        XCTAssertEqual(first.shared?.kw, 3.3)
        XCTAssertNotNil(first.shared?.measuredAt)
        XCTAssertTrue(first.autoExcluded)
        let older = try XCTUnwrap(read.stations?.last)
        XCTAssertNil(older.shared, "an older brain's station")
        XCTAssertFalse(older.autoExcluded)
    }
}
