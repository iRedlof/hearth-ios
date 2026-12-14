import Foundation
import Testing
@testable import HearthCore

/// Literal copies of the parity fixture (HearthCore cannot see HearthKit's `lights_parity_41.json`):
/// the 41 light ids of Appendix A, the six Appendix B.3 suggestions, and `scenario_b_manual` verbatim.
private enum Parity {
    static let lightIds: [String] = [
        // Kitchen
        "kitchen_island", "kitchen_ceiling", "pendant_lights", "under_cabinet_strip_left",
        "under_cabinet_strip_right", "pantry_light", "coffee_plug_led",
        // Living
        "floor_lamp", "living_ceiling", "bookshelf_accent_lights", "sofa_lamp", "living_tv_backlight",
        "corner_uplight", "fireplace_sconces",
        // Dining
        "dining_chandelier", "buffet_lamps", "dining_wall_sconces", "window_candles",
        // Office
        "desk_lamp", "office_ceiling", "monitor_light_bar", "reading_lamp", "office_printer_status",
        // Bedroom
        "bedroom_ceiling", "left_bedside_lamp", "right_bedside_lamp", "primary_bedroom_reading_nook_lamp",
        "closet_light", "bedroom_speaker_ring",
        // Hall
        "hall_ceiling", "stair_lights", "night_light", "hall_thermostat_screen",
        // Porch
        "porch_light", "front_door_sconces", "string_lights", "path_lights",
        // Garage
        "garage_ceiling", "workbench_strip", "driveway_floodlight", "garage_router_status_led",
    ].map { "light." + $0 }

    static let suggested: Set<String> = Set([
        "coffee_plug_led", "living_tv_backlight", "office_printer_status",
        "bedroom_speaker_ring", "hall_thermostat_screen", "garage_router_status_led",
    ].map { "light." + $0 })

    static let scenarioBManual =
        #"{"light.living_tv_backlight":"manualShown","light.hall_thermostat_screen":"manualShown","light.window_candles":"manualHidden"}"#

    static var scenarioA: [String: LightVisibility] {
        mergingLightVisibility([:], lightIds: lightIds, suggested: suggested)
    }

    /// Scenario A with each `scenario_b_manual` entry applied as the user's switch.
    static var scenarioB: [String: LightVisibility] {
        let manual = HaConfig(baseUrl: "", token: "", entityId: "", hiddenLightsJson: scenarioBManual).lightVisibility
        return manual.keys.sorted().reduce(scenarioA) { visibility, id in
            settingLight(visibility, id: id, shown: manual[id] == .manualShown)
        }
    }
}

@Suite("Hidden lights: per-light decisions where manual choices always win")
struct LightVisibilityTests {
    @Test("the first pass records every light, hiding the six suggestions")
    func firstPassRecordsEveryLight() {
        let visibility = Parity.scenarioA
        #expect(Parity.lightIds.count == 41)
        #expect(visibility.count == 41)
        #expect(Set(visibility.filter { $0.value == .autoHidden }.keys) == Parity.suggested)
        #expect(visibility.values.filter { $0 == .autoShown }.count == 35)
    }

