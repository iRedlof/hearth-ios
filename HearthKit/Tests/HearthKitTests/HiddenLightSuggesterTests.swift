import Foundation
import Testing
@testable import HearthKit

/// The hidden-light suggester's four rules (registry category, hidden/disabled in HA, words, part of a
/// non-lamp device). Test names are shared with Android's `HiddenLightSuggesterTest`; the fixture's
/// expected first pass is Appendix B.3, and the word rule is ruling P2 (R4).
@Suite("Hidden lights are suggested for config entities, HA-hidden lights, status LEDs and device lights")
struct HiddenLightSuggesterTests {
    private func light(_ id: String, _ name: String) -> Light {
        Light(id: id, name: name, on: false, percent: nil, since: nil)
    }

    private func entity(_ id: String, device: String? = nil, category: String? = nil, hiddenBy: String? = nil,
                        disabledBy: String? = nil, primary: Bool = false, originalName: String? = "Part") -> HaRegistryEntity {
        HaRegistryEntity(entityId: id, deviceId: device, entityCategory: category, hiddenBy: hiddenBy,
                         disabledBy: disabledBy, hasEntityName: device != nil, name: nil,
                         originalName: primary ? nil : originalName)
    }

    /// One device ("Hub", id `dev_hub`) whose primary entity is a sensor, so it is a non-lamp device,
    /// carrying the given light rows.
    private func hubRegistry(_ lights: [HaRegistryEntity], nameByUser: String? = nil, name: String? = "Hub") -> HaLightRegistry {
        HaLightRegistry(entities: [entity("sensor.hub", device: "dev_hub", primary: true)] + lights,
                        devices: [HaRegistryDevice(id: "dev_hub", name: name, nameByUser: nameByUser)])
    }

    private func fixtureLight(_ objectId: String) throws -> Light {
        try #require(fixtureLights.first { $0.id == "light.\(objectId)" })
    }

    /// The fixture registry with one light's row replaced.
    private func registryReplacing(_ id: String, with row: (HaRegistryEntity) -> HaRegistryEntity) -> HaLightRegistry {
        let rows = fixtureRegistry.entities.values.sorted { $0.entityId < $1.entityId }
            .map { $0.entityId == id ? row($0) : $0 }
        return HaLightRegistry(entities: rows, devices: Array(fixtureRegistry.devices.values))
    }

    private func without(category: Bool = false, hiddenBy: Bool = false) -> (HaRegistryEntity) -> HaRegistryEntity {
        { row in
            HaRegistryEntity(entityId: row.entityId, deviceId: row.deviceId,
                             entityCategory: category ? nil : row.entityCategory,
                             hiddenBy: hiddenBy ? nil : row.hiddenBy, disabledBy: row.disabledBy,
                             hasEntityName: row.hasEntityName, name: row.name, originalName: row.originalName)
        }
    }

    // MARK: - Fixture (Appendix B.3)

