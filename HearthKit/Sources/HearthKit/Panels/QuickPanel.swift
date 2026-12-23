import Foundation

private enum QuickPanelCopy {
    static let icon = "bolt.fill"
    static let keyIcon = "play.fill"
    static let noun = "action"
    static let cantRun = "Can't run"
    /// Never "Tap to run": the chips run, the rail is no control (QA-95).
    static let tapToRun = "Ready to run"
    static let none = "No actions"
    static let chooseDetail = "Choose scripts"
    static let chooseKey = "Choose scripts"
    static let choose = "Choose your scripts"
    static let empty = "No scripts found"
}

/// The Quick actions widget: "4 actions" on the rail, up to four script chips in the body.
public func quickPanel(_ snap: QuickSnapshot) -> TilePanel {
    let unreachable = snap.state == .failed
    let tiles = panelNamedTiles(snap.keys.map { key in
        quickTile(key, unreachable: unreachable)
            .with(tileRunLook(snap.runs[key.id], on: nil, now: snap.drawnAt, readAt: snap.runsReadAt))
            .keeping(tileRunKept(snap.runs[key.id], on: nil, now: snap.drawnAt, readAt: snap.runsReadAt))
    })
    let prompt = panelPrompt(state: snap.state, error: snap.error, hasItems: !tiles.isEmpty,
                             choice: QuickPanelCopy.choose, empty: QuickPanelCopy.empty,
                             chooseKey: QuickPanelCopy.chooseKey)
    let failed = snap.state == .failed
    return TilePanel(rail: quickRail(snap.state, tiles: tiles), prompt: prompt,
                     notice: panelFailureNotice(error: snap.error, prompt: prompt, checkedAt: snap.checkedAt, failed: failed),
                     tiles: tiles, checked: panelHeaderChecked(snap.checkedAt, failed: failed),
                     fix: panelFix(error: snap.error, prompt: prompt), history: snap.history, drawnAt: snap.drawnAt)
}

/// An action can run only when its script reported and Home Assistant answered; otherwise the chip
/// keeps its name, says "Unavailable", and is not tappable.
private func quickTile(_ key: QuickKey, unreachable: Bool) -> PanelTile {
    let runnable = key.available && !unreachable
    return PanelTile(id: key.id, name: key.name, reading: runnable ? key.lastRun : PanelCopy.unavailable,
                     icon: quickActionIcon(key.name), lit: runnable, live: runnable, turnOn: true)
}

/// The glyph for an action, from what its name says it does (Android `QuickWidget.iconFor`).
public func quickActionIcon(_ name: String) -> String {
    let words = name.lowercased()
    if words.contains("everything") || words.contains("power") { return "power" }
    if words.contains("light") || words.contains("lamp") { return "lightbulb.fill" }
    if words.contains("fan") { return "fan.fill" }
    if words.contains("media") || words.contains("tv") || words.contains("music") { return "tv.fill" }
    if words.contains("vacuum") || words.contains("clean") { return "sparkles" }
    if words.contains("hvac") || words.contains("heat") || words.contains("cool") { return "thermometer.medium" }
    return QuickPanelCopy.keyIcon
}

private func quickRail(_ state: TileSnapshotState, tiles: [PanelTile]) -> PanelRail {
    let icon = QuickPanelCopy.icon
    switch state {
    case .setup:
        return panelConnectRail(icon: icon)
    case .loading:
        return panelCheckingRail(icon: icon)
    case .failed:
        // Every action is unknown: the tiles' own word, over how many there are.
        return panelNotReportingRail(icon: icon, count: tiles.count,
                                     ofDetail: "of \(PanelCopy.counted(tiles.count, QuickPanelCopy.noun))")
    case .choose, .ready, .empty:
        guard !tiles.isEmpty else {
            return PanelRail(icon: icon, word: QuickPanelCopy.none,
                             detail: state == .choose ? QuickPanelCopy.chooseDetail : "", tone: PanelTone.neutral)
        }
        guard tiles.contains(where: \.live) else {
            return PanelRail(icon: icon, word: QuickPanelCopy.cantRun,
                             detail: "\(tiles.count) \(PanelCopy.unavailable.lowercased())", tone: PanelTone.neutral)
        }
        return PanelRail(icon: icon, word: PanelCopy.counted(tiles.count, QuickPanelCopy.noun),
                         detail: QuickPanelCopy.tapToRun, tone: PanelTone.settled)
    }
}
