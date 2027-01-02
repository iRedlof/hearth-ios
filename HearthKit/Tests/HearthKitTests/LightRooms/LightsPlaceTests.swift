import Foundation
import Testing
@testable import HearthKit

private let den = denRoom, kitchen = kitchenRoom, attic = LightRoomID.area("Attic")

/// Attic, Den and Kitchen, one lamp each; `lit` names the rooms with it on.
private func house(lit: Set<String> = [], rooms: [String?] = ["Attic", "Den", "Kitchen"]) -> [LightRoom] {
    lightRooms(rooms.map { roomLight("\($0 ?? "Loose") lamp", area: $0, on: lit.contains($0 ?? "Loose")) }, hidden: [])
}

private func place(_ view: LightsPlace.View, page: Int = 0, roomsPage: Int = 0, order: [LightRoomID] = [attic, den, kitchen]) -> LightsPlace {
    LightsPlace(view: view, page: page, roomsPage: roomsPage, roomOrder: order, touchedAt: roomsT0)
}

private func resolve(_ stored: LightsPlace?, _ rooms: [LightRoom], at seconds: TimeInterval) -> LightsPlace {
    resolvedLightsPlace(stored, rooms: rooms, now: roomsAt(seconds))
}

private func move(_ shown: LightsPlace, _ move: LightsMove, at seconds: TimeInterval) -> LightsPlace {
    lightsPlace(shown, after: move, now: roomsAt(seconds))
}

@Suite("The Lights widget remembers the open room and returns after two idle minutes")
struct LightsPlaceTests {
    @Test func nothingStoredShowsTheRooms() {
        let shown = resolve(nil, house(), at: 0)
        #expect(shown.view == .rooms && shown.page == 0 && !shown.isHeld)
    }

    @Test("A room stays open for 120 seconds after the last tap, not longer; then the first rooms page shows")
    func idleReturn() {
        let inside = place(.room(den), page: 2, roomsPage: 1)
        let before = resolve(inside, house(), at: 119.9), after = resolve(inside, house(), at: 120)
        #expect(before.view == .room(den) && before.page == 2 && before.touchedAt == roomsT0)
        #expect(after.view == .rooms && after.page == 0)
        #expect(resolve(place(.rooms, page: 1), house(), at: 120).page == 0)
    }

    @Test("A place from before the clock moved back is forgotten, not kept to reopen later")
    func aClockSetBack() {
        let forgotten = resolve(place(.room(den), page: 3), house(lit: ["Kitchen"]), at: -60)
        #expect(forgotten.view == .rooms && forgotten.roomOrder == [kitchen, attic, den])
        let later = resolve(forgotten, house(), at: 5)
        #expect(later.view == .rooms && later.roomOrder == [attic, den, kitchen])
    }

    @Test("A light going on or off keeps the room and the page (L-1)")
    func switchingALightStays() {
        let shown = resolve(place(.room(den), page: 1), house(lit: ["Den", "Kitchen"]), at: 5)
        #expect(shown.view == .room(den) && shown.page == 1)
    }

    @Test func aRoomThatIsGoneShowsTheRooms() {
        let shown = resolve(place(.room(den), page: 3, roomsPage: 1), house(rooms: ["Attic", "Kitchen"]), at: 5)
        #expect(shown.view == .rooms && shown.page == 1)
        #expect(resolve(place(.room(den)), [], at: 5).view == .rooms)
    }

    @Test("A house with one room is always in it, on its first page once idle")
    func oneRoom() {
        let one = house(rooms: ["Den"])
        #expect(resolve(nil, one, at: 0).view == .room(den))
        #expect(resolve(place(.rooms), one, at: 5).view == .room(den))
        #expect(resolve(place(.room(den), page: 1), one, at: 5).page == 1)
        #expect(resolve(place(.room(den), page: 1), one, at: 120).page == 0)
        #expect(resolve(nil, house(rooms: [nil]), at: 0).view == .room(.none))
    }
}

