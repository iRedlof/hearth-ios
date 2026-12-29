import Foundation

/// Where the Lights widget is: the open view and its page, and the order on screen. Stored in the App Group by a
/// tap; every drawing resolves it first (`resolvedLightsPlace`).
public struct LightsPlace: Codable, Equatable, Sendable {
    public enum View: Codable, Equatable, Sendable {
        case rooms, room(LightRoomID)
    }

    public let view: View
    public let page: Int
    /// The rooms page that Back returns to.
    public let roomsPage: Int
    /// The rooms in the order they were drawn, held while the place is (ruling L-7).
    public let roomOrder: [LightRoomID]
    /// The lights of the open room in the order drawn, held likewise: one that stops reporting keeps its cell.
    /// Empty on the rooms view.
    public let roomRows: [String]
    /// The last tap on one of the widget's controls.
    public let touchedAt: Date
    /// The drawing of the last tap was held too, so the widget may still have its return to the rooms planned.
    public let wasHeld: Bool
    /// The light last tapped in this view. Nil after a tap that moved around.
    public let tapped: String?
    /// When each light was last switched, for `lightsDoubleTapLimit`. Older ones are left out.
    public let switched: [String: Date]
    /// When the tap that opened this room came, for `lightsJustOpenedLimit`. Nil after any other tap.
    public let openedAt: Date?

    public init(view: View, page: Int, roomsPage: Int, roomOrder: [LightRoomID], roomRows: [String] = [], touchedAt: Date,
                wasHeld: Bool = false, tapped: String? = nil, switched: [String: Date] = [:], openedAt: Date? = nil) {
        self.view = view; self.page = page; self.roomsPage = roomsPage
        self.roomOrder = roomOrder; self.roomRows = roomRows; self.touchedAt = touchedAt
        self.wasHeld = wasHeld; self.tapped = tapped; self.switched = switched; self.openedAt = openedAt
    }

    /// False once it was let go. Meant for a resolved place.
    var isHeld: Bool { touchedAt != .distantPast }
}

/// How long after the last tap the widget keeps its view and its order, in seconds.
public let lightsIdleReturn: TimeInterval = 120
/// How long after its room was opened a light's tile takes no tap, in seconds: the second of two quick taps on a room's tile
/// lands on the light that is drawn there now.
let lightsJustOpenedLimit: TimeInterval = 1

// MARK: - Taps

/// What a tap that only moves around does to the place.
public enum LightsMove: Codable, Equatable, Sendable {
    case open(LightsPlace.View), back, page(Int)
}

/// The place after a move at `now`. `shown` is the place of the drawing that was tapped, not the one for `now`: the
/// system may draw a planned change late, and a tap means what was on screen.
public func lightsPlace(_ shown: LightsPlace, after move: LightsMove, now: Date) -> LightsPlace {
    switch move {
    case .open(let view):
        shown.moved(to: view, page: 0, roomsPage: shown.view == .rooms ? shown.page : shown.roomsPage, at: now, opens: true)
    case .back:
        shown.moved(to: .rooms, page: shown.roomsPage, roomsPage: shown.roomsPage, at: now)
    case .page(let page):
        shown.moved(to: shown.view, page: max(page, 0), roomsPage: shown.roomsPage, at: now)
    }
}

/// Why a tap on a light's tile sends nothing. The text is for the log.
public enum LightsTapRefusal: String, Equatable, Sendable {
    /// Too soon after the same light's last command (`lightsDoubleTapLimit`).
    case doubleTap = "a double tap"
    /// Its room was opened by a tap just before (`lightsJustOpenedLimit`).
    case justOpened = "its room was opened just now"
    /// Another light may be where the finger expects a different one.
    case otherLight = "another light was there"
}

/// Why a tap on light `id` of the drawing `shown` may not send, shortly after the tap that `stored` holds; nil when it may.
/// Another light may be under the finger when:
/// - the order planned before the last tap came on screen while that one waited for its answer (a house with one room);
/// - the light last tapped is gone from the room, and the others moved up.
public func lightsTapRefusal(_ shown: LightsPlace, id: String, stored: LightsPlace?, now: Date) -> LightsTapRefusal? {
    guard shown.roomRows.contains(id) else { return .otherLight }
    guard let stored else { return nil }
    if let opened = stored.openedAt, (0..<lightsJustOpenedLimit).contains(now.timeIntervalSince(opened)) { return .justOpened }
    if stored.justSwitched(at: now)[id] != nil { return .doubleTap }
    guard (0..<lightsOtherLightLimit).contains(now.timeIntervalSince(stored.touchedAt)), let tapped = stored.tapped, tapped != id,
          stored.view == shown.view else { return nil }
    let cameTooSoon = stored.wasHeld && !shown.isHeld && shown.roomRows != stored.roomRows
    return cameTooSoon || !shown.roomRows.contains(tapped) ? .otherLight : nil
}

/// The place after a tap at `now` that switches light `id`: the view stays (ruling L-1) and the two minutes restart.
public func lightsPlace(_ shown: LightsPlace, switching id: String, stored: LightsPlace?, now: Date) -> LightsPlace {
    LightsPlace(view: shown.view, page: shown.page, roomsPage: shown.roomsPage, roomOrder: shown.roomOrder, roomRows: shown.roomRows,
                touchedAt: now, wasHeld: shown.isHeld, tapped: id,
                switched: (stored?.justSwitched(at: now) ?? [:]).merging([id: now]) { _, new in new })
}

// MARK: - Drawing

