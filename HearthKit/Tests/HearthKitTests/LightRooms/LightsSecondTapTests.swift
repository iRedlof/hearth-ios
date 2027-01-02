import Foundation
import Testing
@testable import HearthKit

/// QA-367: the widget redraws only once Home Assistant has answered, so a second tap can land on another drawing.
@Suite("A second tap on the same spot never switches another light")
struct LightsSecondTapTests {
    private let den = openPlace(.room(denRoom), rows: ["light.a", "light.b"])

    private func refusal(_ shown: LightsPlace, _ id: String, after stored: LightsPlace?, at seconds: TimeInterval) -> LightsTapRefusal? {
        lightsTapRefusal(shown, id: id, stored: stored, now: roomsAt(seconds))
    }
    private func switched(_ shown: LightsPlace, _ id: String, at seconds: TimeInterval, stored: LightsPlace? = nil) -> LightsPlace {
        lightsPlace(shown, switching: id, stored: stored, now: roomsAt(seconds))
    }

    @Test("The same light again within 1.5 s is a double tap; later it is meant")
    func doubleTap() {
        let stored = switched(den, "light.a", at: 5)
        #expect(refusal(den, "light.a", after: stored, at: 6.4) == .doubleTap)
        #expect(refusal(den, "light.a", after: stored, at: 6.5) == nil)
        // The clock was set back.
        #expect(refusal(den, "light.a", after: stored, at: 4) == nil)
        // Another tap in between, a light's or a page key's, changes nothing about that.
        let both = switched(den, "light.b", at: 5.5, stored: stored)
        #expect(refusal(den, "light.a", after: both, at: 6.4) == .doubleTap && refusal(den, "light.b", after: both, at: 6.9) == .doubleTap)
    }

    @Test("Two lights tapped one right after the other are both meant")
    func twoLights() {
        #expect(refusal(den, "light.b", after: switched(den, "light.a", at: 5), at: 5.3) == nil)
        #expect(refusal(den, "light.a", after: nil, at: 5) == nil)
    }

    @Test("A home with one room: its planned order came on screen while the first tap waited")
    func plannedOrder() {
        // Held with b first; the drawing planned for second 120 has a first.
        let held = openPlace(.room(denRoom), rows: ["light.b", "light.a"])
        let stored = switched(held, "light.b", at: 119)
        let returned = LightsPlace(view: .room(denRoom), page: 0, roomsPage: 0, roomOrder: [], roomRows: ["light.a", "light.b"], touchedAt: .distantPast)
        #expect(refusal(returned, "light.a", after: stored, at: 121) == .otherLight)
        #expect(refusal(returned, "light.b", after: stored, at: 121) == nil)
        #expect(refusal(returned, "light.a", after: stored, at: 148.9) == .otherLight && refusal(returned, "light.a", after: stored, at: 149) == nil)
        // The same order: nothing moved.
        let same = LightsPlace(view: .room(denRoom), page: 0, roomsPage: 0, roomOrder: [], roomRows: ["light.b", "light.a"], touchedAt: .distantPast)
        #expect(refusal(same, "light.a", after: stored, at: 121) == nil)
    }

    @Test("The light last tapped is gone and the others moved up")
    func tappedIsGone() {
        let stored = switched(den, "light.a", at: 5), without = openPlace(.room(denRoom), rows: ["light.b"], at: 5)
        #expect(refusal(without, "light.b", after: stored, at: 7) == .otherLight)
        #expect(refusal(without, "light.b", after: stored, at: 35) == nil)
    }

    @Test("Another room, or a tap that moved around since, is no second tap")
    func elsewhere() {
        let stored = switched(den, "light.a", at: 5), kitchen = openPlace(.room(kitchenRoom), rows: ["light.k"], at: 6)
        #expect(refusal(kitchen, "light.k", after: stored, at: 7) == nil)
        #expect(refusal(openPlace(.room(denRoom), rows: ["light.b"]), "light.b", after: lightsPlace(stored, after: .page(0), now: roomsAt(6)), at: 7) == nil)
    }

    @Test("A light its drawing doesn't list sends nothing")
    func unknownLight() { #expect(refusal(den, "light.k", after: nil, at: 5) == .otherLight) }

    @Test("Two quick taps on a room's tile open it and switch nothing; from 1 s on a light's tap is meant", arguments: [false, true])
    func roomTileTwice(redrawn: Bool) throws {
        let record = LightsPlaceRecord(lightsDirectory: emptyLightsDirectory())
        let homes = lightRooms([roomLight("a"), roomLight("b"), roomLight("k", area: "Kitchen")], hidden: [])
        let open = LightsControl(place: openPlace(.rooms, rows: ["light.a", "light.b"]), move: .open(.room(denRoom)))
        try record.moved(open, now: roomsAt(10))
        // The room's first drawing, or one more after it.
        let first = record.toDraw(rooms: homes, clock: { roomsAt(10.3) })
        let shown = LightsControl(place: redrawn ? record.toDraw(rooms: homes, clock: { roomsAt(10.6) }) : first)
        let before = try record.load()
        #expect(try record.switched("light.a", shown, now: roomsAt(10.9)) == .justOpened)
        #expect(try record.load() == before)
        #expect(try record.switched("light.a", shown, now: roomsAt(11.1)) == nil)
        // That tap was sent: the next light may follow at once.
        #expect(try record.switched("light.b", shown, now: roomsAt(11.2)) == nil)
    }

    @Test("A room opened long ago, a page key and Back leave a light's tap alone, and so does a clock set back")
    func openedBefore() {
        let opened = lightsPlace(openPlace(.rooms, rows: ["light.a", "light.b"]), after: .open(.room(denRoom)), now: roomsAt(10))
        #expect(refusal(den, "light.a", after: opened, at: 10) == .justOpened && refusal(den, "light.a", after: opened, at: 11) == nil)
        #expect(refusal(den, "light.a", after: opened, at: 100) == nil && refusal(den, "light.a", after: opened, at: 9) == nil)
        for move in [LightsMove.page(1), .back] {
            #expect(refusal(den, "light.a", after: lightsPlace(opened, after: move, now: roomsAt(10.2)), at: 10.4) == nil)
        }
    }

    @Test("In the record: a refused tap stores nothing, a sent one holds its view")
    func stored() throws {
        let record = LightsPlaceRecord(lightsDirectory: emptyLightsDirectory()), control = LightsControl(place: den)
        #expect(try record.switched("light.a", control, now: roomsAt(130)) == nil)
        let first = try record.load()
        #expect(first?.view == .room(denRoom) && first?.touchedAt == roomsAt(130))
        #expect(try record.switched("light.a", control, now: roomsAt(131)) == .doubleTap)
        #expect(try record.load() == first)
        // A page key on an older drawing doesn't forget the light switched just now.
        try record.moved(LightsControl(place: den, move: .page(1)), now: roomsAt(131))
        #expect(try record.load()?.page == 1)
        #expect(try record.switched("light.a", control, now: roomsAt(131.2)) == .doubleTap)
        #expect(try record.switched("light.a", control, now: roomsAt(131.5)) == nil)
    }
}
