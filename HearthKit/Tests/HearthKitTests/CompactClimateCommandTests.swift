import Foundation
import Testing
@testable import HearthKit

/// The compact Thermostat widget's two new taps: the Auto range shift (− / + move both ends) and
/// the direct mode keys. Both stay one live-read-then-send each (no optimistic flip).
@Suite("Compact Thermostat commands")
struct CompactClimateCommandTests {
    private static func state(_ mode: String, low: Double? = nil, high: Double? = nil, target: Double? = nil,
                              modes: [String] = ["off", "heat", "cool", "heat_cool"],
                              max: Double = 90) -> ClimateState {
        ClimateState(mode: mode, action: "idle", current: 70, humidity: nil, target: target, low: low, high: high,
            fanMode: nil, fanModes: [], modes: modes, min: 50, max: max, step: 1, lastChanged: nil)
    }

    private static let auto = state("heat_cool", low: 68, high: 74)

    @Test func rangeShiftCommandSendsBothEnds() throws {
        let command = try #require(climateCommand(Self.auto, entityID: "climate.x", action: "rangeUp"))
        #expect(command.domain == "climate")
        #expect(command.service == "set_temperature")
        #expect(command.entityID == "climate.x")
        #expect(command.temperatures == ["target_temp_low": 69, "target_temp_high": 75])
        #expect(command.temperatures["temperature"] == nil)
        #expect(command.optionKey == nil)
    }

    @Test func rangeShiftDownKeepsTheGap() {
        let command = climateCommand(Self.auto, entityID: "climate.x", action: "rangeDown")
        #expect(command?.temperatures == ["target_temp_low": 67, "target_temp_high": 73])
    }

    @Test func rangeShiftRefusedAtLimit() {
        let atMax = Self.state("heat_cool", low: 68, high: 74, max: 74)
        #expect(climateCommand(atMax, entityID: "climate.x", action: "rangeUp") == nil)
        #expect(climateCommand(atMax, entityID: "climate.x", action: "rangeDown") != nil)
    }

    @Test func rangeShiftRefusedOutsideRange() {
        let heat = Self.state("heat", target: 70)
        #expect(climateCommand(heat, entityID: "climate.x", action: "rangeUp") == nil)
        #expect(climateCommand(heat, entityID: "climate.x", action: "rangeDown") == nil)
        #expect(climateCommand(Self.auto, entityID: "switch.x", action: "rangeUp") == nil)
    }

    @Test func rangeShiftDispatchesOnceAfterTheLiveRead() async throws {
        let recorder = SentCommands()
        let sent = try await executeClimateAction(entityID: "climate.x", action: "rangeUp",
            expectedMode: "heat_cool", isCurrent: { true }, read: { Self.auto },
            send: { await recorder.add($0) })
        #expect(sent)
        let commands = await recorder.values
        #expect(commands.count == 1)
        #expect(commands.first?.temperatures == ["target_temp_low": 69, "target_temp_high": 75])
    }

    /// HA `auto` (schedule) also carries a range; a tap drawn for Auto (heat_cool) must not move it.
    @Test func rangeShiftRefusedWhenLiveModeDiffersFromDrawn() async throws {
        let schedule = Self.state("auto", low: 68, high: 74)
        let recorder = SentCommands()
        let sent = try await executeClimateAction(entityID: "climate.x", action: "rangeDown",
            expectedMode: "heat_cool", isCurrent: { true }, read: { schedule },
            send: { await recorder.add($0) })
        #expect(!sent)
        #expect(await recorder.values.isEmpty)
    }

    @Test func modeIntentRejectsModeNotOffered() async throws {
        let heatOnly = Self.state("heat", target: 70, modes: ["heat", "off"])
        let recorder = SentCommands()
        let sent = try await executeClimateAction(entityID: "climate.x", action: "mode", option: "cool",
            expectedMode: "heat", isCurrent: { true }, read: { heatOnly },
            send: { await recorder.add($0) })
        #expect(!sent)
        #expect(await recorder.values.isEmpty)
    }

    @Test func modeKeySendsSetHvacModeForAnOfferedMode() async throws {
        let recorder = SentCommands()
        let sent = try await executeClimateAction(entityID: "climate.x", action: "mode", option: "off",
            expectedMode: "heat_cool", isCurrent: { true }, read: { Self.auto },
            send: { await recorder.add($0) })
        #expect(sent)
        let command = try #require(await recorder.values.first)
        #expect(command.service == "set_hvac_mode")
        #expect(command.optionKey == "hvac_mode")
        #expect(command.option == "off")
        #expect(command.temperatures.isEmpty)
    }

    @Test(arguments: ["rangeUp", "rangeDown"])
    func rangeShiftPendingReadsUpdatingAuto(action: String) {
        let pending = ClimateOperation(entityID: "climate.x", action: action, startedAt: Date(timeIntervalSince1970: 0))
        var snapshot = ThermostatSnapshot.compactSample
        snapshot.canShiftRangeUp = true; snapshot.canShiftRangeDown = true
        let shown = climateApplyingOperation(snapshot, pending)
        #expect(shown.commandFeedback == "Updating Auto…")
        #expect(!shown.canShiftRangeUp && !shown.canShiftRangeDown)
    }

    @Test func intentBindingComesFromTheDrawnEvidence() {
        let generation = "714D219A-11A6-486E-BC9D-78AB67669F84"
        let config = HaConfig(baseUrl: "https://example.com", token: "fixture", entityId: "",
            climateId: "climate.room", resumeId: "", sensorsJson: "[]")
        let reading = HaStateReading(entityID: "climate.room", json: """
            {"entity_id":"climate.room","state":"heat_cool","attributes":{"current_temperature":70,
            "target_temp_low":68,"target_temp_high":74,"min_temp":50,"max_temp":90,"target_temp_step":1,
            "hvac_modes":["off","heat","cool","heat_cool"]}}
            """, checkedAt: Date(timeIntervalSince1970: 1_800_000_000))
        let context = HaStoreSnapshot(config: config, scope: "scope", readings: ["climate.room": reading],
            climateRevision: "control", thermostatSelectionRevision: generation)
        let snapshot = thermostatEnvelope(context).snapshot
        #expect(snapshot.intentSelectionRevision == generation)
        #expect(snapshot.intentObservedMode == "heat_cool")
        #expect(ThermostatSnapshot.compactSample.intentSelectionRevision.isEmpty)
        #expect(ThermostatSnapshot.compactSample.intentObservedMode.isEmpty)
    }
}

private actor SentCommands {
    var values: [ClimateCommand] = []
    func add(_ command: ClimateCommand) { values.append(command) }
}
