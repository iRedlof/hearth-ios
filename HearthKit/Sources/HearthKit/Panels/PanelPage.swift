import Foundation

/// How much a medium two-panel body holds.
public enum PanelLimits {
    public static let tileColumns = 2
    public static let tileRows = 2
    /// Lights, Quick actions, Favourites: a 2×2 grid.
    public static let maxTiles = tileColumns * tileRows
    /// Activity, Batteries: as many rows as the body holds, up to five.
    public static let maxRows = 5
}

/// The items a body shows and how many it leaves out.
public struct PanelPage<Item: Sendable>: Sendable {
    public let shown: [Item]
    public let hiddenCount: Int

    /// "+2 more", or nil when everything is shown.
    public var moreLabel: String? { hiddenCount > 0 ? "+\(hiddenCount) more" : nil }
}

/// The first `limit` items, and the count of the rest.
public func panelPage<Item: Sendable>(_ items: [Item], limit: Int) -> PanelPage<Item> {
    let shown = Array(items.prefix(max(0, limit)))
    return PanelPage(shown: shown, hiddenCount: items.count - shown.count)
}

/// A read-only list's page: like `panelPage`, but one item left over is shown in place of a
/// "+1 more" line, which would take the same room. "+N more" is only for two or more.
public func panelRowPage<Item: Sendable>(_ items: [Item], limit: Int) -> PanelPage<Item> {
    items.count == limit + 1 ? panelPage(items, limit: items.count) : panelPage(items, limit: limit)
}

/// Whether a list draws its "+N more" line (Android's rule): only under two rows or more. Under a
/// single row (or none) the line is not drawn alone; the hidden count goes to VoiceOver only.
public func panelDrawsMore<Item: Sendable>(_ page: PanelPage<Item>) -> Bool {
    page.moreLabel != nil && page.shown.count > 1
}
