import Foundation
@testable import HearthKit

/// `Fixtures/lights/lights_rooms_cases.json`: the houses the 41-light parity fixture doesn't have.
/// Android copies the file byte for byte (`sha256`).
enum LightRoomsFixture {
    static let sha256 = "7f2668016e3012267b5d03574b5a413fd77ec3190af5508fc987d514a0e132fa"

    struct House {
        /// The rows as the JSON `LIGHTS_TEMPLATE` would reply with.
        let templateJSON: String
        let hidden: Set<String>
        /// The rooms to expect, in order.
        let expected: [Room]
        var lights: [Light] { lightsFromTemplate(templateJSON) }
        var rooms: [LightRoom] { lightRooms(lights, hidden: hidden) }
    }

    /// One room as both platforms expect it: `area` is nil for the lights without one.
    struct Room: Equatable, Decodable {
        let area: String?
        let on: Int, working: Int, offline: Int

        init(_ room: LightRoom) {
            area = if case .area(let name) = room.id { name } else { nil }
            on = room.onCount; working = room.lights.count; offline = room.offline.count
        }
    }

    enum FixtureError: Error { case missing, malformed(String) }

    static func data() throws -> Data {
        guard let url = Bundle.module.url(forResource: "lights_rooms_cases", withExtension: "json",
                                          subdirectory: "Fixtures/lights") else { throw FixtureError.missing }
        return try Data(contentsOf: url)
    }

    static func house(_ name: String) throws -> House {
        guard let root = try JSONSerialization.jsonObject(with: data()) as? [String: Any],
              let houses = root["houses"] as? [String: Any], let house = houses[name] as? [String: Any],
              let rows = house["template"] as? [[String: Any]], let hidden = house["hidden"] as? [String],
              let expected = house["expected"] as? [[String: Any]]
        else { throw FixtureError.malformed(name) }
        return House(templateJSON: String(decoding: try JSONSerialization.data(withJSONObject: rows), as: UTF8.self),
                     hidden: Set(hidden),
                     expected: try JSONDecoder().decode([Room].self, from: JSONSerialization.data(withJSONObject: expected)))
    }
}

/// One light for a rule's test; its id is `light.<name>`.
func roomLight(_ name: String, area: String? = "Den", on: Bool = false, percent: Int? = nil, available: Bool = true,
               since: Date? = nil) -> Light {
    Light(id: "light.\(name)", name: name, on: on, percent: percent, since: since, available: available, area: area)
}