    @Test func fixtureFirstPass() throws {
        #expect(fixtureLights.count == 41)
        #expect(suggestHiddenLights(fixtureLights, registry: fixtureRegistry).mapValues(\.text) == [
            "light.coffee_plug_led": "Config entity", "light.living_tv_backlight": "Backlight",
            "light.office_printer_status": "Diagnostic entity", "light.bedroom_speaker_ring": "Hidden in Home Assistant",
            "light.hall_thermostat_screen": "Part of Hall Thermostat", "light.garage_router_status_led": "Status LED"])
    }

    @Test func fixtureFirstPassReasons() {
        #expect(suggestHiddenLights(fixtureLights, registry: fixtureRegistry).mapValues(\.reason) == [
            "light.coffee_plug_led": .config, "light.living_tv_backlight": .backlight,
            "light.office_printer_status": .diagnostic, "light.bedroom_speaker_ring": .hiddenInHa,
            "light.hall_thermostat_screen": .partOfDevice, "light.garage_router_status_led": .statusLed])
    }

    @Test func manyLightsMatchOneByOne() throws {
        let all = suggestHiddenLights(fixtureLights, registry: fixtureRegistry)
        for light in fixtureLights {
            #expect(suggestHiddenLight(light, registry: fixtureRegistry) == all[light.id])
        }
    }

    // MARK: - Rule order

    @Test func configBeatsWordsAndDevice() throws {
        let led = try fixtureLight("coffee_plug_led")
        #expect(suggestHiddenLight(led, registry: fixtureRegistry)?.reason == .config)
        // Without its category it still matches the word rule ("led" on a non-lamp device), before rule 4.
        let uncategorised = registryReplacing(led.id, with: without(category: true))
        #expect(suggestHiddenLight(led, registry: uncategorised)?.reason == .statusLed)
    }

    @Test func hiddenInHaBeatsWordsAndDevice() throws {
        let ring = try fixtureLight("bedroom_speaker_ring")
        #expect(suggestHiddenLight(ring, registry: fixtureRegistry)?.reason == .hiddenInHa)
        let shownInHa = registryReplacing(ring.id, with: without(hiddenBy: true))
        #expect(suggestHiddenLight(ring, registry: shownInHa) == HiddenLightSuggestion(reason: .statusLed, text: "Status LED"))
    }

    @Test func disabledInHa() {
        let registry = HaLightRegistry(entities: [entity("light.attic", disabledBy: "user")], devices: [])
        #expect(suggestHiddenLight(light("light.attic", "Attic"), registry: registry)
            == HiddenLightSuggestion(reason: .disabledInHa, text: "Disabled in Home Assistant"))
    }

    @Test func hiddenBeatsDisabled() {
        let registry = HaLightRegistry(entities: [entity("light.attic", hiddenBy: "user", disabledBy: "user")], devices: [])
        #expect(suggestHiddenLight(light("light.attic", "Attic"), registry: registry)?.reason == .hiddenInHa)
    }

    @Test func diagnosticCategory() {
        let registry = HaLightRegistry(entities: [entity("light.attic", category: "diagnostic")], devices: [])
        #expect(suggestHiddenLight(light("light.attic", "Attic"), registry: registry)
            == HiddenLightSuggestion(reason: .diagnostic, text: "Diagnostic entity"))
    }

    // MARK: - Words (rule 3, ruling P2)

    @Test func wordsMatchWholeTokens() throws {
        #expect(suggestHiddenLight(try fixtureLight("string_lights"), registry: fixtureRegistry) == nil)   // "ring" in "string"
        #expect(suggestHiddenLight(light("light.statuses", "Statuses"), registry: fixtureRegistry) == nil)
        #expect(suggestHiddenLight(light("light.hub", "Hub-Status/2"), registry: fixtureRegistry)?.text == "Status LED")
    }

    @Test func phrasesMatchConsecutiveTokensInOneList() {
        let empty = HaLightRegistry(entities: [], devices: [])
        #expect(suggestHiddenLight(light("light.plug_mode", "Plug Power Behaviour On"), registry: empty) == nil)
        // The phrase may come from the object id alone, but never split across the name and the id.
        #expect(suggestHiddenLight(light("light.plug_do_not_disturb", "Plug Mode"), registry: empty)?.text == "Device setting")
        #expect(suggestHiddenLight(light("light.disturb", "Plug Do Not"), registry: empty) == nil)
    }

    @Test func nightLightNeedsNonLampDevice() throws {
        let fixtureNight = try fixtureLight("night_light")
        #expect(suggestHiddenLight(fixtureNight, registry: fixtureRegistry) == nil)
        let onHub = hubRegistry([entity("light.night_light", device: "dev_hub", originalName: "Night Light")])
        #expect(suggestHiddenLight(fixtureNight, registry: onHub) == HiddenLightSuggestion(reason: .nightLight, text: "Night light"))
    }

    @Test func nightLightWithoutRegistryEntryIsNeverSuggested() {
        #expect(suggestHiddenLight(light("light.hub_night_light", "Hub Night Light"), registry: hubRegistry([])) == nil)
    }

    @Test func powerOnBehaviourBothSpellings() {
        let empty = HaLightRegistry(entities: [], devices: [])
        let behavior = suggestHiddenLight(light("light.plug_power_on_behavior", "Plug Power On Behavior"), registry: empty)
        let behaviour = suggestHiddenLight(light("light.plug_power_on_behaviour", "Plug Power On Behaviour"), registry: empty)
        #expect(behavior == HiddenLightSuggestion(reason: .deviceSetting, text: "Device setting"))
        #expect(behaviour == HiddenLightSuggestion(reason: .deviceSetting, text: "Device setting"))
        #expect(suggestHiddenLight(light("light.plug_dnd", "Plug Do Not Disturb"), registry: empty)?.text == "Device setting")
    }

    @Test func noRegistryEntryUsesWordsOnly() {
        // "Hub Status" has no registry row: only the word rule runs, and "status" is a strong word.
        #expect(suggestHiddenLight(light("light.hub_status", "Hub Status"), registry: fixtureRegistry)
            == HiddenLightSuggestion(reason: .statusLed, text: "Status LED"))
    }

    @Test func ledStripIsShown() {
        #expect(suggestHiddenLight(light("light.kitchen_led_strip", "Kitchen LED Strip"), registry: fixtureRegistry) == nil)
    }

    @Test func switchStatusLedIsSuggested() {
        #expect(suggestHiddenLight(light("light.switch_status_led", "Switch Status LED"), registry: fixtureRegistry)
            == HiddenLightSuggestion(reason: .statusLed, text: "Status LED"))
    }

    @Test func weakWordAloneIsNotSuggested() {
        let empty = HaLightRegistry(entities: [], devices: [])
        for name in ["Hub Ring", "Hub LED", "Hub Button", "Hub Display"] {
            let id = "light." + name.lowercased().replacingOccurrences(of: " ", with: "_")
            #expect(suggestHiddenLight(light(id, name), registry: empty) == nil, "\(name)")
        }
        // A weak word on a lamp-only device (no non-light primary) is not enough either.
        let lampDevice = HaLightRegistry(entities: [entity("light.desk", device: "dev_desk", primary: true),
                                                    entity("light.desk_ring", device: "dev_desk")],
                                         devices: [HaRegistryDevice(id: "dev_desk", name: "Desk", nameByUser: nil)])
        #expect(suggestHiddenLight(light("light.desk_ring", "Desk Ring"), registry: lampDevice) == nil)
    }

    @Test func weakWordOnNonLampDeviceIsSuggested() {
        let registry = hubRegistry([entity("light.hub_ring", device: "dev_hub"), entity("light.hub_display", device: "dev_hub")])
        #expect(suggestHiddenLight(light("light.hub_ring", "Ring"), registry: registry)
            == HiddenLightSuggestion(reason: .statusLed, text: "Status LED"))
        #expect(suggestHiddenLight(light("light.hub_display", "Display"), registry: registry)
            == HiddenLightSuggestion(reason: .backlight, text: "Backlight"))
    }

    @Test func weakWordWithIndicatorWordIsSuggested() {
        let empty = HaLightRegistry(entities: [], devices: [])
        #expect(suggestHiddenLight(light("light.hub_button_indicator", "Hub Button Indicator"), registry: empty)?.text == "Status LED")
        // Group order: the weak "led" (made to count by "backlight") puts it in Status LED, ahead of Backlight.
        #expect(suggestHiddenLight(light("light.tv_led_backlight", "TV LED Backlight"), registry: empty)?.text == "Status LED")
        #expect(suggestHiddenLight(light("light.tv_display_backlight", "TV Display Backlight"), registry: empty)?.text == "Backlight")
        #expect(suggestHiddenLight(light("light.hub_dnd_display", "Hub Do Not Disturb Display"), registry: empty)?.text == "Backlight")
        #expect(suggestHiddenLight(light("light.plug_led_power_on_behavior", "Plug LED Power On Behavior"), registry: empty)?.text
            == "Status LED")
    }

    @Test func nightLightIsNotAnIndicatorWord() {
        let registry = hubRegistry([entity("light.hub_night_light_led", device: "dev_hub", primary: true)])
        // A primary light on the hub: rule 4 is off, so only "night light" itself can match.
        #expect(suggestHiddenLight(light("light.hub_night_light_led", "Night Light LED"), registry: registry)?.text == "Night light")
        #expect(suggestHiddenLight(light("light.night_light_ring", "Night Light Ring"), registry: HaLightRegistry(entities: [], devices: []))
            == nil)
    }

    @Test func exclusionWordsSkipOnlyTheWordRule() {
        let empty = HaLightRegistry(entities: [], devices: [])
        #expect(suggestHiddenLight(light("light.bedside", "Bedside Lamp Status"), registry: empty) == nil)
        #expect(suggestHiddenLight(light("light.desk_lamp_status", "Desk Status"), registry: empty) == nil)   // id excludes
        for name in ["Hall Ceiling Status", "Porch Bulb Status", "Pendant Indicator", "Wall Sconce Backlight",
                     "Lava Lamps Status", "TV Light Strip Backlight"] {
            #expect(suggestHiddenLight(light("light.x", name), registry: empty) == nil, "\(name)")
        }
        // Rules 1, 2 and 4 still apply to an excluded name.
        let config = HaLightRegistry(entities: [entity("light.bedside", category: "config")], devices: [])
        #expect(suggestHiddenLight(light("light.bedside", "Bedside Lamp Status"), registry: config)?.reason == .config)
        let onHub = hubRegistry([entity("light.hub_strip", device: "dev_hub")])
        #expect(suggestHiddenLight(light("light.hub_strip", "Hub LED Strip"), registry: onHub)?.text == "Part of Hub")
    }

    // MARK: - Device (rule 4)

    @Test func primaryBulbIsNeverRule4() throws {
        #expect(suggestHiddenLight(try fixtureLight("floor_lamp"), registry: fixtureRegistry) == nil)
        #expect(suggestHiddenLight(try fixtureLight("kitchen_island"), registry: fixtureRegistry) == nil)
        // Even on a non-lamp device, the device's primary light is not "part of" it.
        let onHub = hubRegistry([entity("light.hub", device: "dev_hub", primary: true)])
        #expect(suggestHiddenLight(light("light.hub", "Hub"), registry: onHub) == nil)
    }

    @Test func nonLampDeviceNeedsAPrimaryNonLightEntity() {
        // A device whose only non-light entities are diagnostic, config or named is not a non-lamp device.
        let registry = HaLightRegistry(
            entities: [entity("sensor.box_uptime", device: "dev_box", category: "diagnostic", primary: true),
                       entity("switch.box_wifi", device: "dev_box", category: "config", primary: true),
                       entity("sensor.box_power", device: "dev_box"),
                       entity("light.box_glow", device: "dev_box")],
            devices: [HaRegistryDevice(id: "dev_box", name: "Box", nameByUser: nil)])
        #expect(suggestHiddenLight(light("light.box_glow", "Box Glow"), registry: registry) == nil)
    }

    @Test func partOfDeviceNamesTheDevice() {
        let row = [entity("light.hub_glow", device: "dev_hub")]
        let glow = light("light.hub_glow", "Glow")
        #expect(suggestHiddenLight(glow, registry: hubRegistry(row))
            == HiddenLightSuggestion(reason: .partOfDevice, text: "Part of Hub"))
        #expect(suggestHiddenLight(glow, registry: hubRegistry(row, nameByUser: "Den Hub"))?.text == "Part of Den Hub")
        #expect(suggestHiddenLight(glow, registry: hubRegistry(row, nameByUser: " ", name: "Hub"))?.text == "Part of Hub")
        #expect(suggestHiddenLight(glow, registry: hubRegistry(row, name: nil))?.text == "Part of a device")
        // A device id with no device row still reads as a device.
        let noDeviceRow = HaLightRegistry(entities: hubRegistry(row).entities.values.map { $0 }, devices: [])
        #expect(suggestHiddenLight(glow, registry: noDeviceRow)?.text == "Part of a device")
    }

    /// Ruling P25: a ceiling fan's or range hood's light is a real room light, so rule 4 skips a
    /// device whose primary entity is a fan.
    @Test func fanDeviceLightIsNotPartOfDevice() {
        let registry = HaLightRegistry(
            entities: [entity("fan.den", device: "dev_fan", primary: true),
                       entity("light.den_fan_light", device: "dev_fan")],
            devices: [HaRegistryDevice(id: "dev_fan", name: "Den Fan", nameByUser: nil)])
        #expect(suggestHiddenLight(light("light.den_fan_light", "Den Fan Light"), registry: registry) == nil)
        #expect(suggestHiddenLights([light("light.den_fan_light", "Den Fan Light")], registry: registry).isEmpty)
        // Rules 1-3 still apply to a fan device's lights.
        let led = HaLightRegistry(
            entities: [entity("fan.den", device: "dev_fan", primary: true),
                       entity("light.den_fan_status", device: "dev_fan", category: "config")],
            devices: [HaRegistryDevice(id: "dev_fan", name: "Den Fan", nameByUser: nil)])
        #expect(suggestHiddenLight(light("light.den_fan_status", "Den Fan Status"), registry: led)?.text
            == "Config entity")
    }

    /// A light id listed twice is decided by its first light, even when that one is left shown.
    @Test func repeatedLightIdFirstLightWins() {
        let shownFirst = [light("light.dup", "Desk"), light("light.dup", "Status LED")]
        #expect(suggestHiddenLights(shownFirst, registry: HaLightRegistry(entities: [], devices: [])).isEmpty)
        let suggestedFirst = [light("light.dup", "Status LED"), light("light.dup", "Desk")]
        #expect(suggestHiddenLights(suggestedFirst, registry: HaLightRegistry(entities: [], devices: []))
            .mapValues(\.text) == ["light.dup": "Status LED"])
    }
}