    @Test("a manual show on a suggested light survives every merge")
    func manualChoicesWin() {
        let id = "light.living_tv_backlight"
        let shown = settingLight(Parity.scenarioA, id: id, shown: true)
        let merged = mergingLightVisibility(shown, lightIds: Parity.lightIds, suggested: Parity.suggested)
        #expect(merged[id] == .manualShown)
        #expect(!HaConfig(baseUrl: "", token: "", entityId: "", hiddenLightsJson: encodeLightVisibility(merged))
            .hiddenLightIds.contains(id))
    }

    @Test("an auto decision is frozen even when the light is suggested later")
    func autoDecisionsAreFrozen() {
        let id = "light.sofa_lamp"
        let merged = mergingLightVisibility(Parity.scenarioA, lightIds: Parity.lightIds,
                                            suggested: Parity.suggested.union([id]))
        #expect(merged[id] == .autoShown)
        #expect(merged == Parity.scenarioA)
    }

    @Test("a new light with a suggestion starts hidden")
    func newLightGetsSuggested() {
        let id = "light.porch_led_strip"
        let merged = mergingLightVisibility(Parity.scenarioA, lightIds: Parity.lightIds + [id],
                                            suggested: Parity.suggested.union([id]))
        #expect(merged[id] == .autoHidden)
        #expect(merged.count == 42)
        #expect(merged.filter { $0.key != id } == Parity.scenarioA)
    }

    @Test("scenario A reads 6 hidden · 6 suggested; scenario B reads 5 hidden · 4 suggested")
    func scenarioCounts() {
        let a = hiddenLightsCounts(Parity.scenarioA, lightIds: Parity.lightIds)
        #expect(a.hidden == 6 && a.suggested == 6)
        let b = hiddenLightsCounts(Parity.scenarioB, lightIds: Parity.lightIds)
        #expect(b.hidden == 5 && b.suggested == 4)
        #expect(hiddenLightsRowText(hidden: 6, suggested: 6) == "6 hidden · 6 suggested")
        #expect(hiddenLightsRowText(hidden: 5, suggested: 4) == "5 hidden · 4 suggested")
    }

    @Test("the Settings row reads None, or the hidden count alone")
    func rowText() {
        #expect(hiddenLightsRowText(hidden: 0, suggested: 0) == "None")
        #expect(hiddenLightsRowText(hidden: 5, suggested: 0) == "5 hidden")
    }

    @Test("a decision for a light Home Assistant no longer has is not counted")
    func staleIdsAreNotCounted() {
        let stale = settingLight(Parity.scenarioA, id: "light.removed_lamp", shown: false)
        let counts = hiddenLightsCounts(stale, lightIds: Parity.lightIds)
        #expect(counts.hidden == 6 && counts.suggested == 6)
    }

    @Test("a config saved before hidden lights decodes with no decisions")
    func oldConfigDecodesWithNoDecisions() throws {
        let old = #"{"baseUrl":"https://home.example","token":"fake","entityId":"","lightPinsJson":"[]"}"#
        let config = try JSONDecoder().decode(HaConfig.self, from: Data(old.utf8))
        #expect(config.hiddenLightsJson == "{}")
        #expect(config.lightVisibility == [:])
        #expect(config.hiddenLightIds.isEmpty)
    }

    @Test("decisions round-trip through the saved config; unparsable or unknown values are dropped")
    func savedDecisionsRoundTrip() throws {
        let config = HaConfig(baseUrl: "", token: "", entityId: "",
                              hiddenLightsJson: encodeLightVisibility(Parity.scenarioB))
        let decoded = try JSONDecoder().decode(HaConfig.self, from: JSONEncoder().encode(config))
        #expect(decoded.lightVisibility == Parity.scenarioB)
        #expect(decoded.hiddenLightIds == Set([
            "coffee_plug_led", "office_printer_status", "bedroom_speaker_ring",
            "garage_router_status_led", "window_candles",
        ].map { "light." + $0 }))
        #expect(HaConfig(baseUrl: "", token: "", entityId: "", hiddenLightsJson: "not json").lightVisibility == [:])
        let mixed = #"{"light.a":"autoHidden","light.b":"pinned","light.c":3}"#
        #expect(HaConfig(baseUrl: "", token: "", entityId: "", hiddenLightsJson: mixed).lightVisibility
            == ["light.a": .autoHidden])
    }

    @Test("encoding is compact with sorted keys, identical to Android's string")
    func encodingIsSortedCompact() {
        #expect(encodeLightVisibility(["light.b": .autoHidden, "light.a": .manualShown])
            == #"{"light.a":"manualShown","light.b":"autoHidden"}"#)
        #expect(encodeLightVisibility([:]) == "{}")
    }
}
