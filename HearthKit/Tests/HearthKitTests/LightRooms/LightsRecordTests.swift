import Foundation
import Testing
@testable import HearthKit

private let attic = LightRoomID.area("Attic")
private let rooms = lightRooms(["Attic", "Den", "Kitchen"].map { roomLight($0, area: $0) }, hidden: [])

private func placeRecord(_ place: LightsPlace? = nil) throws -> LightsPlaceRecord {
    let record = LightsPlaceRecord(lightsDirectory: emptyLightsDirectory())
    if let place { try record.update { $0 = place } }
    return record
}

private func inDen(at seconds: TimeInterval) -> LightsPlace {
    openPlace(.room(denRoom), page: 1, order: [kitchenRoom, attic, denRoom], rows: ["light.Den"], at: seconds)
}

@Suite("One record, changed under its lock")
struct LockedRecordTests {
    @Test func savesLoadsAndRemoves() throws {
        let record = LockedRecord<Int>(directory: emptyLightsDirectory(), name: "n")
        #expect(try record.load() == nil)
        try record.update { $0 = 3 }
        #expect(try record.load() == 3)
        try record.update { $0 = nil }
        #expect(try record.load() == nil)
        try record.update { $0 = nil }   // removing nothing is fine
    }

    @Test("Unreadable data counts as no record, and can be replaced")
    func unreadable() throws {
        let directory = emptyLightsDirectory(), record = LockedRecord<Int>(directory: directory, name: "n")
        try record.update { $0 = 3 }
        try Data("{".utf8).write(to: directory.appendingPathComponent("n.json"))
        #expect(try record.load() == nil)
        try record.update { $0 = ($0 ?? 0) + 4 }
        #expect(try record.load() == 4)
    }

    @Test("A record that can't be read is not an empty one: nothing is changed")
    func cannotRead() throws {
        let directory = emptyLightsDirectory(), record = LockedRecord<Int>(directory: directory, name: "n")
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("n.json"), withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try record.load() }
        var changed = false
        #expect(throws: (any Error).self) { try record.update { $0 = 1; changed = true } }
        #expect(!changed)
    }

    @Test("A change that throws saves nothing and lets the lock go")
    func throwing() throws {
        struct Stop: Error {}
        let record = LockedRecord<Int>(directory: emptyLightsDirectory(), name: "n")
        try record.update { $0 = 3 }
        #expect(throws: Stop.self) { try record.update { $0 = 9; throw Stop() } }
        #expect(try record.load() == 3)
        #expect(try record.update { $0 = 5; return $0 } == 5)
    }

    @Test("Two changes at once never lose one")
    func together() async throws {
        let directory = emptyLightsDirectory()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<40 { group.addTask { try LockedRecord<Int>(directory: directory, name: "n").update { $0 = ($0 ?? 0) + 1 } } }
            try await group.waitForAll()
        }
        #expect(try LockedRecord<Int>(directory: directory, name: "n").load() == 40)
    }
}

@Suite("Where the Lights widget is, between a tap and a drawing")
struct LightsPlaceRecordTests {
    @Test("A control carries its drawing as text, the same drawing always the same; text from another version is refused")
    func controls() throws {
        let first = lightsPlace(inDen(at: 0), switching: "light.a", stored: nil, now: roomsAt(1))
        let place = lightsPlace(inDen(at: 0), switching: "light.b", stored: first, now: roomsAt(2))
        for move in [nil, LightsMove.back, .page(2), .open(.room(.none))] {
            let control = LightsControl(place: place, move: move), text = try control.text()
            #expect(LightsControl(text: text) == control)
            #expect(try LightsControl(place: place, move: move).text() == text)
        }
        #expect(LightsControl(text: "") == nil && LightsControl(text: "{\"place\":{}}") == nil)
    }

