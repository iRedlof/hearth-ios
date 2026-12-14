import CryptoKit
import Foundation
import Testing
@testable import HearthKit

extension SHA256Digest {
    /// Lowercase hex, the form `shasum -a 256` prints.
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

@Suite("The 41-light parity fixture Android copies byte for byte")
struct LightsParityFixtureTests {
    @Test func fixtureIsTheParityCopy() throws {   // Android pins the same hash
        #expect(SHA256.hash(data: try LightsParityFixture.data()).hex == LightsParityFixture.sha256)
    }

    @Test func fixtureShape() throws {
        let lights = lightsFromTemplate(try LightsParityFixture.templateJSON())
        #expect(lights.count == 41)
        #expect(Set(lights.compactMap(\.area)).count == 8)
        #expect(lights.filter { $0.available && $0.on }.count == 4)      // 3 + the Coffee Plug LED
        #expect(lights.filter { !$0.available }.map(\.id).sorted() == ["light.closet_light", "light.string_lights", "light.workbench_strip"])
        #expect(lights.first { $0.id == "light.kitchen_island" }?.percent == 80)
        #expect(lights.first { $0.id == "light.desk_lamp" }?.dimmable == false)
        #expect(lights.first { $0.id == "light.floor_lamp" }?.dimmable == true)
    }

    @Test("Every template row passes the reading check a cached reading must pass")
    func templateIsAValidReading() throws {
        #expect((try? validateLightsReading(try LightsParityFixture.templateJSON())) != nil)
    }

    @Test("The entity registry holds 41 lights, 9 other entities and the disabled porch LED")
    func entityRegistryShape() throws {
        let rows = try #require(try JSONSerialization.jsonObject(with: LightsParityFixture.entityRegistryJSON()) as? [[String: Any]])
        let ids = rows.compactMap { $0["entity_id"] as? String }
        #expect(rows.count == 51)
        #expect(Set(ids).count == 51)
        #expect(ids.filter { $0.hasPrefix("light.") }.count == 42)
        let lightIds = Set(lightsFromTemplate(try LightsParityFixture.templateJSON()).map(\.id))
        #expect(Set(ids.filter { $0.hasPrefix("light.") }).subtracting(lightIds) == ["light.porch_motion_led"])
        let porch = try #require(rows.first { $0["entity_id"] as? String == "light.porch_motion_led" })
        #expect(porch["disabled_by"] as? String == "integration")
        #expect(porch["device_id"] is NSNull)
        let led = try #require(rows.first { $0["entity_id"] as? String == "light.coffee_plug_led" })
        #expect(led["device_id"] as? String == "dev_coffee_plug")
        #expect(led["entity_category"] as? String == "config")
        #expect(led["original_name"] as? String == "LED")
    }

    @Test("The device registry holds the 8 devices, none renamed by the user")
    func deviceRegistryShape() throws {
        let rows = try #require(try JSONSerialization.jsonObject(with: LightsParityFixture.deviceRegistryJSON()) as? [[String: Any]])
        #expect(rows.count == 8)
        #expect(rows.allSatisfy { $0["name_by_user"] is NSNull })
        #expect(rows.first { $0["id"] as? String == "dev_hall_thermostat" }?["name"] as? String == "Hall Thermostat")
    }

    @Test func scenarioBManualChoices() throws {
        #expect(try LightsParityFixture.scenarioBManual() == [
            "light.living_tv_backlight": "manualShown",
            "light.hall_thermostat_screen": "manualShown",
            "light.window_candles": "manualHidden",
        ])
    }
}
