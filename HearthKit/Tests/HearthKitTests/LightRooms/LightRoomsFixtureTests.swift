import CryptoKit
import Foundation
import Testing
@testable import HearthKit

@Suite("The room-tile houses Android copies byte for byte")
struct LightRoomsFixtureTests {
    @Test func fixtureIsTheParityCopy() throws {   // Android pins the same hash
        #expect(SHA256.hash(data: try LightRoomsFixture.data()).hex == LightRoomsFixture.sha256)
    }

    @Test("Every house is a reading the widget would accept", arguments: ["big", "one_room", "no_rooms", "mixed", "groups"])
    func housesAreValidReadings(name: String) throws {
        let json = try LightRoomsFixture.house(name).templateJSON
        #expect((try? validateLightsReading(json)) != nil)
    }

    @Test("The big house: 12 rooms, 47 lights, 9 on, and a 14-light bedroom with 2 offline")
    func bigHouse() throws {
        let lights = try LightRoomsFixture.house("big").lights
        #expect(lights.count == 47)
        #expect(Set(lights.compactMap(\.area)).count == 12)
        #expect(lights.filter(lightIsLit).count == 9)
        let bedroom = lights.filter { $0.area == "Painted Theatre" }
        #expect(bedroom.count == 14)
        #expect(bedroom.filter { !$0.available }.count == 2)
    }

    @Test func oneRoomAndNoRooms() throws {
        #expect(Set(try LightRoomsFixture.house("one_room").lights.map(\.area)) == ["Studio"])
        #expect(Set(try LightRoomsFixture.house("no_rooms").lights.map(\.area)) == [nil])
    }

    @Test("The mixed house holds an unknown light, an area called Other, a blank area and hidden lit lights")
    func mixedHouse() throws {
        let house = try LightRoomsFixture.house("mixed")
        let byId = Dictionary(uniqueKeysWithValues: house.lights.map { ($0.id, $0) })
        #expect(byId["light.porch_sensor_light"]?.available == false)
        #expect(byId["light.attic_lamp"]?.area == "Other")
        #expect(byId["light.box_lamp"]?.area == "  ")
        #expect(house.hidden == ["light.status_led", "light.closet_strip"])
        #expect(house.hidden.allSatisfy { byId[$0]?.on == true })
    }
}