    @Test("A tap works from the place that was drawn, not from the record")
    func tapUsesTheDrawing() throws {
        let record = try placeRecord(LightsPlace(view: .rooms, page: 0, roomsPage: 3, roomOrder: [attic], touchedAt: roomsAt(-300)))
        try record.moved(LightsControl(place: inDen(at: 0), move: .page(2)), now: roomsAt(9))
        #expect(try record.load() == LightsPlace(view: .room(denRoom), page: 2, roomsPage: 0, roomOrder: [kitchenRoom, attic, denRoom],
                                                 roomRows: ["light.Den"], touchedAt: roomsAt(9), wasHeld: true))
    }

    @Test("Drawing never changes a place that holds; once let go it is removed, so a clock set back can't bring it back")
    func heldStays() throws {
        let stored = LightsPlace(view: .room(denRoom), page: 99, roomsPage: 0, roomOrder: [kitchenRoom, .area("Gone"), denRoom],
                                 roomRows: ["light.Den"], touchedAt: roomsT0)
        let record = try placeRecord(stored)
        #expect(record.toDraw(rooms: rooms, clock: { roomsAt(60) }).view == .room(denRoom))
        #expect(try record.load() == stored)
        #expect(record.toDraw(rooms: rooms, clock: { roomsAt(120) }).view == .rooms)
        #expect(try record.load() == nil)
        #expect(record.toDraw(rooms: rooms, clock: { roomsAt(30) }).view == .rooms)
    }

    @Test("A light that joined is stored at the end of its room's lines, once, and one that drops out keeps its line")
    func joinedIsStored() throws {
        let record = try placeRecord(openPlace(.room(denRoom), rows: ["light.b", "light.c"]))
        func lines(_ names: String, at seconds: TimeInterval) throws -> [String]? {
            let home = lightRooms(names.map { roomLight(String($0)) } + [roomLight("k", area: "Kitchen")], hidden: [])
            _ = record.toDraw(rooms: home, clock: { roomsAt(seconds) })
            return try record.load()?.roomRows
        }
        #expect(try lines("abc", at: 1) == ["light.b", "light.c", "light.a"])
        #expect(try lines("ab", at: 2) == ["light.b", "light.c", "light.a"])
        #expect(try lines("abc", at: 120) == nil)
    }

    @Test("A tap between the drawing's read and its write stays, and is drawn", arguments: [6.0, 130])
    func tapInBetween(seconds: TimeInterval) throws {
        // At 6 the drawing adds a light to the record; at 130 it removes the record.
        let record = try placeRecord(openPlace(.room(denRoom), at: 0)), tap = inDen(at: seconds + 1)
        var tapped = false
        let place = record.toDraw(rooms: rooms, clock: {
            defer { if !tapped { tapped = true; try? record.update { $0 = tap } } }
            return roomsAt(tapped ? seconds + 2 : seconds)
        })
        #expect(tapped && place.touchedAt == tap.touchedAt)
        #expect(try record.load() == tap)
    }
}

@Suite("One reload of the Lights widget")
struct LightsRoomTimelineTests {
    private func dates(_ input: LightsRoomInput, at seconds: TimeInterval = 1) -> [TimeInterval] {
        lightsEntryDates(input, now: roomsAt(seconds)).map { $0.timeIntervalSince(roomsT0) }
    }
    private let house = lightsReading(smallHouse(on: "a"))
    private let waiting = ["light.a": LightPending(turnOn: false, at: roomsT0), "light.b": LightPending(turnOn: true, at: roomsT0)]

    @Test("Drawn again when a tap stops waiting, when the room closes and when the reading gets old, each once")
    func laterDrawings() {
        #expect(dates(LightsRoomInput(snapshot: house)) == [1_200])
        #expect(dates(LightsRoomInput(snapshot: house), at: 1_200) == [])
        #expect(dates(LightsRoomInput(snapshot: failedReading(smallHouse(on: "a")))) == [])
        #expect(dates(LightsRoomInput(snapshot: house, pending: waiting, place: openPlace(.room(denRoom)))) == [10, 120, 1_200])
    }

