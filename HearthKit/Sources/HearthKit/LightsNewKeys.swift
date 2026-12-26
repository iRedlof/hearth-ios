import Foundation

// QA-535: a tap on "Turning off…" that landed just as the light answered hit the new key, and the light went on again.

/// The waiting tiles one Lights widget size shows, and when the opposite key took the place of one. That key sends nothing for
/// `widgetDoubleTapWindow` (`lightsPageAfterTap`). It counts from the first drawing that shows it, and only where the wait was
/// drawn: a light that answers its tap at once is never held, nor is one that was refused or never answered, whose key asks for
/// the same again.
public struct LightsNewKeys: Codable, Equatable, Sendable {
    /// Each light drawn waiting, and whether it was asked to go on.
    public let waits: [String: Bool]
    /// When each light's opposite key was first drawn; those over a second old go with the next drawing.
    public let since: [String: Date]

    /// After `panel` is drawn at `now`, with the taps still `pending`; nil: nothing to keep.
    static func after(_ last: LightsNewKeys?, drawing panel: LightsPagedPanel, pending: [String: LightPending],
                      now: Date) -> LightsNewKeys? {
        let waiting = panel.tiles.compactMap { tile in
            panel.pending.contains(tile.id) ? pending[tile.id].map { (tile.id, $0.turnOn) } : nil
        }
        let waits = Dictionary(waiting, uniquingKeysWith: { first, _ in first })
        let changed = panel.tiles.filter { tile in
            tile.live && waits[tile.id] == nil && last?.waits[tile.id].map { $0 != tile.turnOn } == true
        }
        let kept = (last?.since ?? [:]).filter { waits[$0.key] == nil && widgetKeyIsNew(since: $0.value, tapped: now) }
        let since = kept.merging(changed.map { ($0.id, now) }) { _, new in new }
        return waits.isEmpty && since.isEmpty ? nil : LightsNewKeys(waits: waits, since: since)
    }

    /// Whether a key here was first drawn after `last` was stored.
    public func hasNewer(than last: LightsNewKeys?) -> Bool { since.contains { last?.since[$0.key] != $0.value } }
}
