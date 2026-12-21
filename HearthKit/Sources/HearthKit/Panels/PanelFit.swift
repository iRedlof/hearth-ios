import CoreGraphics

/// What gives way, and in which order, when a two-panel widget is short of room (a small iPhone,
/// Larger text, long names). The views offer these to `ViewThatFits` first to last and SwiftUI
/// takes the first that fits the widget's height, so nothing overflows its box.

/// A tile grid (Lights, Quick actions, Favourites).
public struct PanelTileFit: Sendable, Equatable, Hashable {
    /// Grid rows shown; each holds `PanelLimits.tileColumns` tiles.
    public let rows: Int
    /// The pictured tile: glyph above the name (Lights, Favourites), names on two lines (Quick
    /// actions). When false the tile is one line shorter.
    public let roomy: Bool

    public var tileLimit: Int { rows * PanelLimits.tileColumns }

    /// All four tiles as pictured, then all four in the shorter form, then one row of two.
    public static let choices: [PanelTileFit] = [
        PanelTileFit(rows: PanelLimits.tileRows, roomy: true),
        PanelTileFit(rows: PanelLimits.tileRows, roomy: false),
        PanelTileFit(rows: 1, roomy: true),
        PanelTileFit(rows: 1, roomy: false),
    ]
}

/// A row list (Activity, Batteries): three rows, then two, then one.
public enum PanelRowFit {
    public static let choices: [Int] = Array((1...PanelLimits.maxRows).reversed())
}

/// A rail: the glyph and the answer shrink before any line of detail is given up.
public struct PanelRailFit: Sendable, Equatable, Hashable {
    public let iconSize: CGFloat
    /// The answer's size when it fits one line ("3 on").
    public let wordSize: CGFloat
    /// The answer's size when it may wrap ("3 not reporting").
    public let longWordSize: CGFloat
    /// Lines of detail kept; 0: none.
    public let detailLines: Int

    public static let choices: [PanelRailFit] = [
        PanelRailFit(iconSize: 34, wordSize: 25, longWordSize: 20, detailLines: 3),
        PanelRailFit(iconSize: 34, wordSize: 21, longWordSize: 17, detailLines: 3),
        PanelRailFit(iconSize: 26, wordSize: 21, longWordSize: 17, detailLines: 3),
        PanelRailFit(iconSize: 22, wordSize: 18, longWordSize: 15, detailLines: 3),
        PanelRailFit(iconSize: 20, wordSize: 16, longWordSize: 14, detailLines: 3),
        PanelRailFit(iconSize: 20, wordSize: 16, longWordSize: 14, detailLines: 2),
        PanelRailFit(iconSize: 20, wordSize: 16, longWordSize: 14, detailLines: 1),
        PanelRailFit(iconSize: 20, wordSize: 16, longWordSize: 14, detailLines: 0),
    ]
}

/// `items` in rows of `columns`, in order; the last row may be short.
public func panelRows<Item>(_ items: [Item], columns: Int) -> [[Item]] {
    guard columns > 0 else { return [] }
    return stride(from: 0, to: items.count, by: columns).map { Array(items[$0..<min($0 + columns, items.count)]) }
}

/// F-106b: what a tile panel draws when a partial read's footer (its notice above its fix key)
/// shares the body: the tile grid, if any rows fit, and the notice's step (the view's forms: 0 the
/// full notice, then its short form at smaller type), or none (the key alone).
public struct PanelTileFooterFit: Sendable, Equatable {
    /// The grid drawn; nil: no tile rows.
    public let tiles: PanelTileFit?
    /// The notice step drawn; nil: no notice (only when nothing else lets the key fit).
    public let notice: Int?

    public init(tiles: PanelTileFit?, notice: Int?) { self.tiles = tiles; self.notice = notice }
}

/// The first layout that fits `available`, in the order things give way (F-106b): the notice
/// shortens, step by step, with the fullest grid; then the rows drop, the notice at its smallest;
/// then the notice above the key alone; last the key alone, which is never cut. `footerHeight`
/// measures a step as drawn, nil when that step can't be drawn (the short form needing two lines).
/// Measured by the view, never tried in `ViewThatFits` (F-100/F-111b).
public func panelTileFooterFit(available: CGFloat, fits: [PanelTileFit], gap: CGFloat, noticeSteps: Int,
                               gridHeight: (PanelTileFit) -> CGFloat,
                               footerHeight: (_ notice: Int?) -> CGFloat?) -> PanelTileFooterFit {
    let steps = Array(0..<max(noticeSteps, 0))
    let drawable = steps.filter { footerHeight($0) != nil }
    let smallest = drawable.last
    var candidates: [PanelTileFooterFit] = []
    let firstSteps: [Int?] = drawable.isEmpty ? [nil] : drawable
    if let first = fits.first { candidates += firstSteps.map { PanelTileFooterFit(tiles: first, notice: $0) } }
    candidates += fits.dropFirst().map { PanelTileFooterFit(tiles: $0, notice: smallest) }
    candidates.append(PanelTileFooterFit(tiles: nil, notice: smallest))
    for candidate in candidates {
        guard let footer = footerHeight(candidate.notice) else { continue }
        let grid = candidate.tiles.map { gridHeight($0) + gap } ?? 0
        if grid + footer <= available { return candidate }
    }
    return PanelTileFooterFit(tiles: nil, notice: nil)
}

/// The grid with no footer: the first that fits `available`, else the barest.
public func panelTileFit(available: CGFloat, fits: [PanelTileFit], gridHeight: (PanelTileFit) -> CGFloat) -> PanelTileFit {
    fits.first { gridHeight($0) <= available } ?? fits.last ?? PanelTileFit(rows: 1, roomy: false)
}

/// A notice's short form (F-106b): its first words, before the colon or the dot ("Not found",
/// "Signed out"); a notice with neither is already short.
public func panelShortNotice(_ message: String) -> String {
    let cut = [message.range(of: ":"), message.range(of: " · ")].compactMap { $0?.lowerBound }.min()
    return cut.map { String(message[..<$0]).trimmingCharacters(in: .whitespaces) } ?? message
}
