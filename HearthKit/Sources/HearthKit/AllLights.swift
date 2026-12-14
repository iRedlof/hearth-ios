import Foundation

// The All lights screen ("Lights ›" on the Lights widget): every visible light by room, the lit
// summary, the Hidden section and All off's targets. Android's `AllLights.kt` mirrors these rules.

private enum AllLightsCopy {
    static let noun = "light"
    static let roomNoun = "room"
    static let allOff = "All off"
    static let everyOff = "Every light is off"
    static let noneVisible = "No lights to show"
    static let hidden = "Hidden"
    static let separator = " · "
}

/// The fewest and most `brightness_pct` the brightness bar sends: 0 would turn the light off.
private let brightnessRange = 1...100

/// One room's group: its name ("Kitchen", or "Other" for lights with no area), its header
/// ("Kitchen · 1 on" / "Bedroom · All off") and its lights in name order.
public struct AllLightsRoom: Equatable, Sendable {
    public let name: String
    public let header: String
    public let lights: [Light]
}

/// The screen's model. Hidden lights count nowhere but the Hidden section: not in the subtitle, the
/// summary or a room.
public struct AllLightsModelData: Equatable, Sendable {
    /// "35 lights in 8 rooms" (visible lights), or "No lights to show".
    public let subtitle: String
    /// "3 on".
    public let onTitle: String
    /// The lit lights' names in widget order joined by " · ", or "Every light is off".
    public let onDetail: String
    /// Rooms A–Z by area name, lights with no area last under "Other".
    public let rooms: [AllLightsRoom]
    /// The hidden lights Home Assistant has, by room then name.
    public let hidden: [Light]
    /// "Hidden · 6"; nil when no light is hidden.
    public let hiddenTitle: String?
}

/// The screen for `lights` with `hidden` left out of the rooms. Inside a room lights keep the
/// widget's room/name/id order without its lit-first rule, so a row never moves when switched.
public func allLightsModel(_ lights: [Light], hidden: Set<String>) -> AllLightsModelData {
    let visible = lights.filter { !hidden.contains($0.id) }.sorted(by: allLightsRowPrecedes)
    let lit = orderedLights(visible, hidden: []).filter(lightIsLit)
    let rooms = allLightsRooms(visible)
    let hiddenLights = lights.filter { hidden.contains($0.id) }.sorted(by: allLightsRowPrecedes)
    return AllLightsModelData(
        subtitle: visible.isEmpty ? AllLightsCopy.noneVisible
            : "\(PanelCopy.counted(visible.count, AllLightsCopy.noun)) in \(PanelCopy.counted(rooms.count, AllLightsCopy.roomNoun))",
        onTitle: "\(lit.count) on",
        onDetail: lit.isEmpty ? AllLightsCopy.everyOff : lit.map(\.name).joined(separator: AllLightsCopy.separator),
        rooms: rooms,
        hidden: hiddenLights,
        hiddenTitle: hiddenLights.isEmpty ? nil : "\(AllLightsCopy.hidden)\(AllLightsCopy.separator)\(hiddenLights.count)")
}

/// What All off turns off: the visible lights that are on and reporting, in widget order. Hidden
/// lights (status LEDs, indicators) are never touched.
public func allOffTargets(_ lights: [Light], hidden: Set<String>) -> [String] {
    orderedLights(lights, hidden: hidden).filter(lightIsLit).map(\.id)
}

/// The brightness bar shows only under a dimmable light that is on and reporting.
public func showsBrightness(_ light: Light) -> Bool { light.available && light.on && light.dimmable }

/// The bar's value as the `brightness_pct` to send: rounded, clamped to 1…100.
public func brightnessPercent(_ value: Double) -> Int {
    guard !value.isNaN else { return brightnessRange.lowerBound }
    let clamped = min(max(value, Double(brightnessRange.lowerBound)), Double(brightnessRange.upperBound))
    return Int(clamped.rounded())
}

/// A row's state line, the widget tile's: "On · 80%", "On", "Off", "Unavailable".
public func allLightsReading(_ light: Light) -> String {
    lightsTile(light, unreachable: false, pending: nil).reading
}

/// The room a light is listed under: its area, or "Other" when it has none (missing or blank).
public func allLightsRoomName(_ light: Light) -> String { roomName(light) ?? lightsRoomFallback }

/// Visible lights (already in row order) grouped by room, rooms in row order. A real area named
/// "Other" stays its own group, apart from the lights with no area.
private func allLightsRooms(_ sorted: [Light]) -> [AllLightsRoom] {
    let groups = sorted.reduce(into: [[Light]]()) { groups, light in
        if let last = groups.last?.first, roomName(last) == roomName(light) {
            groups[groups.count - 1].append(light)
        } else {
            groups.append([light])
        }
    }
    return groups.map { lights in
        let name = allLightsRoomName(lights[0])
        let on = lights.filter(lightIsLit).count
        let state = on > 0 ? "\(on) on" : AllLightsCopy.allOff
        return AllLightsRoom(name: name, header: "\(name)\(AllLightsCopy.separator)\(state)", lights: lights)
    }
}

/// Room A–Z (no area last), then name, then `entity_id`: the widget's order less its lit-first rule.
private func allLightsRowPrecedes(_ a: Light, _ b: Light) -> Bool {
    let room = roomCompare(roomName(a), roomName(b))
    if room != 0 { return room < 0 }
    let name = lightsNameCompare(a.name, b.name)
    if name != 0 { return name < 0 }
    return scalarOrder(a.id, b.id)
}
