import Testing
@testable import HearthKit

@Suite("Entity search")
struct EntitySearchTests {
    private let entities = [
        HaEntity(id: "light.library_light", name: "Library Light"),
        HaEntity(id: "light.alcove_light", name: "Alcove Light"),
        HaEntity(id: "light.corridor_light", name: "Corridor Light"),
        HaEntity(id: "script.all_fans_turn_off", name: "[All Fans]: Turn Off"),
        HaEntity(id: "binary_sensor.ac_on_2", name: "AC On"),
        HaEntity(id: "cover.garage", name: "Garáge Door"),
    ]

    private func ids(_ query: String) -> [String] { entitiesMatching(entities, query: query).map(\.id) }

    @Test("An empty or blank search shows everything, in order")
    func empty() {
        #expect(ids("") == entities.map(\.id))
        #expect(ids("   ") == entities.map(\.id))
    }

    @Test("Matches the name, ignoring case")
    func name() {
        #expect(ids("lib") == ["light.library_light"])
        #expect(ids("LIGHT") == ["light.library_light", "light.alcove_light", "light.corridor_light"])
    }

    @Test("Matches the entity id as well")
    func id() {
        #expect(ids("ac_on_2") == ["binary_sensor.ac_on_2"])
        #expect(ids("script.") == ["script.all_fans_turn_off"])
    }

    @Test("Every word must match, in any order, across name and id")
    func words() {
        #expect(ids("light corridor") == ["light.corridor_light"])
        #expect(ids("off fans") == ["script.all_fans_turn_off"])
        #expect(ids("corridor fans").isEmpty)
    }

    @Test("Accents do not matter")
    func accents() {
        #expect(ids("garage") == ["cover.garage"])
    }

    @Test("Nothing matches")
    func none() {
        #expect(ids("zzz").isEmpty)
    }
}
