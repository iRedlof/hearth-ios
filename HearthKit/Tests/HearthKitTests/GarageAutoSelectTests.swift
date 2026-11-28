import Foundation
import Testing
@testable import HearthKit

/// The only garage Home Assistant offers is chosen by itself, once, and only when the garage was
/// never chosen. None stays None; a saved garage is never swapped.
@Suite("Garage auto-select")
struct GarageAutoSelectTests {
    private static let onlyGarage = "cover.wyze_garage_door_garage_door"
    private static let saved = #"{"baseUrl":"https://home.example","token":"t","entityId":"alarm_control_panel.home","#
        + #""lockId":"lock.front","doorIdsJson":"[\"lock.front\"]","doorsChosen":true}"#

    private static func config(garage: String? = nil, doors: String = "[]") -> HaConfig {
        HaConfig(baseUrl: "https://home.example", token: "t", entityId: "alarm_control_panel.home",
                 doorIdsJson: doors, doorsChosen: true, garageId: garage)
    }

    private static func cover(_ id: String, deviceClass: String, name: String) -> String {
        #"{"entity_id":"\#(id)","state":"closed","attributes":{"device_class":"\#(deviceClass)","friendly_name":"\#(name)"}}"#
    }

    private static func states(_ rows: [String]) -> String { "[" + rows.joined(separator: ",") + "]" }

    private static let oneGarage = states([
        cover(onlyGarage, deviceClass: "garage", name: "Wyze Garage Door Garage Door"),
        cover("cover.blind", deviceClass: "blind", name: "Blind"),
        #"{"entity_id":"lock.front","state":"locked","attributes":{"friendly_name":"Front Door"}}"#,
    ])

    // MARK: - The decision

