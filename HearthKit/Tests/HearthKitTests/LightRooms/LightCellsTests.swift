import Testing
@testable import HearthKit

private func den(_ lights: Int, offline: Int = 0) -> LightRoom {
    LightRoom(id: .area("Den"), lights: (0..<lights).map { roomLight("Lamp \($0)") },
              offline: (0..<offline).map { roomLight("Dead \($0)", available: false) })
}

private func pages(_ room: LightRoom, perPage: Int) -> [[LightCell]] { lightCellPages(roomLightCells(room), perPage: perPage) }

private func names(_ page: [LightCell]) -> [String] {
    page.map { cell in
        switch cell {
        case .light(let light): light.name
        case .offline(let lights): "offline \(lights.count)"
        case .room(let room): "\(room.id)"
        }
    }
}

@Suite("Rooms and lights are split into pages")
struct LightCellsTests {
    @Test func aRoomThatFitsHasOnePage() {
        #expect(pages(den(6), perPage: 6).map(names) == [["Lamp 0", "Lamp 1", "Lamp 2", "Lamp 3", "Lamp 4", "Lamp 5"]])
    }

    @Test("Offline lights share one cell after the last light, on a page of its own when the last one is full")
    func offlineCell() {
        #expect(pages(den(2, offline: 3), perPage: 6).map(names) == [["Lamp 0", "Lamp 1", "offline 3"]])
        #expect(pages(den(6, offline: 1), perPage: 6).map(\.count) == [6, 1])
        #expect(pages(den(0, offline: 2), perPage: 6).map(names) == [["offline 2"]])
    }

    @Test("Nothing to show is one empty page, and a page size of zero is read as one")
    func edges() {
        #expect(pages(den(0), perPage: 6) == [[]])
        #expect(pages(den(2), perPage: 0).map(\.count) == [1, 1])
    }

    @Test("No light is lost or shown twice, whatever the page size", arguments: 1...15)
    func everyLightOnce(perPage: Int) throws {
        for name in ["big", "one_room", "no_rooms", "mixed"] {
            for room in try LightRoomsFixture.house(name).rooms {
                let pages = pages(room, perPage: perPage)
                #expect(pages.allSatisfy { !$0.isEmpty && $0.count <= perPage })
                let shown = pages.flatMap { $0 }.flatMap { cell -> [Light] in
                    switch cell {
                    case .light(let light): [light]
                    case .offline(let lights): lights
                    case .room: []
                    }
                }
                #expect(shown == room.lights + room.offline)
            }
        }
    }
}
