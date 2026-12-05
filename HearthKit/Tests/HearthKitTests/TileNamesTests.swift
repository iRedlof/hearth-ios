import Testing
import Foundation
@testable import HearthKit

private let now = Date(timeIntervalSince1970: 1_793_379_600)

@Suite("Tile names and tie-breakers (TIS40)")
struct TileNamesTests {
    @Test("Distinct names get no tie-breaker")
    func noDuplicates() {
        let items = [TileNameItem(id: "switch.coffee", name: "Coffee maker"),
                     TileNameItem(id: "light.lamp", name: "Corner lamp")]
        #expect(tileTieBreakers(items) == [nil, nil])
    }

    @Test("Two equal names both get a tie-breaker from their ids")
    func twoEqualNames() {
        let items = [TileNameItem(id: "switch.fixture_3", name: "Desk lamp"),
                     TileNameItem(id: "switch.fixture_4", name: "Desk lamp"),
                     TileNameItem(id: "switch.patio", name: "Patio")]
        #expect(tileTieBreakers(items) == ["Fixture 3", "Fixture 4", nil])
    }

    @Test("An area from Home Assistant is preferred over the cleaned id")
    func areaPreferred() {
        let items = [TileNameItem(id: "light.lamp_1", name: "Lamp", area: "Bedroom"),
                     TileNameItem(id: "light.lamp_2", name: "Lamp", area: "Kitchen")]
        #expect(tileTieBreakers(items) == ["Bedroom", "Kitchen"])
    }

    @Test("A shared or missing area falls back to the cleaned id")
    func sharedAreaFallsBack() {
        let items = [TileNameItem(id: "light.fixture_1", name: "Lamp", area: "Bedroom"),
                     TileNameItem(id: "light.fixture_2", name: "Lamp", area: "Bedroom"),
                     TileNameItem(id: "light.fixture_3", name: "Lamp", area: nil),
                     TileNameItem(id: "light.fixture_4", name: "Lamp", area: "Hall")]
        #expect(tileTieBreakers(items) == ["Fixture 1", "Fixture 2", "Fixture 3", "Hall"])
    }

    @Test("A three-way duplicate gives all three a tie-breaker")
    func threeWay() {
        let items = [TileNameItem(id: "script.a_b", name: "Go"), TileNameItem(id: "script.c", name: "Go"),
                     TileNameItem(id: "script.d", name: "Go")]
        #expect(tileTieBreakers(items) == ["A b", "C", "D"])
    }

    @Test("Names differing only by case or outer spaces are duplicates")
    func caseInsensitive() {
        let items = [TileNameItem(id: "fan.one", name: "Bedroom Fan"),
                     TileNameItem(id: "fan.two", name: " bedroom fan")]
        #expect(tileTieBreakers(items) == ["One", "Two"])
    }

    @Test("A cleaned id drops the domain, spaces the underscores and capitalises the first letter")
    func cleanedId() {
        #expect(tileCleanedId("switch.fixture_3") == "Fixture 3")
        #expect(tileCleanedId("sensor.fixture_battery_1") == "Fixture battery 1")
        #expect(tileCleanedId("light.upstairs__hall_") == "Upstairs hall")
        #expect(tileCleanedId("no_domain") == "No domain")
        #expect(tileCleanedId("") == "")
    }

    @Test("A missing friendly name shows the cleaned id, never the raw id")
    func displayName() {
        #expect(tileDisplayName(id: "light.fixture_1", name: "light.fixture_1") == "Fixture 1")
        #expect(tileDisplayName(id: "light.fixture_1", name: "  ") == "Fixture 1")
        #expect(tileDisplayName(id: "light.fixture_1", name: "Kitchen") == "Kitchen")
    }

    @Test("The tie-breaker goes after the state, whole; no tie-breaker leaves the state alone")
    func readingLine() {
        #expect(tileReadingLines(reading: "On · 80%", tieBreaker: nil) == ["On · 80%"])
        #expect(tileReadingLines(reading: "On · 80%", tieBreaker: "Fixture 3").first == "On · 80% · Fixture 3")
        #expect(tileReadingLines(reading: "", tieBreaker: "Fixture 3") == ["Fixture 3"])
        #expect(tileRowPrefix("Fixture battery 1") == "Fixture battery 1 · ")
        #expect(tileRowPrefix(nil) == nil)
    }