@Suite("A tap moves the Lights widget between its rooms")
struct LightsMoveTests {
    @Test("Opening a room remembers the rooms page; Back returns to it")
    func openAndBack() {
        let open = move(place(.rooms, page: 1), .open(.room(den)), at: 9)
        #expect(open == LightsPlace(view: .room(den), page: 0, roomsPage: 1, roomOrder: [attic, den, kitchen], touchedAt: roomsAt(9), wasHeld: true,
                                    openedAt: roomsAt(9)))
        let back = move(place(.room(den), page: 2, roomsPage: 1), .back, at: 9)
        #expect(back.view == .rooms && back.page == 1 && back.touchedAt == roomsAt(9))
    }

    @Test("Turning a page keeps the view and where Back goes, and restarts the two minutes")
    func turningAPage() {
        let shown = move(place(.room(den), roomsPage: 2), .page(1), at: 100)
        #expect(shown.view == .room(den) && shown.page == 1 && shown.roomsPage == 2)
        #expect(resolve(shown, house(), at: 219).view == .room(den))
        #expect(resolve(shown, house(), at: 220).view == .rooms)
        #expect(move(place(.room(den)), .page(-1), at: 9).page == 0)
    }

    @Test("Open, redraw, turn a page, redraw, Back: the rooms page you left")
    func wholeVisit() {
        let rooms = house(), open = move(place(.rooms, page: 2), .open(.room(den)), at: 1)
        let drawn = resolve(move(resolve(open, rooms, at: 2), .page(5), at: 3), rooms, at: 4)
        #expect(drawn.page == 5)
        let back = resolve(move(drawn, .back, at: 5), rooms, at: 6)
        #expect(back.view == .rooms && back.page == 2)
    }

    @Test("Switching a light keeps the view and restarts the two minutes")
    func switching() {
        let shown = lightsPlace(place(.room(den), page: 2, roomsPage: 1), switching: "light.a", stored: nil, now: roomsAt(100))
        #expect(shown == LightsPlace(view: .room(den), page: 2, roomsPage: 1, roomOrder: [attic, den, kitchen], touchedAt: roomsAt(100),
                                     wasHeld: true, tapped: "light.a", switched: ["light.a": roomsAt(100)]))
        #expect(resolve(shown, house(), at: 219).view == .room(den))
        #expect(move(shown, .page(0), at: 101).tapped == nil)
    }
}

@Suite("Room tiles never move under a thumb (L-7)")
struct LightsRoomOrderHoldTests {
    private func ids(_ rooms: [LightRoom], _ place: LightsPlace) -> [LightRoomID] { roomsInOrder(rooms, place).map(\.id) }
    /// The Kitchen is lit and first; somebody taps at 0.
    private func tapped() -> LightsPlace { move(resolve(nil, house(lit: ["Kitchen"]), at: 0), .page(0), at: 0) }

    @Test("The order drawn is held for two minutes and shows what is on now; then the rooms sort again")
    func held() {
        let place = tapped(), dark = house()
        for seconds in [3, 119.9] { #expect(ids(dark, resolve(place, dark, at: seconds)) == [kitchen, attic, den]) }
        #expect(ids(dark, resolve(place, dark, at: 120)) == [attic, den, kitchen])
        let other = house(lit: ["Den"])
        #expect(roomsInOrder(other, resolve(place, other, at: 3)).map(\.onCount) == [0, 0, 1])
    }

    @Test("Going into a room and back keeps the order")
    func roomAndBack() {
        let inside = move(resolve(nil, house(lit: ["Kitchen"]), at: 0), .open(.room(kitchen)), at: 1), dark = house()
        let back = move(resolve(inside, dark, at: 60), .back, at: 60)
        #expect(ids(dark, resolve(back, dark, at: 170)) == [kitchen, attic, den])
    }

    @Test("A room that is gone closes its gap; new ones join after the held ones A to Z, whatever is on, before Other")
    func roomsComeAndGo() {
        let rooms = house(lit: ["Attic"], rooms: ["Attic", "Kitchen", nil])
        #expect(ids(rooms, resolve(place(.rooms, order: [kitchen, den, .none]), rooms, at: 5)) == [kitchen, attic, .none])
        let more = house(lit: ["Den"], rooms: ["Attic", "Den", "Kitchen", "Barn"])
        #expect(ids(more, resolve(place(.rooms, order: [kitchen]), more, at: 5)) == [kitchen, attic, .area("Barn"), den])
    }

    @Test("A room that drops out briefly returns to the place it had when the tap was made")
    func roomReturns() {
        let stored = place(.rooms, order: [kitchen, den, attic])
        #expect(resolve(stored, house(rooms: ["Attic", "Kitchen"]), at: 5).roomOrder == [kitchen, attic])
        #expect(ids(house(), resolve(stored, house(), at: 10)) == [kitchen, den, attic])
    }

    @Test("A tap on a late drawing keeps the order that drawing showed, and one after the rooms sorted again the new order")
    func lateTaps() {
        let stored = tapped(), dark = house()
        let late = move(resolve(stored, dark, at: 3), .page(0), at: 130), after = move(resolve(stored, dark, at: 121), .page(0), at: 125)
        #expect(ids(dark, resolve(late, dark, at: 131)) == [kitchen, attic, den])
        #expect(ids(dark, resolve(after, dark, at: 126)) == [attic, den, kitchen])
    }

    @Test("Home: the drawing planned for second 120 is the sorted one, and not before")
    func plannedReturn() {
        let drawn = roomPanel(lightsReading(smallHouse(on: "k"))).place
        let input = LightsRoomInput(snapshot: lightsReading(smallHouse(on: ""), at: 2), place: move(drawn, .page(0), at: 0))
        func names(_ seconds: TimeInterval) -> [String] { LightsRoomContent(input, now: roomsAt(seconds)).panel(perPage: 6).tiles.map(\.name) }
        #expect(names(119.9) == ["Kitchen", "Den", "Other"] && names(120) == ["Den", "Kitchen", "Other"])
        #expect(lightsEntryDates(input, now: roomsAt(1)).contains(roomsAt(120)))
    }
}
