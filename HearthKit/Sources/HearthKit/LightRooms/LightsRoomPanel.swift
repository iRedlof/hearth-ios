import Foundation

/// What the header says beside the title.
public struct LightsStatus: Equatable, Sendable {
    public enum Tone: Sendable { case lit, was, quiet }

    /// Fullest first; the last is the least that may be drawn.
    public let forms: [String]
    public let tone: Tone

    init(_ forms: [String], _ tone: Tone) { self.forms = forms; self.tone = tone }
}

/// The Lights widget's rooms as drawn at one moment: every word and what each tap does.
public struct LightsRoomPanel: Equatable, Sendable {
    public enum Title: Equatable, Sendable {
        /// "Lights ›", the labelled link to All lights.
        case home
        /// "‹ Kitchen": one key.
        case back(String)
    }

    public let title: Title
    /// "1/2" after a room's name, when it has more pages.
    public let part: String?
    public let status: LightsStatus?
    /// "of 32", beside a count. It goes early when the header is narrow.
    public let total: String?
    /// "3 offline", when no cell says it.
    public let offline: String?
    /// The time after "Checked".
    public let checked: String?
    public let showsReload: Bool
    /// Why the last read failed, over the tiles.
    public let notice: String?
    /// In place of the tiles.
    public let prompt: PanelPrompt?
    public let tiles: [LightsRoomTile]
    public let pageCount: Int
    /// What this drawing shows. Its controls carry it.
    public let place: LightsPlace

    public var page: Int { place.page }

    /// The header's counts for the screen reader, whatever was left out of the drawing.
    public func spokenHeader(showsStamp: Bool) -> String {
        let count = [status?.forms.first, total].compactMap { $0 }.joined(separator: " ")
        return [count.isEmpty ? nil : count, offline, showsStamp ? nil : checked.map { "checked \($0)" }].compactMap { $0 }.joined(separator: ", ")
    }
}

/// The open view before it is split into pages: what the fitting measures. Everything that depends on the time is worked
/// out for `now`, so a planned later drawing looks as a new one would then.
struct LightsRoomContent {
    let snapshot: LightsSnapshot
    let age: LightsAge
    let rooms: [LightRoom]
    let place: LightsPlace
    private let tiles: LightsRoomTiles
    private let hasLights: Bool

    init(_ input: LightsRoomInput, now: Date) {
        let lights = input.lights
        snapshot = input.snapshot; hasLights = !lights.isEmpty
        age = LightsAge(input.snapshot, now: now)
        rooms = lightRooms(lights, hidden: input.hidden)
        place = resolvedLightsPlace(input.place, rooms: rooms, now: now)
        tiles = LightsRoomTiles(age: age, pending: applyLightPending(lights, pending: input.pending, now: now).remaining)
    }

    private var openRoom: LightRoom? {
        guard case .room(let id) = place.view else { return nil }
        return rooms.first { $0.id == id }
    }

    /// The open view's cells, for all its pages.
    var cells: [LightCell] {
        openRoom.map { roomLightCells($0, held: place.roomRows) } ?? roomsInOrder(rooms, place).map(LightCell.room)
    }

    /// What the grid is planned for: the cells, and in a room every offline light with a tile of its own. One that comes
    /// back then moves nothing.
    var plannedCells: [LightCell] {
        cells.flatMap { cell in if case .offline(let lights) = cell { [cell] + lights.map(LightCell.light) } else { [cell] } }
    }

    /// The Offline cell goes when its last light is back, so it is never one more.
    static func plannedCount(_ planned: [LightCell]) -> Int {
        planned.filter { if case .offline = $0 { false } else { true } }.count
    }

    /// The cell with nothing waiting or old.
    func settledTile(_ cell: LightCell) -> LightsRoomTile {
        LightsRoomTiles(age: .live, pending: [:]).tile(cell, place: place)
    }

    /// Every page's room tiles while the reading is old; none while it is live.
    var oldRoomTiles: [LightsRoomTile] {
        age.isLive || place.view != .rooms ? [] : cells.map { tiles.tile($0, place: place) }
    }

    func panel(perPage: Int) -> LightsRoomPanel {
        let body = self.body, showsTiles = body.prompt == nil
        let pages = showsTiles ? lightCellPages(cells, perPage: perPage) : [[]]
        let shown = place.onPage(min(place.page, pages.count - 1))
        let title: LightsRoomPanel.Title = if case .room(let id) = place.view, showsTiles, onlyRoom(rooms) == nil { .back(lightRoomName(id)) } else { .home }
        let words = showsTiles ? header : nil
        return LightsRoomPanel(
            title: title, part: title != .home && pages.count > 1 ? "\(shown.page + 1)/\(pages.count)" : nil,
            status: words?.status, total: words?.total, offline: showsTiles ? offlineNote : nil,
            checked: age.isLive ? panelCheckedTime(snapshot.checkedAt) : nil, showsReload: snapshot.state != .setup,
            notice: body.notice, prompt: body.prompt, tiles: pages[shown.page].map { tiles.tile($0, place: shown) },
            pageCount: pages.count, place: shown)
    }

    /// What stands in for the tiles, or over them.
    private var body: (prompt: PanelPrompt?, notice: String?) {
        if let prompt = panelPrompt(state: snapshot.state, error: snapshot.error, hasItems: hasLights, choice: LightsRoomCopy.noneFound,
                                    empty: LightsRoomCopy.noneFound) {
            // There is no rail to carry the message, so the card always says it.
            return (PanelPrompt(message: prompt.message, action: prompt.action), nil)
        }
        if rooms.isEmpty { return (PanelPrompt(message: LightsRoomCopy.noneVisible, action: nil), nil) }
        return (nil, panelNotice(error: snapshot.error, prompt: nil))
    }

    // MARK: The header

    /// The counts cover the open room, or the whole house. Offline lights are in neither number.
    private var header: (status: LightsStatus?, total: String?) {
        let working = openRoom?.lights ?? rooms.flatMap(\.lights), onCount = working.filter(lightIsLit).count
        guard !working.isEmpty else {
            return (openRoom == nil ? LightsStatus(["\(offlineCount) offline", LightsRoomCopy.offline], .quiet) : nil, nil)
        }
        if let askedAt = age.askedAt {
            let time = widgetClock(askedAt)
            return (onCount > 0 ? LightsStatus(["\(onCount) on at \(time)", "was \(onCount) on"], .was)
                : LightsStatus(["\(LightsRoomCopy.allOff) at \(time)", "was all off"], .was), nil)
        }
        guard onCount > 0 else { return (LightsStatus(["\(LightsRoomCopy.allOff) · \(working.count)", LightsRoomCopy.allOff], .quiet), nil) }
        return (LightsStatus(["\(onCount) on", "\(onCount)"], .lit), "of \(working.count)")
    }

    private var offlineCount: Int { rooms.map(\.offline.count).reduce(0, +) }

    private var offlineNote: String? {
        guard age.isLive, place.view == .rooms, offlineCount > 0, rooms.contains(where: { !$0.lights.isEmpty }) else { return nil }
        return "\(offlineCount) offline"
    }
}
