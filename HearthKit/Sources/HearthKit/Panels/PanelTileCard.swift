import CoreGraphics
import Foundation

/// The body of a Favourites or Quick actions card under its header, planned in one place (#304): where each tile
/// stands, what covers it, which tiles take no tap yet, and what a covered tile has to say.
public struct PanelTileCard {
    let panel: TilePanel
    let size: PanelSize
    let body: CGSize
    let geometry: PanelTileGeometry
    let measure: PanelTileMeasure
    let readingScales: [CGFloat]
    /// Between the tiles and what stands under them.
    let sectionGap: CGFloat
    /// The header can draw how many tiles there are.
    let countShown: Bool
    /// The height of `notice` at a step (`PanelNoticeStep.all`), with the fix key under it; nil: it can't be drawn.
    let footerHeight: (_ notice: String?, _ step: Int?, _ hasKey: Bool) -> CGFloat?
    let hyphens: (String, String) -> [String.Index]

    public init(panel: TilePanel, size: PanelSize, body: CGSize, geometry: PanelTileGeometry, measure: PanelTileMeasure,
                readingScales: [CGFloat], sectionGap: CGFloat, countShown: Bool,
                footerHeight: @escaping (String?, Int?, Bool) -> CGFloat?,
                hyphens: @escaping (String, String) -> [String.Index] = { panelSystemHyphens($0, name: $1) }) {
        self.panel = panel; self.size = size; self.body = body; self.geometry = geometry; self.measure = measure
        self.readingScales = readingScales; self.sectionGap = sectionGap; self.countShown = countShown
        self.footerHeight = footerHeight; self.hyphens = hyphens
    }

    public struct Drawing {
        public let body: PanelTileBody
        /// The tiles that moved or came back just now: drawn, but taking no tap yet.
        public let waiting: Set<String>
        /// What VoiceOver says with the notice: the tiles it covers that have something to say about their last tap.
        public let coveredMessages: [String]
    }

    /// The tiles, the notice and the key as drawn now.
    public func drawing() -> Drawing {
        let now = body(TileCardDrawn(panel), tiles: panel.tiles)
        let frames = now.plan.frames(geometry.gap, width: body.width)
        let past = Past(card: self, history: panel.history ?? TileCardHistory(), now: frames)
        let waiting = past.moved(frames, at: panel.drawnAt)
        guard panel.tiles.contains(where: { $0.kept != nil || $0.showsTap }) else {
            return Drawing(body: now, waiting: waiting, coveredMessages: [])
        }
        let shown = Set(now.plan.tiles.map(\.tile.id))
        // A message that was covered has the rest of its time once its tile is back.
        let tiles = panel.tiles.map { tile -> PanelTile in
            guard let kept = tile.kept, shown.contains(tile.id), past.stillHas(kept, id: tile.id, at: panel.drawnAt) else { return tile }
            return tile.with(kept.look)
        }
        let covered = panel.tiles.compactMap { tile -> String? in
            guard !shown.contains(tile.id), past.coversNow(tile.id) else { return nil }
            let left = tile.kept.map { past.stillHas($0, id: tile.id, at: panel.drawnAt) } ?? false
            let says = left ? tile.kept.map { tile.with($0.look) } ?? tile : tile
            return says.showsTap ? says.accessibilityLabel : nil
        }
        return Drawing(body: tiles == panel.tiles ? now : body(TileCardDrawn(panel), tiles: tiles), waiting: waiting, coveredMessages: covered)
    }

    /// The body with what `drawn` had over its tiles.
    fileprivate func body(_ drawn: TileCardDrawn, tiles: [PanelTile]) -> PanelTileBody {
        panelTileBody(available: body.height, gap: sectionGap, noticeSteps: drawn.notice == nil ? 0 : PanelNoticeStep.all.count,
                      hasKey: drawn.hasKey, footerHeight: { footerHeight(drawn.notice, $0, drawn.hasKey) }) {
            panelTilePlan(tiles, grids: size.tileGrids, size: body, geometry: geometry, measure: measure, readingScales: readingScales,
                          keepsRows: size == .large, countShown: countShown, notice: $0, hyphens: hyphens)
        }
    }
}

extension PanelTilePlan {
    /// Each drawn tile's frame in the body, as the rows are stacked.
    func frames(_ gap: CGFloat, width: CGFloat) -> [String: CGRect] {
        let all = tileRows.enumerated().flatMap { row, tiles in
            tiles.enumerated().map { column, drawn in
                (drawn.tile.id, CGRect(x: CGFloat(column) * (columnWidth + gap), y: CGFloat(row) * (rowHeight + gap),
                                       width: drawn.fullWidth ? width : columnWidth, height: height(ofRow: row)))
            }
        }
        return Dictionary(all, uniquingKeysWith: { first, _ in first })
    }
}

/// What the card drew before, planned again when it is asked for, each step once.
private final class Past {
    let card: PanelTileCard
    let history: TileCardHistory
    private var planned: [Int: [String: CGRect]] = [:]

    /// `now`: the last step's tiles, just planned.
    init(card: PanelTileCard, history: TileCardHistory, now: [String: CGRect]) {
        self.card = card; self.history = history
        if let last = history.steps.indices.last { planned[last] = history.steps[last].drawn.wholeBody ? [:] : now }
    }

    private func frames(_ index: Int) -> [String: CGRect] {
        if let known = planned[index] { return known }
        let drawn = history.steps[index].drawn
        let frames = drawn.wholeBody ? [:] : card.body(drawn, tiles: drawn.tiles).plan.frames(card.geometry.gap, width: card.body.width)
        planned[index] = frames
        return frames
    }

    /// The tiles of `now` that reach past their own place in anything drawn a moment before `date`.
    func moved(_ now: [String: CGRect], at date: Date) -> Set<String> {
        history.aimedAt(date).reduce(into: Set<String>()) { moved, index in
            let then = frames(index)
            moved.formUnion(now.filter { id, frame in then[id].map { !$0.holds(frame) } ?? true }.keys)
        }
    }

    private func covers(_ index: Int, _ id: String) -> Bool {
        let drawn = history.steps[index].drawn
        return drawn.cover != nil && drawn.names.contains { $0.id == id } && frames(index)[id] == nil
    }

    /// Whether what stands over the card now covers tile `id`.
    func coversNow(_ id: String) -> Bool { history.steps.indices.last.map { covers($0, id) } ?? false }

    /// Whether `kept` still has time on screen at `date`: its time stands still whenever its tile is covered.
    func stillHas(_ kept: PanelKeptMessage, id: String, at date: Date) -> Bool {
        // One whose time is over even if every cover had reached its tile needs no planning.
        guard tileMessageLeft(kept.ended, at: date, covered: history.time(from: kept.ended, to: date) { _ in true }) != nil else { return false }
        return tileMessageLeft(kept.ended, at: date, covered: history.time(from: kept.ended, to: date) { covers($0, id) }) != nil
    }
}

private extension CGRect {
    /// Edge by edge, with room for rounding.
    func holds(_ inner: CGRect) -> Bool {
        inner.minX >= minX - 0.01 && inner.minY >= minY - 0.01 && inner.maxX <= maxX + 0.01 && inner.maxY <= maxY + 0.01
    }
}
