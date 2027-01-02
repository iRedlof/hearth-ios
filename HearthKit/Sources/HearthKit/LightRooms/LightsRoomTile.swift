import Foundation

enum LightsRoomCopy {
    static let noneFound = "No lights found"
    static let noneVisible = "No lights to show"
    static let allOff = "All off"
    static let offline = "Offline"
    static let title = "Lights"
    static let checked = "Checked"
}

/// One cell of the Lights widget as drawn.
public struct LightsRoomTile: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        /// Drawn with a chevron, never like a light. `isLit`: its count is in the amber pill.
        case opens(isLit: Bool)
        /// Drawn with a bulb. `isLit`: the dark tile, its bulb in `rgb`.
        case light(isLit: Bool, rgb: UInt32?)
        case offline
    }

    public enum Tap: Equatable, Sendable {
        case nothing
        /// Opens a room. `from` is what the control carries.
        case open(LightRoomID, from: LightsPlace)
        case toggle(id: String, turnOn: Bool)
    }

    public let id: String
    public let kind: Kind
    public let name: String
    /// The state words, fullest first; any one of them is enough.
    public let readings: [String]
    public let isDimmed: Bool
    public let tap: Tap
    /// The whole tile for the screen reader, whatever was shortened.
    public let spoken: String
}

/// The name a room is shown by.
func lightRoomName(_ id: LightRoomID) -> String {
    switch id {
    case .area(let name): lightsSpaced(name)
    case .none: lightsRoomFallback
    }
}

/// Turns cells into tiles for one moment.
struct LightsRoomTiles {
    let age: LightsAge
    /// Still waiting for Home Assistant to show them.
    let pending: [String: LightPending]

    func tile(_ cell: LightCell, place: LightsPlace) -> LightsRoomTile {
        switch cell {
        case .room(let room): self.room(room, place)
        case .light(let light): self.light(light)
        case .offline(let lights): offline(lights)
        }
    }

    /// "2 on", or "was 2 on" from an old reading. The number alone where that is too wide (ruling L-4).
    static func counts(_ count: Int, isLive: Bool) -> [String] {
        let number = isLive ? "\(count)" : "was \(count)"
        return ["\(number) on", number]
    }

    private func room(_ room: LightRoom, _ place: LightsPlace) -> LightsRoomTile {
        let name = lightRoomName(room.id), on = room.onCount
        let words = room.lights.isEmpty ? [LightsRoomCopy.offline] : on > 0 ? Self.counts(on, isLive: age.isLive) : [was("off", live: "Off")]
        let missing = room.offline.isEmpty ? nil : "\(room.offline.count) offline"
        let count = room.lights.isEmpty ? nil : on > 0 ? "\(was("\(on) on", live: "\(on) on")) of \(room.lights.count)" : was("all off", live: "all off")
        return LightsRoomTile(id: "room-\(roomKey(room.id))", kind: .opens(isLit: on > 0 && age.isLive), name: name, readings: words,
                              isDimmed: room.lights.isEmpty || !age.isLive, tap: .open(room.id, from: place.opening(room)),
                              spoken: [name, count, missing, "opens room"].compactMap { $0 }.joined(separator: ", "))
    }

    /// An area called "Other" and the lights without one are two tiles.
    private func roomKey(_ id: LightRoomID) -> String {
        switch id {
        case .area(let name): "area-\(name)"
        case .none: "none"
        }
    }

    private func offline(_ lights: [Light]) -> LightsRoomTile {
        let names = lights.map(\.name).joined(separator: ", ")
        return LightsRoomTile(id: "offline", kind: .offline, name: names, readings: ["\(LightsRoomCopy.offline) · \(lights.count)"],
                              isDimmed: true, tap: .nothing, spoken: "\(lights.count) offline: \(names)")
    }

    private func light(_ light: Light) -> LightsRoomTile {
        let isOn = lightIsLit(light), isLit = isOn && age.isLive
        let waiting = light.available ? pending[light.id].map { $0.turnOn ? "Turning on" : "Turning off" } : nil
        let readings = !light.available ? [PanelCopy.unavailable, LightsRoomCopy.offline] : waiting.map { ["\($0)…", $0] } ?? state(light)
        let state = waiting == nil && isLit ? ["On", light.percent.map { "\($0)%" }].compactMap { $0 }.joined(separator: ", ") : readings[0]
        // A waiting tile still takes its tap, which sends nothing: without a key there, iOS would open Hearth.
        return LightsRoomTile(id: light.id, kind: .light(isLit: isLit, rgb: isLit ? light.rgb : nil), name: light.name, readings: readings,
                              isDimmed: !light.available || waiting != nil || !age.isLive,
                              tap: light.available && !age.isDown ? .toggle(id: light.id, turnOn: !light.on) : .nothing,
                              spoken: "\(light.name), \(state)")
    }

    private func state(_ light: Light) -> [String] {
        guard light.on else { return [was("off", live: "Off")] }
        guard age.isLive else { return ["was on"] }
        return light.percent.map { ["On · \($0)%", "\($0)%"] } ?? ["On"]
    }

    private func was(_ word: String, live: String) -> String { age.isLive ? live : "was \(word)" }
}