    @Test("Never chosen, and Home Assistant offers one garage: it is selected")
    func neverChosenWithOneCoverSelectsIt() {
        #expect(garageAutoSelection(stored: .neverChosen, eligibleCoverIDs: [Self.onlyGarage])
                == .select(Self.onlyGarage))
    }

    @Test("Never chosen, with no garage or several: nothing is guessed", arguments: [
        [String](), ["cover.garage", "cover.gate"], ["cover.a", "cover.b", "cover.c"],
    ])
    func neverChosenWithZeroOrSeveralIsUnchanged(covers: [String]) {
        #expect(garageAutoSelection(stored: .neverChosen, eligibleCoverIDs: covers) == .unchanged)
    }

    @Test("None, once chosen, stays None", arguments: [
        [String](), ["cover.garage"], ["cover.garage", "cover.gate"],
    ])
    func explicitNoneIsUnchanged(covers: [String]) {
        #expect(garageAutoSelection(stored: .none, eligibleCoverIDs: covers) == .unchanged)
    }

    @Test("A garage already chosen is kept")
    func alreadyChosenIsUnchanged() {
        #expect(garageAutoSelection(stored: .chosen("cover.garage"), eligibleCoverIDs: ["cover.garage"]) == .unchanged)
    }

    @Test("A chosen garage that Home Assistant no longer offers is not swapped for another")
    func missingChosenCoverIsNotSwapped() {
        #expect(garageAutoSelection(stored: .chosen("cover.old_garage"), eligibleCoverIDs: [Self.onlyGarage]) == .unchanged)
        #expect(garageAutoSelection(stored: .chosen("cover.old_garage"), eligibleCoverIDs: []) == .unchanged)
    }

    @Test("A repeated id is one garage; an id that is not a cover is not a garage")
    func onlyDistinctCoversCount() {
        #expect(garageAutoSelection(stored: .neverChosen, eligibleCoverIDs: ["cover.garage", "cover.garage"])
                == .select("cover.garage"))
        #expect(garageAutoSelection(stored: .neverChosen, eligibleCoverIDs: ["lock.front", "cover.garage"])
                == .select("cover.garage"))
        #expect(garageAutoSelection(stored: .neverChosen, eligibleCoverIDs: ["lock.front", ""]) == .unchanged)
    }

    // MARK: - What is stored

    @Test("Nothing saved is never chosen; empty is None; an id is chosen")
    func storedChoiceReadsTheSavedField() {
        #expect(garageStoredChoice(Self.config()) == .neverChosen)
        #expect(garageStoredChoice(Self.config(garage: "")) == .none)
        #expect(garageStoredChoice(Self.config(garage: "cover.garage")) == .chosen("cover.garage"))
    }

    @Test("The one cover migrated from the old Doors selection counts as chosen; two do not")
    func migratedCoverCountsAsChosen() {
        #expect(garageStoredChoice(Self.config(doors: #"["lock.front","cover.gate"]"#)) == .chosen("cover.gate"))
        #expect(garageStoredChoice(Self.config(doors: #"["cover.garage","cover.gate"]"#)) == .neverChosen)
    }

    @Test("A config stored before the garage setting decodes as never chosen")
    func oldStoredConfigDecodesAsNeverChosen() throws {
        let config = try JSONDecoder().decode(HaConfig.self, from: Data(Self.saved.utf8))
        #expect(config.garageId == nil)
        #expect(config.lockId == "lock.front")
        #expect(garageStoredChoice(config) == .neverChosen)
    }

    // MARK: - Applied to a config

    @Test("An old stored config gets the only garage Home Assistant offers, and nothing else changes")
    func oldStoredConfigGetsTheOnlyGarage() throws {
        let config = try JSONDecoder().decode(HaConfig.self, from: Data(Self.saved.utf8))
        let edited = try #require(autoSelectingOnlyGarage(config, statesJSON: Self.oneGarage))
        #expect(edited.garageId == Self.onlyGarage)
        #expect(garageSelectedID(edited) == Self.onlyGarage)
        var expected = config
        expected.garageId = Self.onlyGarage
        #expect(edited == expected)
        let decoded = try JSONDecoder().decode(HaConfig.self, from: JSONEncoder().encode(edited))
        #expect(decoded == edited)
    }

    @Test("Blinds and other covers are not garages, so two garage or gate covers are not guessed between")
    func onlyGarageAndGateCoversAreEligible() {
        let two = Self.states([Self.cover("cover.garage", deviceClass: "garage", name: "Garage"),
                               Self.cover("cover.side", deviceClass: "gate", name: "Side gate")])
        let blindOnly = Self.states([Self.cover("cover.blind", deviceClass: "blind", name: "Blind")])
        #expect(autoSelectingOnlyGarage(Self.config(), statesJSON: two) == nil)
        #expect(autoSelectingOnlyGarage(Self.config(), statesJSON: blindOnly) == nil)
        #expect(autoSelectingOnlyGarage(Self.config(), statesJSON: "[]") == nil)
        #expect(autoSelectingOnlyGarage(Self.config(), statesJSON: "<html>502</html>") == nil)
    }

    @Test("None, a saved garage, and a garage pinned by a Doors edit are all left alone")
    func savedChoicesAreLeftAlone() {
        #expect(autoSelectingOnlyGarage(Self.config(garage: ""), statesJSON: Self.oneGarage) == nil)
        #expect(autoSelectingOnlyGarage(Self.config(garage: "cover.old_garage"), statesJSON: Self.oneGarage) == nil)
        let pinned = settingDoorSelection(Self.config(), doorIdsJson: #"["lock.front"]"#)
        #expect(pinned.garageId == "")
        #expect(autoSelectingOnlyGarage(pinned, statesJSON: Self.oneGarage) == nil)
    }

    // MARK: - Through the guarded save

    private static func store(_ config: HaConfig) -> (store: HaStateStore, directory: URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return (HaStateStore(directory: directory, initialConfig: config, initialScope: "account-a"), directory)
    }

    private static func autoSelect(_ store: HaStateStore, scope: String) throws -> HaStoreSnapshot? {
        try store.editConfig(expectedScope: scope) { stored in
            if let edited = autoSelectingOnlyGarage(stored, statesJSON: oneGarage) { stored = edited }
        }
    }

    @Test("The guarded save stores the garage for the same account, once")
    func guardedSaveStoresTheGarage() throws {
        let (store, directory) = Self.store(Self.config())
        defer { try? FileManager.default.removeItem(at: directory) }
        let scope = try store.snapshot().scope
        #expect(try Self.autoSelect(store, scope: scope)?.config?.garageId == Self.onlyGarage)
        _ = try store.editConfig(expectedScope: scope) { $0.garageId = "" }
        #expect(try Self.autoSelect(store, scope: scope)?.config?.garageId == "")
    }

    @Test("After the account changed, the guarded save stores nothing")
    func guardedSaveRejectsAnotherAccount() throws {
        let (store, directory) = Self.store(Self.config())
        defer { try? FileManager.default.removeItem(at: directory) }
        let scope = try store.snapshot().scope
        var other = Self.config()
        other.baseUrl = "https://other.example"
        _ = try store.saveConfig(other)
        #expect(try Self.autoSelect(store, scope: scope) == nil)
        #expect(try store.snapshot().config?.garageId == nil)
    }
}
