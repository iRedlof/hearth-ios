import Foundation
import Testing
@testable import HearthKit

/// The medium Thermostat is the Beacon again; only the small and the Lock Screen are compact
/// (owner, 2026-12-15: "the only thing I requested was for the small one").
@Suite("Thermostat widget slots")
struct ThermostatWidgetSlotTests {
    @Test("The medium draws the Beacon, with its inline picker timeline and no weather read")
    func mediumIsTheBeacon() {
        let medium = ThermostatWidgetSlot.medium
        #expect(!medium.drawsCompact)
        #expect(medium.timelinesInlinePicker)
        #expect(!medium.readsOutsideWeather)
    }

    @Test("The small and the Lock Screen pair draw the compact Thermostat",
          arguments: [ThermostatWidgetSlot.small, .lockRectangular, .lockCircular])
    func compactSlots(slot: ThermostatWidgetSlot) {
        #expect(slot.drawsCompact)
        #expect(!slot.timelinesInlinePicker)
    }

    @Test("Only the small reads the outside weather")
    func onlySmallReadsWeather() {
        #expect(ThermostatWidgetSlot.allCases.filter(\.readsOutsideWeather) == [.small])
    }

    /// QA-607: the owner's "only for the small one" is about the look. A command whose intent died left
    /// every key of the medium off until its ordinary read, so the medium reads again as the others do.
    @Test("Every slot reads again just after a pending command expires, else every 15 minutes",
          arguments: ThermostatWidgetSlot.allCases)
    func readsAgainAfterAPendingCommand(slot: ThermostatWidgetSlot) {
        #expect(slot.nextRead(commandPending: true) == 100)
        #expect(slot.nextRead(commandPending: false) == 15 * 60)
    }

    @Test("The widget takes its next read from the slot's rule, no time of its own (source)")
    func widgetUsesTheRule() throws {
        let provider = try WidgetNoOpenSourceTests.block(
            try WidgetNoOpenSourceTests.source("HearthWidgets/HearthWidgetBundle.swift"), from: "struct ThermostatProvider")
        #expect(provider.contains("return (entries, Date().addingTimeInterval(slot.nextRead(commandPending: entry.snap.commandPending)))"))
    }

    @Test("A lost command: the medium's next read turns its keys on again and asks for no further early read")
    func lostCommandEndsAtTheNextRead() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HaStateStore(directory: directory,
            initialConfig: HaConfig(baseUrl: "https://fixture.invalid", token: "inert", entityId: "",
                                    climateId: "climate.room"))
        let climate = #"{"entity_id":"climate.room","state":"heat","attributes":{"current_temperature":19.5,"temperature":20,"temperature_unit":"°C","hvac_modes":["heat","cool"],"min_temp":7,"max_temp":35,"target_temp_step":0.5}}"#
        // As the widget's own read (ThermostatLiveSnapshot): the store expires an old command first.
        let loader = ThermostatLiveLoader(load: { try store.expireClimateOperation(now: $0) },
            merge: { result, origin, revision, date in
                try store.merge(result.readings, expectedScope: origin?.scope ?? "",
                    expectedClimateRevision: revision,
                    expectedThermostatSelectionRevision: origin?.selectionRevision,
                    failures: result.errors, checkedAt: date)
            }, request: { _ in climate })
        let tapped = Date(timeIntervalSince1970: 1_780_000_000)
        let before = await loader.fetch(now: tapped.addingTimeInterval(-60)).snapshot
        try #require(before.canAdjustHeatUp && before.canPickMode)
        let context = try store.snapshot()
        _ = try #require(try store.beginClimateOperation(expectedScope: context.scope,
            expectedRevision: context.climateRevision, entityID: "climate.room", action: "heatUp", now: tapped))

        let drawn = tapped.addingTimeInterval(1)
        let pending = await loader.fetch(now: drawn).snapshot
        #expect(pending.commandPending)
        #expect(!pending.canAdjustHeatUp && !pending.canAdjustHeatDown && !pending.canPickMode)

        let wait = ThermostatWidgetSlot.medium.nextRead(commandPending: pending.commandPending)
        #expect(wait <= 100)
        let after = await loader.fetch(now: drawn.addingTimeInterval(wait)).snapshot
        #expect(!after.commandPending)
        #expect(after.commandError == "Update interrupted · Refresh to check")
        #expect(after.canAdjustHeatUp && after.canAdjustHeatDown && after.canPickMode)
        #expect(ThermostatWidgetSlot.medium.nextRead(commandPending: after.commandPending) == 15 * 60)
    }
}