    @Test("Between two of these moments nothing changes, so none is missing")
    func nothingInBetween() {
        for view in [LightsPlace.View.rooms, .room(denRoom)] {
            let input = LightsRoomInput(snapshot: house, pending: waiting, place: openPlace(view)), changes = [1] + dates(input)
            func panel(_ seconds: TimeInterval) -> LightsRoomPanel { LightsRoomContent(input, now: roomsAt(seconds)).panel(perPage: 6) }
            for second in stride(from: 1.0, through: 1_300, by: 0.5) { #expect(panel(second) == panel(changes.last { $0 <= second } ?? 1)) }
        }
    }

    @Test("The next reading: soon while a light waits or after a stored drawing, else 15 minutes")
    func nextReload() throws {
        let record = try placeRecord()
        func next(_ snapshot: LightsSnapshot, isFresh: Bool = true, pending: [String: LightPending] = [:]) -> LightsRoomTimeline {
            lightsRoomTimeline(snapshot, isFresh: isFresh, hidden: [], pending: { pending }, record: record, clock: { roomsAt(1) })
        }
        #expect(next(house).nextReload == roomsAt(901))
        #expect(next(house, isFresh: false).nextReload == roomsAt(31))
        let tapped = next(house, pending: waiting)
        #expect(tapped.nextReload == roomsAt(1 + lightsPendingReloadDelay) && tapped.waiting == waiting)
        // Seen as asked for: nothing waits any more.
        let done = next(lightsReading(smallHouse(on: "b")), pending: waiting)
        #expect(done.nextReload == roomsAt(901) && done.waiting.isEmpty)
        #expect(done.dates.first == roomsAt(1))
    }

    @Test("A tap that asks for what an earlier one waits for sends nothing; the opposite does, and so does one after 10 seconds")
    func waitingTap() {
        func isWaiting(_ name: String, on: Bool, at seconds: TimeInterval) -> Bool {
            lightTapIsWaiting(waiting, id: "light.\(name)", turnOn: on, now: roomsAt(seconds))
        }
        #expect(isWaiting("b", on: true, at: 0) && isWaiting("b", on: true, at: 9.9))
        #expect(!isWaiting("b", on: true, at: 10) && !isWaiting("b", on: true, at: -1))
        #expect(!isWaiting("b", on: false, at: 1) && !isWaiting("k", on: true, at: 1))
    }

    @Test("Right after a tap that only moved around the stored reading is enough, unless a command went out since it, or just before")
    func storedReading() {
        func isEnough(asked: TimeInterval?, sent: TimeInterval? = nil, at seconds: TimeInterval = 101) -> Bool {
            lightsStoredReadingIsEnough(askedAt: asked.map(roomsAt), movedAt: roomsAt(100), sentAt: sent.map(roomsAt), now: roomsAt(seconds))
        }
        #expect(isEnough(asked: 0) && isEnough(asked: 0, at: 109.9))
        #expect(!isEnough(asked: nil) && !isEnough(asked: 0, at: 110) && !isEnough(asked: 0, at: 99))
        #expect(!isEnough(asked: 90, sent: 80) && !isEnough(asked: 40, sent: 50) && isEnough(asked: 60, sent: 50))
        // A clock set back.
        #expect(!isEnough(asked: 200) && isEnough(asked: 0, sent: 200))
    }

    @Test("The gallery's sample shows rooms")
    func sample() {
        let names = LightsRoomContent(LightsRoomInput(snapshot: .sample), now: .now).panel(perPage: 8).tiles.map(\.name)
        #expect(names == ["Kitchen", "Living Room", "Office", "Bedroom", "Hallway", "Porch"])
    }

    @Test("A tap made while Home Assistant was read is drawn")
    func tapWhileReading() throws {
        let record = try placeRecord()
        let shown = lightsRoomTimeline(house, isFresh: true, hidden: [], pending: {
            // The taps are asked for only once the reading is there.
            try? record.moved(LightsControl(place: openPlace(.rooms), move: .open(.room(denRoom))), now: roomsAt(4))
            return waiting
        }, record: record, clock: { roomsAt(5) })
        #expect(shown.input.place?.view == .room(denRoom) && shown.waiting == waiting)
        #expect(lightsRoomTimeline(house, isFresh: true, hidden: [], pending: { [:] }, record: nil, clock: { roomsAt(5) }).input.place == nil)
    }
}
