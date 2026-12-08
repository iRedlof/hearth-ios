import Foundation
import Testing
@testable import HearthCore

@Suite("Pick your place: Home Assistant's zones, no typing")
struct HaZoneTests {
    private func zone(_ id: String, _ name: String, lat: Double? = 47.6, passive: Bool = false) -> [String: Any] {
        var attributes: [String: Any] = ["friendly_name": name, "longitude": -122.3, "passive": passive]
        if let lat { attributes["latitude"] = lat }
        return ["entity_id": id, "state": "0", "attributes": attributes]
    }

    @Test("work first, other places, then home; passive or unplaced zones are left out")
    func order() throws {
        let rows: [[String: Any]] = [
            zone("zone.home", "Home"), zone("zone.gym", "Gym"), zone("zone.office", "Work"),
            zone("zone.hidden", "Hidden", passive: true), zone("zone.broken", "Broken", lat: nil),
            ["entity_id": "sensor.x", "state": "1", "attributes": ["latitude": 1, "longitude": 2]],
        ]
        let json = String(data: try JSONSerialization.data(withJSONObject: rows), encoding: .utf8)!
        #expect(haZones(json).map(\.id) == ["zone.office", "zone.gym", "zone.home"])
        #expect(haZones(json).last?.isHome == true)
        #expect(CpPlaceText.zone(haZones(json)[0]) == "Near Work")
    }

    @Test("an error body offers none")
    func errorBody() {
        #expect(haZones(#"{"message":"401"}"#).isEmpty)
    }
}