/// The place to draw at `now`. The stored one holds for `lightsIdleReturn` after its last tap. Then the widget is back
/// on the first rooms page, sorted again. `rooms` come from `lightRooms`. The page is cut to the ones there are when the
/// panel is made.
public func resolvedLightsPlace(_ stored: LightsPlace?, rooms: [LightRoom], now: Date) -> LightsPlace {
    let sorted = rooms.map(\.id)
    guard let stored, lightsPlaceHolds(stored, now: now) else {
        let view = onlyRoom(rooms) ?? .rooms
        return LightsPlace(view: view, page: 0, roomsPage: 0, roomOrder: sorted, roomRows: roomRows(rooms, view: view, held: []),
                           touchedAt: .distantPast)
    }
    let view = onlyRoom(rooms) ?? openView(stored, rooms: rooms)
    let page = view == stored.view ? stored.page : view == .rooms ? stored.roomsPage : 0
    return LightsPlace(view: view, page: max(page, 0), roomsPage: stored.roomsPage, roomOrder: heldOrder(stored.roomOrder, sorted: sorted),
                       roomRows: roomRows(rooms, view: view, held: view == stored.view ? stored.roomRows : []),
                       touchedAt: stored.touchedAt, wasHeld: stored.wasHeld, tapped: stored.tapped, switched: stored.switched, openedAt: stored.openedAt)
}

/// `rooms` in the place's order.
public func roomsInOrder(_ rooms: [LightRoom], _ place: LightsPlace) -> [LightRoom] {
    let byId = Dictionary(rooms.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    return heldOrder(place.roomOrder, sorted: rooms.map(\.id)).compactMap { byId[$0] }
}

/// When the place stops holding, and the widget returns to its rooms. Nil once it was let go.
func lightsPlaceEnd(_ place: LightsPlace) -> Date? {
    place.isHeld ? place.touchedAt.addingTimeInterval(lightsIdleReturn) : nil
}

private func lightsPlaceHolds(_ place: LightsPlace, now: Date) -> Bool {
    // A tap dated after `now` (the clock moved back) holds nothing.
    guard now >= place.touchedAt else { return false }
    return lightsPlaceEnd(place).map { now < $0 } ?? false
}

/// A house with one room has no rooms view: that room is the widget.
func onlyRoom(_ rooms: [LightRoom]) -> LightsPlace.View? {
    rooms.count == 1 ? rooms.first.map { .room($0.id) } : nil
}

/// The stored view, or the rooms when its room is gone.
private func openView(_ place: LightsPlace, rooms: [LightRoom]) -> LightsPlace.View {
    guard case .room(let id) = place.view else { return .rooms }
    return rooms.contains { $0.id == id } ? place.view : .rooms
}

/// The lines of the open room; none on the rooms view.
private func roomRows(_ rooms: [LightRoom], view: LightsPlace.View, held: [String]) -> [String] {
    guard case .room(let id) = view, let room = rooms.first(where: { $0.id == id }) else { return [] }
    return roomLines(room, held: held).map(\.id)
}

/// The held rooms that are there, then the others A to Z (whatever is on in them, so a light can't move them), and the
/// lights without an area last (ruling L-3).
private func heldOrder(_ held: [LightRoomID], sorted: [LightRoomID]) -> [LightRoomID] {
    let known = Set(held), present = Set(sorted)
    let all = held.filter(present.contains) + sorted.filter { !known.contains($0) }.sorted(by: roomNamePrecedes)
    return all.filter { $0 != .none } + all.filter { $0 == .none }
}

public extension LightsPlace {
    /// What a room's tile carries: the lights of the room it opens, so they are held from its first drawing.
    func opening(_ room: LightRoom) -> LightsPlace {
        LightsPlace(view: view, page: page, roomsPage: roomsPage, roomOrder: roomOrder, roomRows: room.lights.map(\.id), touchedAt: touchedAt,
                    wasHeld: wasHeld, tapped: tapped, switched: switched, openedAt: openedAt)
    }
}

extension LightsPlace {
    func onPage(_ page: Int) -> LightsPlace {
        LightsPlace(view: view, page: page, roomsPage: roomsPage, roomOrder: roomOrder, roomRows: roomRows, touchedAt: touchedAt,
                    wasHeld: wasHeld, tapped: tapped, switched: switched, openedAt: openedAt)
    }

    /// The stored place with the lines `drawn`, resolved from it, added: a light that joined keeps its cell in every later
    /// drawing. Nothing is taken away: a light or room that drops out for a moment finds its line again.
    func keeping(_ drawn: LightsPlace) -> LightsPlace {
        guard drawn.view == view else { return self }
        return LightsPlace(view: view, page: page, roomsPage: roomsPage, roomOrder: roomOrder,
                           roomRows: roomRows + drawn.roomRows.filter { !roomRows.contains($0) }, touchedAt: touchedAt,
                           wasHeld: wasHeld, tapped: tapped, switched: switched, openedAt: openedAt)
    }

    /// The lights a tap at `now` is too soon for. None whose tap is dated after `now` (the clock moved back).
    func justSwitched(at now: Date) -> [String: Date] {
        switched.filter { (0..<lightsDoubleTapLimit).contains(now.timeIntervalSince($0.value)) }
    }

    fileprivate func moved(to view: View, page: Int, roomsPage: Int, at now: Date, opens: Bool = false) -> LightsPlace {
        LightsPlace(view: view, page: page, roomsPage: roomsPage, roomOrder: roomOrder, roomRows: view == .rooms ? [] : roomRows,
                    touchedAt: now, wasHeld: isHeld, switched: switched, openedAt: opens ? now : nil)
    }
}
