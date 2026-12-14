import Foundation

// The Hidden lights page's first-pass suggestions. Android `HiddenLightSuggester.kt` mirrors every rule
// here, and the two lanes share test names and the parity fixture's expected first pass (Appendix B.3).
//
// Rules run in order and the first match wins:
//   1. The registry's entity category: "Config entity" / "Diagnostic entity".
//   2. Hidden or disabled in Home Assistant.
//   3. Words in the light's name or object id (`HiddenLightWords.swift`, ruling P2).
//   4. A secondary light on a non-lamp device: "Part of <device>". Not on a device whose primary
//      entity is a fan (ruling P25): a ceiling fan's or range hood's light is a room light.
// A light with no registry entry gets rule 3 only.

public enum HiddenLightReason: String, Sendable {
    case config, diagnostic, hiddenInHa, disabledInHa, statusLed, backlight, nightLight, deviceSetting, partOfDevice
}

/// Why a light is suggested for hiding, and the reason line the Hidden lights page shows.
public struct HiddenLightSuggestion: Equatable, Sendable {
    public let reason: HiddenLightReason
    public let text: String
    public init(reason: HiddenLightReason, text: String) {
        self.reason = reason; self.text = text
    }
}

/// Rule 4's reason line when the device has neither a user name nor an integration name.
let hiddenLightUnnamedDevice = "a device"

/// One light's suggestion, or nil to leave it shown.
public func suggestHiddenLight(_ light: Light, registry: HaLightRegistry) -> HiddenLightSuggestion? {
    let devices = DeviceFacts(registry, deviceId: registry.entities[light.id]?.deviceId)
    return suggestion(for: light, registry: registry, devices: devices)
}

/// Every suggested light by id; lights left shown are absent. The per-device facts are worked out once,
/// so this stays linear in lights + registry rows. A repeated light id is decided by its first light,
/// even when that one is left shown.
public func suggestHiddenLights(_ lights: [Light], registry: HaLightRegistry) -> [String: HiddenLightSuggestion] {
    let devices = DeviceFacts(registry)
    var seen = Set<String>()
    return lights.reduce(into: [String: HiddenLightSuggestion]()) { out, light in
        guard seen.insert(light.id).inserted,
              let found = suggestion(for: light, registry: registry, devices: devices) else { return }
        out[light.id] = found
    }
}

/// The per-device facts the rules need: which devices are non-lamp devices, and which have a fan
/// as their primary entity (ruling P25: their lights are never "Part of" the device).
private struct DeviceFacts {
    let nonLamp: Set<String>
    let fan: Set<String>

    init(_ registry: HaLightRegistry) {
        nonLamp = Set(registry.entitiesByDevice.compactMap { id, rows in isNonLampDevice(rows) ? id : nil })
        fan = Set(registry.entitiesByDevice.compactMap { id, rows in hasFanPrimary(rows) ? id : nil })
    }

    /// Only `deviceId`'s facts: the single-light path.
    init(_ registry: HaLightRegistry, deviceId: String?) {
        let rows = deviceId.flatMap { registry.entitiesByDevice[$0] } ?? []
        nonLamp = deviceId.flatMap { isNonLampDevice(rows) ? [$0] : nil } ?? []
        fan = deviceId.flatMap { hasFanPrimary(rows) ? [$0] : nil } ?? []
    }
}

private func suggestion(for light: Light, registry: HaLightRegistry, devices: DeviceFacts) -> HiddenLightSuggestion? {
    guard let entry = registry.entities[light.id] else {
        return hiddenLightWordSuggestion(light, deviceIsNonLamp: false, partOfDevice: false)
    }
    if let byRegistry = categorySuggestion(entry) ?? visibilitySuggestion(entry) { return byRegistry }
    let deviceIsNonLamp = entry.deviceId.map(devices.nonLamp.contains) ?? false
    let onFanDevice = entry.deviceId.map(devices.fan.contains) ?? false
    let partOfDevice = entry.deviceId != nil && deviceIsNonLamp && !onFanDevice && !isPrimaryEntity(entry)
    if let byWords = hiddenLightWordSuggestion(light, deviceIsNonLamp: deviceIsNonLamp, partOfDevice: partOfDevice) {
        return byWords
    }
    return partOfDevice ? deviceSuggestion(entry.deviceId.flatMap { registry.devices[$0] }) : nil
}

// MARK: - Rules 1, 2 and 4

private func categorySuggestion(_ entry: HaRegistryEntity) -> HiddenLightSuggestion? {
    switch entry.entityCategory {
    case "config": HiddenLightSuggestion(reason: .config, text: "Config entity")
    case "diagnostic": HiddenLightSuggestion(reason: .diagnostic, text: "Diagnostic entity")
    default: nil
    }
}

private func visibilitySuggestion(_ entry: HaRegistryEntity) -> HiddenLightSuggestion? {
    if entry.hiddenBy != nil { return HiddenLightSuggestion(reason: .hiddenInHa, text: "Hidden in Home Assistant") }
    if entry.disabledBy != nil { return HiddenLightSuggestion(reason: .disabledInHa, text: "Disabled in Home Assistant") }
    return nil
}

/// "Part of <name_by_user ?? name>"; a blank name counts as missing, and with neither it reads
/// "Part of a device" (also when the device id has no device row).
private func deviceSuggestion(_ device: HaRegistryDevice?) -> HiddenLightSuggestion {
    let name = [device?.nameByUser, device?.name].lazy.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
        .first { !$0.isEmpty }
    return HiddenLightSuggestion(reason: .partOfDevice, text: "Part of \(name ?? hiddenLightUnnamedDevice)")
}

/// The device's main entity: named after the device itself (`has_entity_name`, no `original_name`).
private func isPrimaryEntity(_ entry: HaRegistryEntity) -> Bool {
    entry.hasEntityName && entry.originalName == nil
}

/// A device whose main entity is not a light (a plug, a TV, a thermostat): it has an entity with
/// domain ≠ `light`, no entity category, and the device's own name.
private func isNonLampDevice(_ rows: [HaRegistryEntity]) -> Bool {
    rows.contains { $0.domain != "light" && $0.entityCategory == nil && isPrimaryEntity($0) }
}

/// A device whose main entity is a fan (a ceiling fan, a range hood): its lights are room lights.
private func hasFanPrimary(_ rows: [HaRegistryEntity]) -> Bool {
    rows.contains { $0.domain == "fan" && $0.entityCategory == nil && isPrimaryEntity($0) }
}
