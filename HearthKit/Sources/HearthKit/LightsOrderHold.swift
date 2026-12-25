import Foundation

// QA-367: the lights that are on come first, so a tap used to move the tiles, and a second tap on the same spot
// switched the light that had moved there. After a tap the widget keeps its order and page for two minutes.

/// How long after a tap the Lights widget keeps its order and page, in seconds.
public let lightsOrderHoldTime: TimeInterval = 120

/// How long after a tap its spot, or an order drawn too soon, takes no tap for another light, in seconds. The tap's answer
/// may still be on the way until then.
let lightsOtherLightLimit: TimeInterval = 30

/// The order kept after a tap.
public struct LightsOrderHold: Codable, Equatable, Sendable {
    /// Every visible light in the order drawn, those that came since last. One that is gone keeps its place here.
    public let order: [String]
    /// The light last tapped, and where it was in the order drawn (its page and tile).
    public let tapped: String
    public let spot: Int
    public let touchedAt: Date
    /// That tap's drawing was held too, so a new order may already be planned and come on screen before the answer.
    public let wasHeld: Bool

    public init(order: [String], tapped: String, spot: Int, touchedAt: Date, wasHeld: Bool) {
        self.order = order; self.tapped = tapped; self.spot = spot; self.touchedAt = touchedAt; self.wasHeld = wasHeld
    }

    /// Not for a tap dated after `now` (the clock moved back).
    func isActive(at now: Date) -> Bool { isWithin(lightsOrderHoldTime, of: now) }

    fileprivate func isWithin(_ limit: TimeInterval, of now: Date) -> Bool {
        (0..<limit).contains(now.timeIntervalSince(touchedAt))
    }

    /// With the lights of `drawn` it doesn't know yet at the end.
    func adding(_ drawn: [Light]) -> LightsOrderHold {
        let known = Set(order)
        return LightsOrderHold(order: order + drawn.map(\.id).filter { !known.contains($0) }, tapped: tapped, spot: spot,
                               touchedAt: touchedAt, wasHeld: wasHeld)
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

/// The record after a tap on light `id` of `drawn`: that order and page, held from `now`. Nil: send nothing, because
/// shortly after the last tap another light is where the finger expects a different one:
/// - The new order was planned before the last tap and came on screen while that one waited for its answer.
/// - A light is gone, and another took the spot last tapped.
public func lightsPageAfterTap(_ stored: LightsPageState?, id: String, drawn: LightsDrawn, now: Date) -> LightsPageState? {
    guard let spot = drawn.order.firstIndex(of: id) else { return nil }
    if let hold = stored?.hold, hold.isWithin(lightsOtherLightLimit, of: now) {
        let cameTooSoon = hold.wasHeld && !drawn.isHeld
        if cameTooSoon, !hold.order.indices.contains(spot) || hold.order[spot] != id { return nil }
        if hold.spot == spot, hold.tapped != id { return nil }
    }
    return LightsPageState(page: drawn.page, onSignature: drawn.onSignature,
                           hold: LightsOrderHold(order: drawn.order, tapped: id, spot: spot, touchedAt: now, wasHeld: drawn.isHeld))
}

/// The record after a page key of `drawn`. It holds nothing by itself; an order that is held stays so for two more minutes.
public func lightsPageAfterTurn(_ stored: LightsPageState?, to page: Int, drawn: LightsDrawn, now: Date) -> LightsPageState {
    let last = stored?.hold
    let order = last.flatMap { $0.isActive(at: now) ? $0.order : nil } ?? (drawn.isHeld ? drawn.order : nil)
    let hold = order.map {
        LightsOrderHold(order: $0, tapped: last?.tapped ?? "", spot: last?.spot ?? -1, touchedAt: now, wasHeld: true)
    }
    return LightsPageState(page: page, onSignature: drawn.onSignature, hold: hold)
}

/// When a widget drawing `page` must redraw by itself, soonest first: as each waiting tap runs out (`lightsRedrawDates`),
/// and when its order is no longer held.
public func lightsDrawDates(page: LightsPageState, remaining: [String: LightPending], after now: Date) -> [Date] {
    let end = page.hold.map { $0.touchedAt.addingTimeInterval(lightsOrderHoldTime + 0.01) }
    return Set(lightsRedrawDates(remaining: remaining, after: now) + [end].compactMap { $0 }.filter { $0 > now }).sorted()
}
