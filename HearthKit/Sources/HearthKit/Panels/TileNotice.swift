import CoreGraphics
import Foundation
import os

// A notice ("Can't reach Home Assistant") and its fix key stand over a tile card's lowest rows. When they go,
// the tiles come back under a finger that may already be on its way to them, so for a moment those tiles, and
// no others, are drawn without a command (#304).

/// How long a tile that has just come back takes no tap: 1.5 s for a finger on its way, and as long again for
/// WidgetKit to put the new timeline on screen.
public let tileUncoveredHoldsFor: TimeInterval = 3

/// What stood in place of a card's lowest tiles, or of all of them.
public struct TileCover: Codable, Hashable, Sendable {
    public let notice: String?
    public let hasKey: Bool
    /// A prompt with its key ("Choose favourites") had the whole body.
    public let wholeBody: Bool

    init(notice: String?, hasKey: Bool, wholeBody: Bool = false) {
        self.notice = notice; self.hasKey = hasKey; self.wholeBody = wholeBody
    }
}

extension TilePanel {
    /// What covers this card's tiles; nil: nothing does.
    var cover: TileCover? {
        if prompt?.action != nil { return TileCover(notice: nil, hasKey: true, wholeBody: true) }
        return notice == nil && fix == nil ? nil : TileCover(notice: notice, hasKey: fix != nil)
    }
}

/// What one widget size last drew over its tiles, and what has just gone from there.
public struct TileCoverRecord: Codable, Equatable, Sendable {
    struct Gone: Codable, Equatable, Sendable {
        let cover: TileCover
        let at: Date
    }
    private(set) var drawn: TileCover?
    private(set) var gone: [Gone] = []

    init() {}

    /// Nothing is known of what was drawn before: every tile waits, never a tap on trust.
    public static func unknown(drawing panel: TilePanel, at now: Date) -> TileCoverRecord {
        TileCoverRecord().drawing(TileCover(notice: nil, hasKey: true, wholeBody: true), at: now).drawing(panel.cover, at: now)
    }

    /// The record once `cover` is drawn at `now`.
    func drawing(_ cover: TileCover?, at now: Date) -> TileCoverRecord {
        var next = self
        next.gone = gone.filter { $0.at <= now && $0.at.addingTimeInterval(tileUncoveredHoldsFor) > now }
        if let drawn, drawn != cover { next.gone.append(Gone(cover: drawn, at: now)) }
        next.drawn = cover
        return next
    }

    /// The covers whose tiles still take no tap at `date`.
    public func holding(at date: Date) -> [TileCover] {
        gone.filter { $0.at.addingTimeInterval(tileUncoveredHoldsFor) > date }.map(\.cover)
    }

    /// When a tile takes its taps again: each is a timeline entry.
    public func releaseDates(after now: Date) -> [Date] {
        Set(gone.map { $0.at.addingTimeInterval(tileUncoveredHoldsFor) }).filter { $0 > now }.sorted()
    }
}

/// Each widget size's record, in one App Group file: a timeline is made in whatever process WidgetKit starts.
public struct TileCoverStore: Sendable {
    public static let recordName = "tile-covers"
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "TileCover")
    private let storage: any CpBrainModeStorage

    public init(storage: any CpBrainModeStorage) { self.storage = storage }

    /// Records what `panel` draws in `slot` (its widget and size), and returns what its tiles must wait for.
    /// With a record that can't be read or written, every tile waits.
    public func draw(_ panel: TilePanel, slot: String, now: Date) -> TileCoverRecord {
        var drawn = TileCoverRecord.unknown(drawing: panel, at: now)
        do {
            try storage.update { data in
                let known = Self.decode(data), all = known ?? [:]
                if known != nil { drawn = (all[slot] ?? TileCoverRecord()).drawing(panel.cover, at: now) }
                return all[slot] == drawn ? nil : try JSONEncoder().encode(all.merging([slot: drawn]) { _, new in new })
            }
            return drawn
        } catch {
            Self.logger.error("tile cover not recorded: \(error.localizedDescription, privacy: .public)")
            return .unknown(drawing: panel, at: now)
        }
    }

    /// nil: there is a record, and it can't be read.
    private static func decode(_ data: Data?) -> [String: TileCoverRecord]? {
        guard let data else { return [:] }
        do { return try JSONDecoder().decode([String: TileCoverRecord].self, from: data) } catch {
            logger.error("unreadable tile covers: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}

/// The tiles of `plan` that stand where something else stood in one of `before` (each what the same card drew
/// under a cover; nil: the cover had the whole body): those it left out, and those it drew lower.
public func panelUncoveredTiles(_ plan: PanelTilePlan, before: [PanelTilePlan?]) -> Set<String> {
    func heights(_ plan: PanelTilePlan) -> [String: CGFloat] {
        let all = plan.tileRows.enumerated().flatMap { row, tiles in tiles.map { ($0.tile.id, plan.height(ofRow: row)) } }
        return Dictionary(all, uniquingKeysWith: { first, _ in first })
    }
    let now = heights(plan)
    return before.reduce(into: Set<String>()) { held, earlier in
        let then = earlier.map(heights) ?? [:]
        held.formUnion(now.filter { id, height in (then[id] ?? 0) < height - 0.01 }.keys)
    }
}
