import Foundation

/// What one cell of the Lights widget holds.
public enum LightCell: Equatable, Sendable {
    /// Opens the room. It never switches anything.
    case room(LightRoom)
    case light(Light)
    /// A room's offline lights in one cell that takes no tap.
    case offline([Light])
}

/// The room's lines, then one cell for the offline lights that have none, so an offline light is never missing without
/// a trace. `held` are the lines as they were tapped (`LightsPlace.roomRows`).
func roomLightCells(_ room: LightRoom, held: [String] = []) -> [LightCell] {
    let lines = roomLines(room, held: held), shown = Set(lines.map(\.id))
    let offline = room.offline.filter { !shown.contains($0.id) }
    return lines.map(LightCell.light) + (offline.isEmpty ? [] : [.offline(offline)])
}

/// The held lines that are still in the room, in their order, reporting or not; then the lights that joined.
func roomLines(_ room: LightRoom, held: [String]) -> [Light] {
    let byId = Dictionary((room.lights + room.offline).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    let known = Set(held)
    return held.compactMap { byId[$0] } + room.lights.filter { !known.contains($0.id) }
}

/// At least one page, so an empty view still has its (empty) first page.
func lightCellPages(_ cells: [LightCell], perPage: Int) -> [[LightCell]] {
    let size = max(perPage, 1)
    return (0..<lightsPageCount(items: cells.count, pageSize: size)).map { lightsPage(cells, page: $0, pageSize: size) }
}
