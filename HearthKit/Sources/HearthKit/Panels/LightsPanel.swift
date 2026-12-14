import Foundation

private enum LightsPanelCopy {
    static let onIcon = "lightbulb.fill"
    /// Filled in every state (approved rail-glyph rule): only the tone says the lights are off.
    static let offIcon = "lightbulb.fill"
    static let noun = "light"
    static let none = "No lights"
    static let empty = "No lights found"
}

/// The Lights widget: "3 on" over "of 3 lights" on the rail, up to four toggling tiles in the body.
public func lightsPanel(_ snap: LightsSnapshot) -> TilePanel {
    let unreachable = snap.state == .failed
    // Lit (and unavailable) lights first, then the always-shown pins, then the rest. The summary's
    // three lists never overlap.
    let tiles = panelNamedTiles((snap.summary.on + snap.summary.pinned + snap.summary.off).map { lightTile($0, unreachable: unreachable) })
    let prompt = panelPrompt(state: snap.state, error: snap.error, hasItems: !tiles.isEmpty,
                             choice: LightsPanelCopy.empty, empty: LightsPanelCopy.empty)
    let failed = snap.state == .failed
    let lastOn = snap.summary.on.filter { $0.available && $0.on }.count
    return TilePanel(rail: lightsRail(snap.state, tiles: tiles, lastOn: lastOn), prompt: prompt,
                     notice: panelFailureNotice(error: snap.error, prompt: prompt, checkedAt: snap.checkedAt, failed: failed),
                     tiles: tiles, checked: panelHeaderChecked(snap.checkedAt, failed: failed))
}

/// A light is live only when it reported and Home Assistant answered; otherwise it is last known:
/// dimmed, "Unavailable", and not tappable (`lightsTile`).
private func lightTile(_ light: LightView, unreachable: Bool) -> PanelTile {
    lightsTile(Light(id: light.id, name: light.name, on: light.on, percent: light.percent, since: nil,
                     rgb: light.rgb, available: light.available), unreachable: unreachable, pending: nil)
}

private func lightsRail(_ state: TileSnapshotState, tiles: [PanelTile], lastOn: Int) -> PanelRail {
    let counts = PanelTileCounts(tiles)
    let ofDetail = "of \(PanelCopy.counted(counts.total, LightsPanelCopy.noun))"
    switch state {
    case .setup:
        return panelConnectRail(icon: LightsPanelCopy.onIcon)
    case .loading:
        return panelCheckingRail(icon: LightsPanelCopy.offIcon)
    case .failed:
        // The last answer stays while it is known ("3 on"); a neutral rail says it is not live.
        if lastOn > 0 {
            return PanelRail(icon: LightsPanelCopy.onIcon, word: "\(lastOn) on", detail: ofDetail, tone: PanelTone.neutral)
        }
        return panelNotReportingRail(icon: LightsPanelCopy.offIcon, count: counts.total, ofDetail: ofDetail)
    case .ready, .empty, .choose:
        guard counts.total > 0 else {
            return PanelRail(icon: LightsPanelCopy.offIcon, word: LightsPanelCopy.none, detail: "", tone: PanelTone.neutral)
        }
        return panelOnOffRail(counts, onIcon: LightsPanelCopy.onIcon, offIcon: LightsPanelCopy.offIcon, ofDetail: ofDetail)
    }
}
