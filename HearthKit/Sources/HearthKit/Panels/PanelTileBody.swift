import CoreGraphics

/// What a tile panel's body draws in the height it has (F-106b, QA-154, F-108e): its tiles, and with a
/// partial read, the notice's step beside them.
public struct PanelTileBody: Sendable, Equatable {
    public let plan: PanelTilePlan
    /// The notice step drawn (`PanelNoticeStep.all`); nil: no notice.
    public let notice: Int?
    /// Nothing else fits: "Open Hearth" is the card's one key, never a blank body.
    public let opensHearth: Bool

    public init(plan: PanelTilePlan, notice: Int?, opensHearth: Bool) {
        self.plan = plan; self.notice = notice; self.opensHearth = opensHearth
    }
}

/// The body that shows the most tiles beside a notice and its key, which stand at the bottom: the notice
/// shortens, step by step, only when that shows more of them; with no room for any tile, the notice at its
/// smallest above the key; last the key alone, which is never cut. `footerHeight` measures the notice at a step
/// (with the fix key, when `hasKey`) as drawn, nil when that step can't be drawn; `gap` is between it and the
/// tiles. `plan` is given the height they take from the bottom: the tiles above keep their places whether a
/// notice shows or not, so a tap never lands on another tile. Measured by the view, never tried in
/// `ViewThatFits` (F-100/F-111b).
public func panelTileBody(available: CGFloat, gap: CGFloat, noticeSteps: Int, hasKey: Bool,
                          footerHeight: (_ notice: Int?) -> CGFloat?,
                          plan: (_ taken: CGFloat) -> PanelTilePlan) -> PanelTileBody {
    let drawable = (0..<max(noticeSteps, 0)).filter { footerHeight($0) != nil }
    let steps: [Int?] = drawable.isEmpty ? [nil] : drawable
    var best: PanelTileBody?
    for step in steps {
        let footer = footerHeight(step) ?? 0
        let tiles = plan(footer > 0 ? footer + gap : 0)
        guard !tiles.tiles.isEmpty, tiles.worth > best?.plan.worth ?? 0 else { continue }
        best = PanelTileBody(plan: tiles, notice: step, opensHearth: false)
    }
    if let best { return best }
    let smallest = drawable.last { (footerHeight($0) ?? .infinity) <= available }
    return PanelTileBody(plan: plan(available), notice: smallest, opensHearth: smallest == nil && !hasKey)
}

/// The filled and the outline form of a tile's glyph, for a tile that says on or off without words
/// (F-108e): never by colour alone. A glyph with no such pair takes it inside a circle; `exists` is
/// whether the system has a symbol.
public func panelOnOffGlyph(_ icon: String, on: Bool, exists: (String) -> Bool) -> String {
    let base = icon.hasSuffix(".fill") ? String(icon.dropLast(".fill".count)) : icon
    for outline in [base, base + ".circle"] where exists(outline) && exists(outline + ".fill") {
        return on ? outline + ".fill" : outline
    }
    return on ? "circle.fill" : "circle"
}

/// The header's title with how many there are ("Favourites · 4"), while "+N more" has no line of its own.
public func panelCountedTitle(_ title: String, total: Int, plan: PanelTilePlan) -> String? {
    plan.spokenMoreLabel == nil || plan.tiles.isEmpty ? nil : panelCountedTitle(title, total: total)
}

/// The title with the count, whether or not the plan needs it.
public func panelCountedTitle(_ title: String, total: Int) -> String { "\(title) · \(total)" }
