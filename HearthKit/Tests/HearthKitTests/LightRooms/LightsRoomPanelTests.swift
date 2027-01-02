import Foundation
import Testing
@testable import HearthKit

@Suite("What the Lights widget shows with a good reading")
struct LightsRoomPanelTests {
    @Test("Rooms: counts, rooms with something on first, Other last")
    func rooms() {
        let shown = roomPanel(lightsReading(smallHouse(on: "kx")))
        #expect(shown.title == .home && shown.part == nil)
        #expect(shown.status == LightsStatus(["2 on", "2"], .lit) && shown.total == "of 4")
        #expect(shown.checked == "10:00 AM" && shown.showsReload)
        #expect(shown.words == ["Kitchen: 1 on", "Den: Off", "Other: 1 on"])
        #expect(shown.tiles.map(\.opens) == [kitchenRoom, denRoom, LightRoomID.none])
        #expect(shown.tiles.map(\.kind) == [.opens(isLit: true), .opens(isLit: false), .opens(isLit: true)])
        #expect(shown.prompt == nil && shown.notice == nil)
        #expect(roomPanel(lightsReading(smallHouse(on: ""))).status == LightsStatus(["All off · 4", "All off"], .quiet))
    }

    @Test("A room: its name, its own count, its lights by name")
    func room() {
        let shown = roomPanel(lightsReading(smallHouse(on: "ak")), place: openPlace(.room(denRoom)))
        #expect(shown.title == .back("Den"))
        #expect(shown.status == LightsStatus(["1 on", "1"], .lit) && shown.total == "of 2")
        #expect(shown.tiles.map(\.readings) == [["On · 80%", "80%"], ["Off"]])
        #expect(shown.tiles.map(\.tap) == [.toggle(id: "light.a", turnOn: false), .toggle(id: "light.b", turnOn: true)])
        #expect(roomPanel(lightsReading(smallHouse(on: "b")), place: openPlace(.room(denRoom))).tiles[1].readings == ["On"])
    }

    @Test("Pages: a room says which one, the rooms don't; a page past the end is the last")
    func pages() {
        let house = lightsReading(smallHouse(on: ""))
        let second = roomPanel(house, place: openPlace(.room(denRoom), page: 1), perPage: 1)
        #expect(second.part == "2/2" && second.words == ["b: Off"] && second.page == 1 && second.pageCount == 2)
        #expect(roomPanel(house, place: openPlace(.room(denRoom), page: 9), perPage: 1).place.page == 1)
        let rooms = roomPanel(house, place: openPlace(.rooms, page: 1), perPage: 2)
        #expect(rooms.part == nil && rooms.words == ["Other: Off"])
    }

    @Test("Offline lights: one cell in their room, a note on the rooms view, never counted")
    func offline() {
        let house = lightsReading(smallHouse(on: "a", offline: "bk")), shown = roomPanel(house)
        #expect(shown.total == "of 2" && shown.offline == "2 offline")
        #expect(shown.words == ["Den: 1 on", "Kitchen: Offline", "Other: Off"])
        #expect(shown.tile("Kitchen")?.isDimmed == true && shown.tile("Kitchen")?.opens == kitchenRoom)
        let room = roomPanel(house, place: openPlace(.room(denRoom)))
        #expect(room.words == ["a: On · 80%", "b: Offline · 1"] && room.offline == nil)
        #expect(room.tiles[1].tap == .nothing && room.tiles[1].kind == .offline)
        let dead = roomPanel(house, place: openPlace(.room(kitchenRoom)))
        #expect(dead.status == nil && dead.words == ["k: Offline · 1"])
        // Every light offline never says All off.
        let silent = roomPanel(lightsReading(smallHouse(on: "", offline: "abkx")))
        #expect(silent.status == LightsStatus(["4 offline", "Offline"], .quiet) && silent.offline == nil)
    }

    @Test("A house with one room is that room, titled Lights")
    func oneRoom() {
        let shown = roomPanel(lightsReading([roomLight("a", on: true, percent: 80), roomLight("b")]), perPage: 1)
        #expect(shown.title == .home && shown.part == nil && shown.words == ["a: On · 80%"])
    }

    @Test func hiddenLightsCountNowhere() {
        let shown = roomPanel(lightsReading(smallHouse(on: "ak")), hidden: ["light.k", "light.b"])
        #expect(shown.total == "of 2" && shown.words == ["Den: 1 on", "Other: Off"])
    }

    @Test("The screen reader hears every tile and count in full")
    func spoken() {
        let shown = roomPanel(lightsReading(smallHouse(on: "a", offline: "b")))
        #expect(shown.tiles.map(\.spoken) == ["Den, 1 on of 1, 1 offline, opens room", "Kitchen, all off, opens room", "Other, all off, opens room"])
        #expect(shown.spokenHeader(showsStamp: true) == "1 on of 3, 1 offline")
        #expect(shown.spokenHeader(showsStamp: false) == "1 on of 3, 1 offline, checked 10:00 AM")
        #expect(roomPanel(lightsReading(smallHouse(on: "", offline: "k"))).tile("Kitchen")?.spoken == "Kitchen, 1 offline, opens room")
        #expect(roomPanel(lightsReading(smallHouse(on: "a")), place: openPlace(.room(denRoom))).tiles.map(\.spoken) == ["a, On, 80%", "b, Off"])
    }

