import Foundation

// QA-367: the lights that are on come first, so a tap used to move the tiles, and a second tap on the same spot
// switched the light that had moved there. After a tap the widget keeps its order and page for two minutes.

/// How long after a tap the Lights widget keeps its order and page, in seconds.
public let lightsOrderHoldTime: TimeInterval = 120

/// How long after a tap its spot, or an order drawn too soon, takes no tap for another light, in seconds. The tap's answer
/// may still be on the way until then.
let lightsOtherLightLimit: TimeInterval = 30

/// How soon after its last command a light's tile sends the next one, in seconds from that tap: a double tap is one command, though
/// the light may have answered in between and its tile asks for the opposite by then. As `tileScriptRepeatAfter` for scripts. The
/// lights, switches, fans and helpers on Favourites use it too (`TileRun.isDoubleTap`).
let lightsDoubleTapLimit: TimeInterval = 1.5

/// The order kept after a tap.
public struct LightsOrderHold: Codable, Equatable, Sendable {
    /// Every visible light in the order drawn, those that came since last. One that is gone keeps its place here.
    public let order: [String]
    /// The light last tapped and its tile on screen, from 0 on any page: the page can change by itself, under the finger.
    /// Nil after a page key: what comes on that tile then was asked for.
    public let tapped: String?
    public let tile: Int?
    public let touchedAt: Date
    /// That tap's drawing was held too, so a new order may already be planned and come on screen before the answer.
    public let wasHeld: Bool
    /// The lights switched last, each with its tap (`lightsDoubleTapLimit`); older ones are left out.
    public let switched: [String: Date]

    public init(order: [String], tapped: String?, tile: Int?, touchedAt: Date, wasHeld: Bool,
                switched: [String: Date] = [:]) {
        self.order = order; self.tapped = tapped; self.tile = tile; self.touchedAt = touchedAt; self.wasHeld = wasHeld
        self.switched = switched
    }

    /// Not for a tap dated after `now` (the clock moved back).
    func isActive(at now: Date) -> Bool { isWithin(lightsOrderHoldTime, of: now) }

    fileprivate func isWithin(_ limit: TimeInterval, of now: Date) -> Bool {
        (0..<limit).contains(now.timeIntervalSince(touchedAt))
    }

    /// With the lights of `drawn` it doesn't know yet at the end.
    func adding(_ drawn: [Light]) -> LightsOrderHold {
        let known = Set(order)
        return LightsOrderHold(order: order + drawn.map(\.id).filter { !known.contains($0) }, tapped: tapped, tile: tile,
                               touchedAt: touchedAt, wasHeld: wasHeld, switched: switched)
    }

    /// The lights a tap at `now` is too soon for. None whose tap is dated after `now` (the clock moved back).
    func justSwitched(at now: Date) -> [String: Date] {
        switched.filter { (0..<lightsDoubleTapLimit).contains(now.timeIntervalSince($0.value)) }
    }
}

/// The drawing a tile or page key belongs to; it carries this to its tap, which means what was on screen.
public struct LightsDrawn: Codable, Equatable, Sendable {
    /// `lightsPageFamily`.
    public let family: String
    public let order: [String]
    public let page: Int
    public let onSignature: String
    public let isHeld: Bool

    public init(size: PanelSize, order: [String], page: Int, onSignature: String, isHeld: Bool) {
        self.family = lightsPageFamily(size); self.order = order; self.page = page
        self.onSignature = onSignature; self.isHeld = isHeld
    }

    public var size: PanelSize? { lightsPageFamilySize(family) }

    /// As an intent's text; "" if it can't be written, which reads as none.
    public var encoded: String {
        (try? JSONEncoder().encode(self)).map { String(decoding: $0, as: UTF8.self) } ?? ""
    }

    /// Nil for a key drawn before the update, which carries none.
    public init?(encoded: String) {
        guard let drawn = try? JSONDecoder().decode(LightsDrawn.self, from: Data(encoded.utf8)) else { return nil }
        self = drawn
    }
}

