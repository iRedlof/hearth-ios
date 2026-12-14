import Foundation
@testable import HearthKit

/// The parity fixture's 41 lights, parsed the way the widget parses `LIGHTS_TEMPLATE`. An unreadable
/// fixture gives an empty list, which every order/count expectation then fails on (and
/// `LightsParityFixtureTests` pins the fixture's bytes and shape).
let fixtureLights: [Light] = lightsFromTemplate((try? LightsParityFixture.templateJSON()) ?? "")

/// Scenario A: the suggester's first pass hides these six (Appendix B.3).
let autoHiddenA = lightIdSet([
    "coffee_plug_led", "living_tv_backlight", "office_printer_status",
    "bedroom_speaker_ring", "hall_thermostat_screen", "garage_router_status_led",
])

/// Scenario B: the manual choices on top of A show two and hide one more (Appendix B.2).
let hiddenB = lightIdSet([
    "coffee_plug_led", "office_printer_status", "bedroom_speaker_ring",
    "garage_router_status_led", "window_candles",
])

/// Appendix B.1: scenario A's 35 lights in widget order.
let expectedOrderA: [String] = lightIds([
    "kitchen_island", "floor_lamp", "desk_lamp",
    "bedroom_ceiling", "closet_light", "left_bedside_lamp", "primary_bedroom_reading_nook_lamp", "right_bedside_lamp",
    "buffet_lamps", "dining_chandelier", "dining_wall_sconces", "window_candles",
    "driveway_floodlight", "garage_ceiling", "workbench_strip",
    "hall_ceiling", "night_light", "stair_lights",
    "kitchen_ceiling", "pantry_light", "pendant_lights", "under_cabinet_strip_left", "under_cabinet_strip_right",
    "bookshelf_accent_lights", "corner_uplight", "fireplace_sconces", "living_ceiling", "sofa_lamp",
    "monitor_light_bar", "office_ceiling", "reading_lamp",
    "front_door_sconces", "path_lights", "porch_light", "string_lights",
])

/// Appendix B.2: B.1 without window_candles, with hall_thermostat_screen after hall_ceiling and
/// living_tv_backlight after living_ceiling (36 lights).
let expectedOrderB: [String] = expectedOrderA.reduce(into: [String]()) { out, id in
    guard id != "light.window_candles" else { return }
    out.append(id)
    if id == "light.hall_ceiling" { out.append("light.hall_thermostat_screen") }
    if id == "light.living_ceiling" { out.append("light.living_tv_backlight") }
}

/// The "lit" signature both scenarios share (Appendix B.4).
let fixtureOnSignature = "light.desk_lamp,light.floor_lamp,light.kitchen_island"

func lightIds(_ objectIds: [String]) -> [String] { objectIds.map { "light.\($0)" } }
func lightIdSet(_ objectIds: [String]) -> Set<String> { Set(objectIds.map { "light.\($0)" }) }

/// The moment the fixture was read (Dec 13 2026, 10:00 PST), a little after every light's `since`.
let fixtureNow = Date(timeIntervalSince1970: 1_797_184_800)

/// The fixture as the widget's payload after a good read (Hearth's own snapshot, no pins).
let fixtureSnap = LightsSnapshot(summary: lightsSummary(fixtureLights, now: fixtureNow), checkedAt: "10:00 AM",
                                 state: .ready, lights: fixtureLights)
/// The payload the scenarios read; they differ only in their hidden sets (`autoHiddenA`, `hiddenB`).
let snapA = fixtureSnap
let snapB = fixtureSnap

/// The fixture's entity and device registries (51 entity rows, 8 devices). An unreadable fixture gives
/// an empty registry, which the suggester's expectations then fail on.
let fixtureRegistry = HaLightRegistry(
    entities: (try? parseEntityRegistry(LightsParityFixture.entityRegistryJSON())) ?? [],
    devices: (try? parseDeviceRegistry(LightsParityFixture.deviceRegistryJSON())) ?? [])
