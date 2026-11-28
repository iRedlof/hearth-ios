import Testing
@testable import HearthKit

@Suite("Entity picker second line")
struct EntityPickerSubtitleTests {
    private let entities = [
        HaEntity(id: "light.bedroom", name: "Bedroom"),
        HaEntity(id: "sensor.bedroom_temperature", name: "bedroom "),
        HaEntity(id: "light.kitchen", name: "Kitchen"),
        HaEntity(id: "light.porch", name: "light.porch"),
    ]

    @Test("Only names that more than one entity carries are ambiguous, ignoring case and outer spaces")
    func ambiguousNames() {
        let ambiguous = ambiguousEntityNames(entities)
        #expect(ambiguous == ["bedroom"])
    }

    @Test("An entity whose name is its own shows no id")
    func uniqueNameHidesTheID() {
        let ambiguous = ambiguousEntityNames(entities)
        #expect(entityPickerSubtitle(entities[2], ambiguous: ambiguous) == nil)
    }

    @Test("Entities that share a name show their ids, which is what tells them apart")
    func sharedNameShowsTheID() {
        let ambiguous = ambiguousEntityNames(entities)
        #expect(entityPickerSubtitle(entities[0], ambiguous: ambiguous) == "light.bedroom")
        #expect(entityPickerSubtitle(entities[1], ambiguous: ambiguous) == "sensor.bedroom_temperature")
    }

    @Test("An entity named by its id, and the None choice, never repeat the id underneath")
    func idAsNameAndNone() {
        let ambiguous = ambiguousEntityNames(entities)
        #expect(entityPickerSubtitle(entities[3], ambiguous: ambiguous) == nil)
        #expect(entityPickerSubtitle(HaEntity(id: "", name: "None"), ambiguous: ambiguous) == nil)
    }

    @Test("No entities, nothing ambiguous")
    func empty() {
        #expect(ambiguousEntityNames([]).isEmpty)
    }
}

@Suite("Entity picker second line while searching")
struct EntityPickerSearchSubtitleTests {
    private let gate = HaEntity(id: "cover.side_gate", name: "Side entrance")

    @Test("A row found by its id shows the id, so the match can be seen")
    func matchedByIDShowsIt() {
        #expect(entityPickerSubtitle(gate, ambiguous: [], query: "gate") == "cover.side_gate")
    }

    @Test("A row found by its name alone still hides the id")
    func matchedByNameHidesIt() {
        #expect(entityPickerSubtitle(gate, ambiguous: [], query: "side ENTR") == nil)
    }

    @Test("A blank search changes nothing")
    func blankQuery() {
        #expect(entityPickerSubtitle(gate, ambiguous: [], query: "  ") == nil)
    }
}
