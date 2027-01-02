import CoreGraphics
import Foundation

/// The whole widget worked out in points: what it says, how large, and where words break.
public struct LightsRoomPlan: Equatable, Sendable {
    public let panel: LightsRoomPanel
    public let header: LightsRoomHeaderFit
    /// Nil when something stands in for the tiles, or not even one tile fits.
    public let body: LightsRoomBody?
}

/// Plans one drawing in `size`, the card without its padding. `reserved` is the height the view needs besides the header
/// and the tiles. `hidesStamp`: Card style's small print is off. The header is measured on its own: its words stop growing
/// sooner.
public func lightsRoomPlan(_ input: LightsRoomInput, size: CGSize, reserved: CGFloat, metrics: LightsRoomMetrics,
                           measure: any LightsTextMeasure, headerMeasure: any LightsTextMeasure, hidesStamp: Bool = false,
                           now: Date) -> LightsRoomPlan {
    let content = LightsRoomContent(input, now: now)
    let tiles = LightsMeasured(measure), headers = LightsMeasured(headerMeasure)
    func plan(_ panel: LightsRoomPanel, _ body: LightsRoomBody?) -> LightsRoomPlan {
        let header = LightsRoomHeaderFitter(panel: panel, width: size.width, metrics: metrics, measured: headers, hidesStamp: hidesStamp).fit()
        return LightsRoomPlan(panel: panel, header: header, body: body)
    }
    let bare = content.panel(perPage: max(content.cells.count, 1))
    guard bare.prompt == nil else { return plan(bare, nil) }
    let area = CGSize(width: size.width, height: size.height - reserved - metrics.headerHeight)
    // The smallest widget (292 × 141) at large text: the pager's dots give way before the tiles do.
    for pagerHeight in [metrics.pagerHeight, metrics.barePagerHeight] {
        let grid = LightsGridFit(content: content, area: area, metrics: metrics, measured: tiles, pagerHeight: pagerHeight)
        guard let choice = grid.choice() else { continue }
        let panel = content.panel(perPage: choice.perPage)
        return plan(panel, grid.body(choice, panel))
    }
    return plan(bare, nil)
}
