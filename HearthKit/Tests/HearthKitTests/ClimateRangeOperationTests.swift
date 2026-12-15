import Foundation
import Testing
@testable import HearthKit

/// The compact widget's Auto − / + run `rangeUp` / `rangeDown`. The store must start their
/// operation like any other setpoint action, or the runtime sends nothing (the 2026-12-15 demo-HA defect).
@Suite("Climate range operations")
struct ClimateRangeOperationTests {
    static func store() -> HaStateStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return HaStateStore(directory: directory,
            initialConfig: HaConfig(baseUrl: "https://fixture.invalid", token: "inert", entityId: "",
                                    climateId: "climate.room", sensorsJson: #"["sensor.a"]"#))
    }

    @Test("Auto range actions start a pending climate operation", arguments: ["rangeUp", "rangeDown"])
    func rangeActionStartsAnOperation(action: String) throws {
        let store = Self.store(), before = try store.snapshot()
        let started = try #require(try store.beginClimateOperation(expectedScope: before.scope,
            expectedRevision: before.climateRevision, entityID: "climate.room", action: action,
            expectedThermostatSelectionRevision: before.thermostatSelectionRevision))
        let operation = try #require(started.climateOperation)
        #expect(operation.action == action)
        #expect(operation.pending)
        #expect(operation.entityID == "climate.room")
    }

    @Test("Every action a climate intent may run can start an operation", arguments: CLIMATE_ACTIONS.sorted())
    func everyIntentActionStarts(action: String) throws {
        guard action != "resume" else { return } // Bound to a configured button.* (covered elsewhere).
        let store = Self.store(), before = try store.snapshot()
        #expect(try store.beginClimateOperation(expectedScope: before.scope, expectedRevision: before.climateRevision,
            entityID: "climate.room", action: action,
            expectedThermostatSelectionRevision: before.thermostatSelectionRevision) != nil)
    }

    @Test("An unknown action still starts nothing")
    func unknownActionIsRefused() throws {
        let store = Self.store(), before = try store.snapshot()
        #expect(try store.beginClimateOperation(expectedScope: before.scope, expectedRevision: before.climateRevision,
            entityID: "climate.room", action: "warpDrive",
            expectedThermostatSelectionRevision: before.thermostatSelectionRevision) == nil)
    }
}