    @Test("A light that was tapped waits, dimmed, and shows its real state; the others stay live")
    func waiting() {
        func den(on: String, at seconds: TimeInterval = 1) -> LightsRoomTile {
            roomPanel(lightsReading(smallHouse(on: on)), pending: ["light.b": LightPending(turnOn: true, at: roomsT0)], place: openPlace(.room(denRoom)),
                      at: seconds).tiles[1]
        }
        let tile = den(on: "a")
        #expect(tile.readings == ["Turning on…", "Turning on"] && tile.kind == .light(isLit: false, rgb: nil) && tile.isDimmed)
        #expect(tile.tap == .toggle(id: "light.b", turnOn: true) && tile.spoken == "b, Turning on…")
        #expect(den(on: "ab").readings == ["On"])
        #expect(den(on: "a", at: 10).readings == ["Off"])
    }

    @Test("Names lose spaces nobody can see; a light with a blank name shows its id")
    func names() {
        let lights = [Light(id: "light.a", name: " Flora  Lamp", on: true, percent: nil, since: nil, area: " Big  Den"),
                      Light(id: "light.b", name: " ", on: false, percent: nil, since: nil, area: " Big  Den"), roomLight("k", area: "Kitchen")]
        #expect(roomPanel(lightsReading(lights)).tiles.map(\.name) == ["Big Den", "Kitchen"])
        #expect(roomPanel(lightsReading(lights), place: openPlace(.room(.area(" Big  Den")))).tiles.map(\.name) == ["Flora Lamp", "light.b"])
    }
}

@Suite("What stands in for the tiles")
struct LightsRoomPromptTests {
    private func bare(_ state: TileSnapshotState) -> LightsSnapshot {
        LightsSnapshot(summary: lightsSummary([], now: roomsT0), checkedAt: "", state: state)
    }

    @Test("Not set up, checking, no lights, all hidden, a first read that failed")
    func messages() {
        let setup = roomPanel(bare(.setup)), hidden = roomPanel(lightsReading([roomLight("a", on: true)]), hidden: ["light.a"])
        let shown = [setup, roomPanel(bare(.loading)), roomPanel(lightsReading([])), hidden, roomPanel(failedReading([]))]
        #expect(shown.map(\.prompt?.message) == ["Connect Home Assistant", "Checking…", "No lights found", "No lights to show", "Can't reach Home Assistant"])
        #expect(shown.map(\.prompt?.action) == [.connect, nil, nil, nil, nil])
        #expect(shown.map(\.showsReload) == [false, true, true, true, true])
        for panel in shown { #expect(panel.title == .home && panel.status == nil && panel.tiles.isEmpty && panel.notice == nil) }
    }

    @Test("Signed out in an open room: the message and its key, and no back key with nothing to go back from")
    func signedOut() {
        let shown = roomPanel(failedReading(smallHouse(on: "a"), "Signed out. Sign in again"), place: openPlace(.room(denRoom)))
        #expect(shown.prompt == PanelPrompt(message: "Signed out. Sign in again", action: .signIn))
        #expect(shown.title == .home && shown.tiles.isEmpty && shown.notice == nil && shown.status == nil)
    }
}

@Suite("Old and last-known lights say \"was\"")
struct LightsRoomOldTests {
    private let time = widgetClock(roomsT0)

    @Test("From 20 minutes on: was, dimmed, no amber; a light in its room can still be switched")
    func old() {
        let house = lightsReading(smallHouse(on: "a"))
        #expect(roomPanel(house, at: 1_199).status?.tone == .lit)
        let shown = roomPanel(house, at: 1_200)
        #expect(shown.status == LightsStatus(["1 on at \(time)", "was 1 on"], .was))
        #expect(shown.total == nil && shown.checked == nil && shown.offline == nil && shown.notice == nil)
        #expect(shown.words == ["Den: was 1 on", "Kitchen: was off", "Other: was off"])
        #expect(shown.tiles.allSatisfy { $0.isDimmed && $0.kind == .opens(isLit: false) })
        #expect(roomPanel(house, place: openPlace(.room(denRoom), at: 1_199), at: 1_200).tiles[0].tap == .toggle(id: "light.a", turnOn: false))
        #expect(roomPanel(lightsReading(smallHouse(on: "")), at: 1_200).status == LightsStatus(["All off at \(time)", "was all off"], .was))
    }

    @Test("Home Assistant down: the same words with the notice; rooms open, no light takes a tap")
    func down() {
        let shown = roomPanel(failedReading(smallHouse(on: "a")))
        #expect(shown.notice == "Can't reach Home Assistant" && shown.showsReload)
        #expect(shown.status == LightsStatus(["1 on at \(time)", "was 1 on"], .was))
        #expect(shown.tiles.map(\.opens) == [denRoom, kitchenRoom, LightRoomID.none])
        let room = roomPanel(failedReading(smallHouse(on: "a")), place: openPlace(.room(denRoom)))
        #expect(room.words == ["a: was on", "b: was off"] && room.title == .back("Den"))
        #expect(room.tiles.allSatisfy { $0.tap == .nothing && $0.isDimmed })
    }

    @Test("A failed read after a good one, as Hearth maps it, keeps what was on")
    func mapped() throws {
        let config = HaConfig(baseUrl: "https://home.example", token: "inert", entityId: "")
        let good = mapLightsSnapshot(config, reply: .success(try LightRoomsFixture.house("one_room").templateJSON), now: roomsT0)
        let failed = mapLightsSnapshot(config, reply: .failure(HaError("Can't reach Home Assistant")), previous: good, now: roomsAt(60))
        #expect(good.lastReading?.askedAt == roomsT0 && good.lastReading?.lights == good.lights)
        #expect(failed.state == .failed && failed.lastReading == good.lastReading)
        #expect(failed.lights.allSatisfy { !$0.available })
    }
}
