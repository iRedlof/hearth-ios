import Testing
@testable import HearthKit

@Suite("Lights are grouped into rooms: lit rooms first, then A to Z")
struct LightRoomsTests {
    @Test("The parity house: 8 rooms, 3 on, 32 working, 3 offline")
    func parityHouse() {
        let rooms = lightRooms(fixtureLights, hidden: autoHiddenA)
        #expect(rooms.map(\.id) == ["Kitchen", "Living", "Office", "Bedroom", "Dining", "Garage", "Hall", "Porch"].map(LightRoomID.area))
        #expect(rooms.map(\.onCount) == [1, 1, 1, 0, 0, 0, 0, 0])
        #expect(rooms.reduce(0) { $0 + $1.lights.count } == 32)
        #expect(rooms.map(\.offline.count) == [0, 0, 0, 1, 0, 1, 0, 1])
    }

    @Test("The big house: 8 lit rooms A to Z, then 4 dark ones A to Z")
    func bigHouse() throws {
        #expect(try LightRoomsFixture.house("big").rooms.map(\.id) == [
            "Barn Attic", "Dancer Room", "Flower Room", "Front Tower", "Grand Pavilion", "Kitchen", "Lounge Room", "Painted Theatre",
            "Garage", "Hallway", "Library Room", "Office",
        ].map(LightRoomID.area))
    }

    @Test("Lights with no area come last, even with one on; a real area called Other is its own room")
    func mixedHouse() throws {
        let rooms = try LightRoomsFixture.house("mixed").rooms
        #expect(rooms.map(\.id) == [.area("Kitchen"), .area("Other"), .area("Porch"), .area("Shed"), .none])
        #expect(rooms.last?.onCount == 1)
        #expect(rooms.last?.lights.map(\.id) == ["light.box_lamp", "light.hall_lamp"])   // a blank area is no area
    }

    @Test("Hidden lights are nowhere, and a room of only hidden lights is no room")
    func hiddenLights() throws {
        let house = try LightRoomsFixture.house("mixed")
        let shown = house.rooms.flatMap { $0.lights + $0.offline }.map(\.id)
        #expect(house.hidden.isDisjoint(with: shown))
        #expect(!house.rooms.map(\.id).contains(.area("Closet")))
        #expect(house.rooms.first?.onCount == 1)   // not 2: the status LED is hidden
    }

    @Test("Unavailable and unknown lights are offline, apart from the room's working lights")
    func offlineLights() throws {
        let rooms = try LightRoomsFixture.house("mixed").rooms
        let porch = try #require(rooms.first { $0.id == .area("Porch") })
        #expect(porch.lights.map(\.id) == ["light.sample_3"])
        #expect(porch.offline.map(\.id) == ["light.porch_sensor_light"])
        let shed = try #require(rooms.first { $0.id == .area("Shed") })
        #expect(shed.lights.isEmpty)
        #expect(shed.offline.count == 1)
    }

    @Test("An offline light that says on doesn't light its room")
    func offlineLightIsNeverOn() {
        #expect(lightRooms([roomLight("a", on: true, available: false)], hidden: []).map(\.onCount) == [0])
    }

    @Test("Switching a light never moves it within its room")
    func lightsKeepTheirPlace() throws {
        let off = lightRooms([roomLight("Lamp 10"), roomLight("Lamp 2"), roomLight("Lamp 1")], hidden: [])
        let on = lightRooms([roomLight("Lamp 10", on: true), roomLight("Lamp 2"), roomLight("Lamp 1")], hidden: [])
        #expect(try #require(off.first).lights.map(\.name) == ["Lamp 1", "Lamp 2", "Lamp 10"])
        #expect(try #require(on.first).lights.map(\.name) == ["Lamp 1", "Lamp 2", "Lamp 10"])
    }

    @Test("Two lights with one name are in id order, however they are reported")
    func sameNamedLights() throws {
        let a = Light(id: "light.a", name: "Lamp", on: false, percent: nil, since: nil, area: "Den")
        let b = Light(id: "light.b", name: "Lamp", on: false, percent: nil, since: nil, area: "Den")
        for lights in [[a, b], [b, a]] {
            #expect(try #require(lightRooms(lights, hidden: []).first).lights.map(\.id) == ["light.a", "light.b"])
        }
    }

    @Test("Two areas that differ only in case keep one order")
    func sameNamedRooms() {
        for _ in 0..<50 {   // a dictionary's order changes from one to the next
            #expect(lightRooms([roomLight("a", area: "den"), roomLight("b", area: "Den"), roomLight("c", area: "DEN")], hidden: [])
                .map(\.id) == ["DEN", "Den", "den"].map(LightRoomID.area))
        }
    }

    @Test("Every house gives the room order and counts Android expects too", arguments: ["big", "one_room", "no_rooms", "mixed"])
    func expectedRooms(name: String) throws {
        let house = try LightRoomsFixture.house(name)
        #expect(house.rooms.map(LightRoomsFixture.Room.init) == house.expected)
        #expect(!house.expected.isEmpty)
    }

    @Test func noLightsNoRooms() { #expect(lightRooms([], hidden: []).isEmpty) }
}
