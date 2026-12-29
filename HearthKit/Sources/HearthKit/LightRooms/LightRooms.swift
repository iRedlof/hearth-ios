import Foundation

// The Lights widget's rooms. Android mirrors every rule here on the same fixtures
// (`lights_parity_41.json`, `lights_rooms_cases.json`).

/// A room of the Lights widget: a Home Assistant area, or `none` for the lights without one. A real
/// area called "Other" is `.area("Other")`, never mixed with the "Other" tile `none` is drawn as.
public enum LightRoomID: Codable, Hashable, Sendable {
    case area(String), none
}

/// One room's lights, A to Z. Offline ones are kept apart: they never count as on, or in "of N".
public struct LightRoom: Equatable, Sendable {
    public let id: LightRoomID
    /// The lights that report on or off.
    public let lights: [Light]
    /// The ones that don't (`unavailable`, `unknown`).
    public let offline: [Light]

    public init(id: LightRoomID, lights: [Light], offline: [Light]) {
        self.id = id; self.lights = lights; self.offline = offline
    }

    public var onCount: Int { lights.filter(lightIsLit).count }
}

/// The rooms of the lights that aren't hidden: rooms with something on first, then the rest, both
/// A to Z, and the lights without an area last whatever is on (ruling L-3). A light's place in its
/// room never depends on its state.
public func lightRooms(_ lights: [Light], hidden: Set<String>) -> [LightRoom] {
    let shown = lights.filter { !hidden.contains($0.id) }
    return Dictionary(grouping: shown, by: lightRoomID)
        .map { id, members in
            let sorted = members.sorted(by: lightPrecedesInRoom)
            return LightRoom(id: id, lights: sorted.filter(\.available), offline: sorted.filter { !$0.available })
        }
        .sorted(by: roomPrecedes)
}

/// The room a light is shown in: its area, or `none` when that is missing or blank.
func lightRoomID(_ light: Light) -> LightRoomID { roomName(light).map(LightRoomID.area) ?? .none }

private func roomPrecedes(_ a: LightRoom, _ b: LightRoom) -> Bool {
    if (a.id == .none) != (b.id == .none) { return b.id == .none }
    if (a.onCount > 0) != (b.onCount > 0) { return a.onCount > 0 }
    return roomNamePrecedes(a.id, b.id)
}

/// Rooms by name; the lights without an area after every named room.
func roomNamePrecedes(_ a: LightRoomID, _ b: LightRoomID) -> Bool {
    let x = areaName(a), y = areaName(b)
    // As they are drawn: a space before a name doesn't put it first.
    let order = roomCompare(x.map(lightsSpaced), y.map(lightsSpaced))
    // Two areas whose names differ only in case or spaces still have one order.
    return order != 0 ? order < 0 : scalarOrder(x ?? "", y ?? "")
}

private func areaName(_ id: LightRoomID) -> String? {
    if case .area(let name) = id { name } else { nil }
}

func lightPrecedesInRoom(_ a: Light, _ b: Light) -> Bool {
    let name = lightsNameCompare(a.name, b.name)
    return name != 0 ? name < 0 : scalarOrder(a.id, b.id)
}
