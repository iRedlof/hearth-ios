import SwiftUI
import HearthKit

/// The fixed parts of the paged Lights widget that no other card shares (the approved mock,
/// `LightsMockSlot` / `LightsMockEdgePager` at 7d9c10e).
enum LightsMetrics {
    /// The right-edge pager's ▲ / ▼ keys: a step smaller than the header's reload ring.
    static let pagerKeySize: CGFloat = 22
    static let pagerGlyphSize: CGFloat = 9.5
    /// A key at either end of the pages: drawn, plainly not the thing to press. The whole shade, as `UsableKey` has
    /// no disabled Button to halve it.
    static let pagerEndOpacity: Double = 0.175
    /// A pager dot; smaller when there are more than `pagerRoomyDots`.
    static let pagerDotSize: CGFloat = 5
    static let pagerSmallDotSize: CGFloat = 4
    static let pagerRoomyDots = 6
    /// The current page's dot is this many dots tall.
    static let pagerCurrentDotStretch: CGFloat = 2.2
    static let pagerCurrentDotOpacity: Double = 0.95
    static let pagerDotOpacity: Double = 0.26
    /// The least room above and below the dots.
    static let pagerDotsMinimumGap: CGFloat = 4
    /// The header: between the title, its count and the stamp; between "Lights" and its chevron.
    static let headerSpacing: CGFloat = 6
    static let titleChevronGap: CGFloat = 3
    static let titleChevronSize: CGFloat = 10
    static let titleChevronOpacity: Double = 0.5
    static let countSpacing: CGFloat = 4
    static let pillHorizontalPadding: CGFloat = 6
    static let pillVerticalPadding: CGFloat = 2
    /// The least room between the count and the stamp.
    static let headerMinimumGap: CGFloat = 4
    /// An unavailable tile's name.
    static let unavailableNameOpacity: Double = 0.6
    /// A tile waiting for Home Assistant to confirm a tap: its content dimmed (ruling R5).
    static let pendingContentOpacity: Double = 0.55
    /// The lit pill: the old rail's warm state colour, in every Card style.
    static let litFill = BeaconTone.yellow.fillARGB
    static let litInk = BeaconTone.yellow.inkARGB
}

/// The room one Lights page is drawn in. Every part is a fixed size, grown on large by
/// `PanelSize.growth` (type, glyphs, gaps and keys alike, never stretched); the grid's height is
/// what the header (and a notice) leave, split evenly between the page's rows.
struct LightsSlot {
    let size: PanelSize

    var growth: CGFloat { size.growth }
    var horizontalPadding: CGFloat { PanelMetrics.bodyHorizontalPadding * growth }
    var topPadding: CGFloat { PanelMetrics.bodyTopPadding * growth }
    var bottomPadding: CGFloat { PanelMetrics.bodyBottomPadding * growth }
    /// The header is as tall as its reload ring.
    var headerHeight: CGFloat { PanelMetrics.reloadButtonSize * growth }
    var sectionGap: CGFloat { PanelMetrics.sectionGap * growth }
    var gap: CGFloat { PanelMetrics.gridSpacing * growth }
    var pagerKey: CGFloat { LightsMetrics.pagerKeySize * growth }

    /// Large is 2 × 5, medium 3 × 2 (`lightsPageSize`).
    var columns: Int { size == .large ? 2 : 3 }
    var rows: Int { lightsPageSize(size) / columns }

    var tileVerticalPadding: CGFloat { PanelMetrics.tileVerticalPadding * growth }
    var tileHorizontalPadding: CGFloat { PanelMetrics.tileHorizontalPadding * growth }
    var tileDisk: CGFloat { PanelMetrics.tileDiskSize * growth }
    var tileLineGap: CGFloat { PanelMetrics.tileLineGap * growth }

    func tileWidth(gridWidth: CGFloat) -> CGFloat {
        (gridWidth - CGFloat(columns - 1) * gap) / CGFloat(columns)
    }

    func tileHeight(gridHeight: CGFloat) -> CGFloat {
        (gridHeight - CGFloat(rows - 1) * gap) / CGFloat(rows)
    }

    /// The width a tile's name is fitted to.
    func nameWidth(tileWidth: CGFloat) -> CGFloat { tileWidth - 2 * tileHorizontalPadding }

    /// The width beside the glyph a tile's state line is fitted to.
    func readingWidth(tileWidth: CGFloat) -> CGFloat {
        nameWidth(tileWidth: tileWidth) - tileDisk - PanelMetrics.tileGlyphGap * growth
    }

    /// A tile's block: the glyph row (disk and state), then the name's lines.
    func tileContentHeight(lines: Int, lineHeight: CGFloat) -> CGFloat {
        tileDisk + tileLineGap + CGFloat(lines) * lineHeight
    }

    /// Two lines of name when the tile is tall enough, else one (then "…").
    func tileNameLines(tileHeight: CGFloat, lineHeight: CGFloat) -> Int {
        let two = PanelMetrics.tileNameLines
        return tileContentHeight(lines: two, lineHeight: lineHeight) + 2 * tileVerticalPadding <= tileHeight + 0.5 ? two : 1
    }
}