    @Test("Identity beats detail: the level goes first, then the state word, never the tie-breaker")
    func readingPriority() {
        #expect(tileReadingLines(reading: "On · 80%", tieBreaker: "Fixture 3")
            == ["On · 80% · Fixture 3", "On · Fixture 3", "Fixture 3"])
        #expect(tileReadingLines(reading: "Never run", tieBreaker: "2") == ["Never run · 2", "2"])
        #expect(tileReadingLines(reading: "Unavailable", tieBreaker: "Office") == ["Unavailable · Office", "Office"])
        let lines = tileReadingLines(reading: "On · 80% · Since 9 PM", tieBreaker: "Hall")
        #expect(lines == ["On · 80% · Since 9 PM · Hall", "On · 80% · Hall", "On · Hall", "Hall"])
        #expect(lines.allSatisfy { $0.hasSuffix("Hall") })
    }

    @Test("Words the name already says are left out of the id tie-breaker, as on Android")
    func shortIdTieBreaker() {
        let items = [TileNameItem(id: "light.desk_lamp_2", name: "Desk lamp"),
                     TileNameItem(id: "light.desk_lamp_office", name: "Desk Lamp")]
        #expect(tileTieBreakers(items) == ["2", "Office"])
    }

    @Test("An id that adds nothing beyond the name numbers every duplicate in widget order")
    func numberedWhenIdRepeatsName() {
        let items = [TileNameItem(id: "switch.coffee_maker", name: "Coffee maker"),
                     TileNameItem(id: "switch.kettle", name: "Kettle"),
                     TileNameItem(id: "switch.coffee_maker_2", name: "Coffee maker"),
                     TileNameItem(id: "switch.coffee_maker_3", name: "coffee maker")]
        let ties = tileTieBreakers(items)
        #expect(ties == ["1", nil, "2", "3"])
        #expect(!ties.contains("Coffee maker"))
    }

    @Test("Numbering applies per name; other duplicate names keep their id tie-breakers")
    func numberingIsPerGroup() {
        let items = [TileNameItem(id: "switch.fan", name: "Fan"), TileNameItem(id: "switch.fan_2", name: "Fan"),
                     TileNameItem(id: "light.fixture_1", name: "Lamp"), TileNameItem(id: "light.fixture_2", name: "Lamp")]
        #expect(tileTieBreakers(items) == ["1", "2", "Fixture 1", "Fixture 2"])
    }

    @Test("Every duplicate gets a distinct tie-breaker that never repeats its name")
    func alwaysDistinct() {
        let items = (1...12).map { TileNameItem(id: "switch.lamp" + ($0 == 1 ? "" : "_\($0)"), name: "Lamp") }
        let ties = tileTieBreakers(items).compactMap { $0 }
        #expect(ties.count == 12)
        #expect(Set(ties).count == 12)
        #expect(!ties.contains { $0.lowercased() == "lamp" })
    }

    @Test("A short tie-breaker two items would share falls back to their whole cleaned ids")
    func shortCollision() {
        let items = [TileNameItem(id: "light.desk_lamp_2", name: "Desk lamp"),
                     TileNameItem(id: "light.lamp_2", name: "Desk lamp")]
        #expect(tileTieBreakers(items) == ["Desk lamp 2", "Lamp 2"])
    }

    @Test("Lights with the same name get tie-breakers after their state; unique ones none")
    func lightsPanelTies() {
        let list = [Light(id: "light.fixture_1", name: "Lamp", on: true, percent: 80, since: nil),
                    Light(id: "light.fixture_2", name: "lamp", on: false, percent: nil, since: nil),
                    Light(id: "light.kitchen", name: "light.kitchen", on: false, percent: nil, since: nil)]
        let snap = LightsSnapshot(summary: lightsSummary(list, now: now, pinned: []), checkedAt: "10:00 AM", state: .ready)
        let tiles = Dictionary(uniqueKeysWithValues: lightsPanel(snap).tiles.map { ($0.id, $0) })
        #expect(tiles["light.kitchen"]?.name == "Kitchen")
        #expect(tiles["light.kitchen"]?.tieBreaker == nil)
        #expect(tiles["light.fixture_1"]?.tieBreaker == "Fixture 1")
        #expect(tiles["light.fixture_2"]?.tieBreaker == "Fixture 2")
        #expect(tiles["light.fixture_1"]?.readingLines == ["On · 80% · Fixture 1", "On · Fixture 1", "Fixture 1"])
    }

    @Test("Batteries with the same name get a tie-breaker before the name")
    func batteryPanelTies() {
        let list = [Battery(id: "sensor.fixture_battery_1", name: "Front Door Lock", level: 50),
                    Battery(id: "sensor.fixture_battery_2", name: "Front Door Lock", level: 60)]
        let snap = BatterySnapshot(summary: batterySummary(list), checkedAt: "10:00 AM", state: .ready)
        #expect(batteryPanel(snap).rows.map(\.tieBreaker) == ["Fixture battery 1", "Fixture battery 2"])
    }
}
