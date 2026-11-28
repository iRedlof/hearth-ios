import Foundation
import Testing
@testable import HearthKit

/// The garage row's title: simply "Garage" unless the cover has a name of its own that says
/// something else. The row keeps the full name for VoiceOver.
@Suite("Alarm garage title")
struct AlarmGarageTitleTests {
    private static let garageID = "cover.wyze_garage_door_garage_door"
    private static let now = Date(timeIntervalSince1970: 1_792_601_160)

    private static func reading(id: String = garageID, friendlyName: String?, deviceClass: String = "garage") -> HaStateReading {
        let name = friendlyName.map { #""friendly_name":"\#($0)","# } ?? ""
        let json = #"{"entity_id":"\#(id)","state":"closed","last_changed":"2026-10-21T16:20:00Z","#
            + #""attributes":{\#(name)"device_class":"\#(deviceClass)","supported_features":11}}"#
        return HaStateReading(entityID: id, json: json, checkedAt: now.addingTimeInterval(-300))
    }

    private static func row(id: String = garageID, _ reading: HaStateReading?) -> AlarmGarageRow {
        alarmGarageRow(entityID: id, reading: reading, error: nil, now: now, zone: .gmt, locale: Locale(identifier: "en_US"))
    }

    @Test("A name that says garage, in any case, reads Garage", arguments: [
        "Wyze Garage Door Garage Door", "Garage", "garage door", "GARAGE", "Left Garage", "  Garage Door  ",
    ])
    func garageNamesReadGarage(name: String) {
        #expect(alarmGarageTitle(friendlyName: name, entityID: Self.garageID) == "Garage")
    }

    @Test("No name, or only the entity id, reads Garage", arguments: ["", "   ", "\n", "cover.side", " cover.side "])
    func missingNamesReadGarage(name: String) {
        #expect(alarmGarageTitle(friendlyName: name, entityID: "cover.side") == "Garage")
    }

    @Test("A name of its own is kept", arguments: [
        ("Side gate", "Side gate"), ("Driveway", "Driveway"), ("  Side gate ", "Side gate"), ("Carport", "Carport"),
    ])
    func otherNamesAreKept(name: String, title: String) {
        #expect(alarmGarageTitle(friendlyName: name, entityID: "cover.side") == title)
    }

    @Test("The row titles a long garage name Garage and keeps the full name for VoiceOver")
    func rowTitlesALongGarageName() {
        let row = Self.row(Self.reading(friendlyName: "Wyze Garage Door Garage Door"))
        #expect(row.title == "Garage")
        #expect(row.name == "Wyze Garage Door Garage Door")
    }

    @Test("The row keeps a gate's own name")
    func rowKeepsAGateName() {
        let row = Self.row(id: "cover.side", Self.reading(id: "cover.side", friendlyName: "Side gate", deviceClass: "gate"))
        #expect(row.title == "Side gate")
        #expect(row.name == "Side gate")
    }

    @Test("A cover read with no name of its own is Garage, never its entity id", arguments: [String?.none, ""])
    func rowWithoutAFriendlyNameIsGarage(friendlyName: String?) {
        let row = Self.row(id: "cover.side", Self.reading(id: "cover.side", friendlyName: friendlyName, deviceClass: "gate"))
        #expect(row.title == "Garage")
        #expect(row.name == "Garage")
    }

    @Test("Before any reading the title comes from the entity id")
    func rowBeforeAnyReading() {
        #expect(Self.row(nil).title == "Garage")
        #expect(Self.row(id: "cover.side_gate", nil).title == "Side Gate")
    }

    @Test("A row stored before the title rule still decodes, and is titled by the same rule")
    func storedRowIsTitled() throws {
        let stored = #"{"entityID":"cover.wyze","name":"Wyze Garage Door Garage Door","state":"Closed","moving":false,"#
            + #""stale":false,"pending":false,"actionRevision":"","replacingOperation":""}"#
        let row = try JSONDecoder().decode(AlarmGarageRow.self, from: Data(stored.utf8))
        #expect(row.title == "Garage")
        #expect(row.name == "Wyze Garage Door Garage Door")
        let encoded = String(decoding: try JSONEncoder().encode(row), as: UTF8.self)
        #expect(!encoded.contains("title"))
    }
}