/// `ordered` (`orderedLights`) in the held order, the lights that came since at the end.
func lightsInHeldOrder(_ ordered: [Light], _ hold: LightsOrderHold) -> [Light] {
    let byId = Dictionary(ordered.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    return hold.adding(ordered).order.compactMap { byId[$0] }
}

/// What a tap on a light's tile may do.
public enum LightsTapAnswer: Equatable, Sendable {
    /// Its command may go: the record to store.
    case go(LightsPageState)
    /// Too soon after the same light's last command: a double tap (`lightsDoubleTapLimit`).
    case doubleTap
    /// Its opposite key took the place of a waiting tile less than a second ago (`LightsNewKeys`).
    case newKey
    /// Another light is where the finger expects a different one.
    case otherLight
}

/// A tap on light `id` of `drawn`: if it may go, that order and page are held from `now`. One that may not changes nothing stored.
/// `isRepeat`: the light still waits for the same command (`lightTapIsRepeat`), so this tap sends none and doesn't count as its last.
/// Another light is under the finger, shortly after the last tap, when:
/// - The new order was planned before the last tap and came on screen while that one waited for its answer.
/// - A light is gone, and another took the tile last tapped, on this page or on the one the widget went back to.
public func lightsPageAfterTap(_ stored: LightsPageState?, id: String, isRepeat: Bool = false, drawn: LightsDrawn, now: Date) -> LightsTapAnswer {
    guard let place = drawn.order.firstIndex(of: id), let size = drawn.size else { return .otherLight }
    let tile = place % lightsPageSize(size)
    let switched = stored?.hold?.justSwitched(at: now) ?? [:]
    if switched[id] != nil { return .doubleTap }
    if widgetKeyIsNew(since: stored?.newKeys?.since[id], tapped: now) { return .newKey }
    if let stored, let hold = stored.hold, hold.isWithin(lightsOtherLightLimit, of: now) {
        let cameTooSoon = hold.wasHeld && !drawn.isHeld
        if cameTooSoon {
            let expected = lightsPage(hold.order, page: stored.page, pageSize: lightsPageSize(size))
            guard expected.indices.contains(tile), expected[tile] == id else { return .otherLight }
        }
        if hold.tile == tile, hold.tapped != id { return .otherLight }
    }
    let hold = LightsOrderHold(order: drawn.order, tapped: id, tile: tile, touchedAt: now, wasHeld: drawn.isHeld,
                               switched: isRepeat ? switched : switched.merging([id: now]) { _, new in new })
    return .go(LightsPageState(page: drawn.page, onSignature: drawn.onSignature, hold: hold, newKeys: stored?.newKeys))
}

/// The record after a page key of `drawn`. It holds nothing by itself; an order that is held stays so for two more minutes.
public func lightsPageAfterTurn(_ stored: LightsPageState?, to page: Int, drawn: LightsDrawn, now: Date) -> LightsPageState {
    let order = stored?.hold.flatMap { $0.isActive(at: now) ? $0.order : nil } ?? (drawn.isHeld ? drawn.order : nil)
    let hold = order.map { LightsOrderHold(order: $0, tapped: nil, tile: nil, touchedAt: now, wasHeld: true,
                                          switched: stored?.hold?.justSwitched(at: now) ?? [:]) }
    return LightsPageState(page: page, onSignature: drawn.onSignature, hold: hold, newKeys: stored?.newKeys)
}

/// When a widget drawing `page` must redraw by itself, soonest first: as each waiting tap runs out (`lightsRedrawDates`),
/// and when its order is no longer held.
public func lightsDrawDates(page: LightsPageState, remaining: [String: LightPending], after now: Date) -> [Date] {
    let end = page.hold.map { $0.touchedAt.addingTimeInterval(lightsOrderHoldTime + 0.01) }
    return Set(lightsRedrawDates(remaining: remaining, after: now) + [end].compactMap { $0 }.filter { $0 > now }).sorted()
}

/// One reload of the widget worked out: what to draw and when, and the records it was made from.
public struct LightsDrawings: Sendable {
    /// Now, then every later moment at which it looks different by itself.
    public let drawings: [(date: Date, panel: LightsPagedPanel)]
    public let page: LightsPageState
    public let remaining: [String: LightPending]
    public let stored: LightsPageState?
    public let pending: [String: LightPending]
}

/// The drawings of `snap`, whose read began at `readAt`. Only now, with the read over, are the records loaded, and only then is the
/// clock asked: a tap made while Home Assistant was read is never later than its drawing, which would pass for a clock set
/// back, and its hold and its wait would be dropped (QA-367).
public func lightsDrawings(_ snap: LightsSnapshot, hidden: Set<String>, size: PanelSize, readAt: Date,
                           load: () -> (stored: LightsPageState?, pending: [String: LightPending]),
                           clock: () -> Date = { .now }) -> LightsDrawings {
    let (stored, pending) = load()
    let now = clock()
    let result = lightsPagedPanel(snap, hidden: hidden, pending: pending, stored: stored, size: size, readAt: readAt, now: now)
    var drawings = [(date: now, panel: result.panel)]
    for date in lightsDrawDates(page: result.page, remaining: result.remaining, after: now) {
        // Read before now: a tap still waiting now has no answer then, also one made during the read (QA-390).
        let panel = lightsPagedPanel(snap, hidden: hidden, pending: result.remaining, stored: result.page,
                                     size: size, readAt: now, now: date).panel
        drawings.append((date: date, panel: panel))
    }
    let newKeys = LightsNewKeys.after(stored?.newKeys, drawing: result.panel, pending: result.remaining, now: now)
    return LightsDrawings(drawings: drawings, page: result.page.with(newKeys: newKeys), remaining: result.remaining, stored: stored, pending: pending)
}
