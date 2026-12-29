import Foundation
import Testing
@testable import HearthKit

@Suite("The lights of an open room never move under a thumb")
struct LightsRoomRowsTests {
    private func den(on: String = "", offline: String = "", gone: String = "") -> LightsSnapshot {
        lightsReading("abcd".filter { !gone.contains($0) }.map(String.init).map {
            roomLight($0, area: "Den", on: on.contains($0), available: !offline.contains($0))
        } + [roomLight("k", area: "Kitchen")])
    }
    private func room(_ house: LightsSnapshot, _ place: LightsPlace, at seconds: TimeInterval = 5, hidden: Set<String> = []) -> LightsRoomPanel {
        roomPanel(house, hidden: hidden, place: place, at: seconds)
    }
    /// The Den as its tile opened it from `house`, stored as the tap does.
    private func opened(_ house: LightsSnapshot) throws -> LightsPlace {
        guard case .open(let room, let from) = try #require(roomPanel(house).tile("Den")).tap else { throw CancellationError() }
        return lightsPlace(from, after: .open(.room(room)), now: roomsT0)
    }

    @Test("A light that stops reporting right after the room was opened keeps its cell, reads Unavailable and takes no tap")
    func unavailableKeepsItsPlace() throws {
        let place = try opened(den(on: "b")), shown = room(den(offline: "b"), place)
        #expect(shown.words == ["a: Off", "b: Unavailable", "c: Off", "d: Off"])
        #expect(shown.tiles[1].tap == .nothing && shown.tiles[1].spoken == "b, Unavailable")
        #expect(room(den(on: "b"), place).words == ["a: Off", "b: On", "c: Off", "d: Off"])
        // After another tap in the room it still keeps its cell.
        let tapped = lightsPlace(shown.place, switching: "light.a", stored: place, now: roomsAt(5))
        #expect(room(den(offline: "bc"), tapped, at: 100).words == ["a: Off", "b: Unavailable", "c: Unavailable", "d: Off"])
    }

    @Test("Lights going on and off never change the order in the room, held or not")
    func orderStays() throws {
        let place = try opened(den())
        for on in ["", "d", "bd", "abcd", "a"] {
            #expect(room(den(on: on), place).tiles.map(\.name) == ["a", "b", "c", "d"])
            #expect(lightRooms(den(on: on).lights, hidden: []).first { $0.id == denRoom }?.lights.map(\.name) == ["a", "b", "c", "d"])
        }
    }

    @Test("One that was offline when the room was opened is in the Offline cell; back again it joins at the end")
    func offlineBefore() throws {
        let place = try opened(den(offline: "b"))
        #expect(room(den(offline: "b"), place).words == ["a: Off", "c: Off", "d: Off", "b: Offline · 1"])
        #expect(room(den(), place).words == ["a: Off", "c: Off", "d: Off", "b: Off"])
    }

    @Test("One that Home Assistant removed, or somebody hid, leaves")
    func removed() throws {
        let place = try opened(den())
        #expect(room(den(gone: "b"), place).tiles.map(\.name) == ["a", "c", "d"])
        #expect(room(den(), place, hidden: ["light.b"]).tiles.map(\.name) == ["a", "c", "d"])
    }

    @Test("When the two minutes end a home's only room sorts again: unavailable lights go to the Offline cell")
    func afterTheHold() throws {
        let place = try opened(den()), house = lightsReading([roomLight("a", available: false), roomLight("b")])
        #expect(room(house, place, at: 119).words == ["a: Unavailable", "b: Off"])
        #expect(room(house, place, at: 120).words == ["b: Off", "a: Offline · 1"])
    }

    @Test("Back forgets the room's lines")
    func back() throws {
        #expect(lightsPlace(try opened(den()), after: .back, now: roomsAt(3)).roomRows.isEmpty)
    }
}
