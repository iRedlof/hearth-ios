import Foundation

private enum BatteryPanelCopy {
    /// A device's battery cell, not a car battery.
    static let setupIcon = "battery.100"
    static let goodIcon = "battery.100"
    static let lowIcon = "battery.25"
    static let none = "No batteries"
    static let noReading = "No reading"
    static let choose = "Choose batteries"
    static let empty = "No batteries found"
}

/// How a battery's reading is coloured in its row.
public enum BatteryReadingTone: Sendable, Equatable {
    case normal, low, empty, unavailable
}

/// One battery in the body: its name and its level.
public struct BatteryPanelRow: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let reading: String
    public let tone: BatteryReadingTone
    /// A low battery's name is drawn heavier.
    public let emphasised: Bool
    /// What tells it apart from another row showing the same name ("Fixture battery 1"), drawn
    /// before the name; nil while its name is the only one (`tileTieBreakers`).
    public let tieBreaker: String?
}

/// Everything the Batteries widget draws.
public struct BatteryPanel: Sendable, Equatable {
    public let rail: PanelRail
    public let prompt: PanelPrompt?
    public let notice: String?
    /// Every battery, lowest first; the view pages them (`panelPage`).
    public let rows: [BatteryPanelRow]
    public let checked: String?
}

/// The Batteries widget: "All good" (green) or "2 low" (amber) on the rail, the lowest batteries
/// in the body. Unreachable keeps the last-known answer on a neutral rail.
public func batteryPanel(_ snap: BatterySnapshot) -> BatteryPanel {
    let rows = batteryNamedRows(snap.summary.rows)
    let prompt = panelPrompt(state: snap.state, error: snap.error, hasItems: !rows.isEmpty,
                             choice: BatteryPanelCopy.choose, empty: BatteryPanelCopy.empty)
    let failed = snap.state == .failed
    return BatteryPanel(rail: batteryRail(snap), prompt: prompt,
                        notice: panelFailureNotice(error: snap.error, prompt: prompt, checkedAt: snap.checkedAt, failed: failed),
                        rows: rows, checked: panelHeaderChecked(snap.checkedAt, failed: failed))
}

/// The rows as the widget shows them (TIS40): never a raw entity id for a name, and a tie-breaker on
/// each row whose name another row also shows.
private func batteryNamedRows(_ rows: [BatteryRow]) -> [BatteryPanelRow] {
    let names = rows.map { tileDisplayName(id: $0.id, name: $0.name) }
    let ties = tileTieBreakers(zip(rows, names).map { TileNameItem(id: $0.id, name: $1) })
    return rows.indices.map { batteryPanelRow(rows[$0], name: names[$0], tieBreaker: ties[$0]) }
}

/// The rows one page shows, each keeping its tie-breaker only while a same-named row is beside it.
public func batteryShownRows(_ shown: [BatteryPanelRow]) -> [BatteryPanelRow] {
    let ties = tileShownTieBreakers(names: shown.map(\.name), ties: shown.map(\.tieBreaker))
    return zip(shown, ties).map {
        BatteryPanelRow(id: $0.id, name: $0.name, reading: $0.reading, tone: $0.tone, emphasised: $0.emphasised,
                        tieBreaker: $1)
    }
}

private func batteryPanelRow(_ row: BatteryRow, name: String, tieBreaker: String?) -> BatteryPanelRow {
    let tone: BatteryReadingTone = !row.available ? .unavailable : row.empty ? .empty : row.low ? .low : .normal
    return BatteryPanelRow(id: row.id, name: name, reading: row.readingLabel, tone: tone, emphasised: row.low,
                           tieBreaker: tieBreaker)
}

private func batteryRail(_ snap: BatterySnapshot) -> PanelRail {
    let rows = snap.summary.rows
    let anyLow = rows.contains(where: \.low)
    let icon = anyLow ? BatteryPanelCopy.lowIcon : BatteryPanelCopy.goodIcon
    switch snap.state {
    case .setup:
        return panelConnectRail(icon: BatteryPanelCopy.setupIcon)
    case .loading:
        return panelCheckingRail(icon: BatteryPanelCopy.goodIcon)
    case .failed:
        guard !rows.isEmpty else {
            return PanelRail(icon: BatteryPanelCopy.lowIcon, word: BatteryPanelCopy.noReading,
                             detail: PanelCopy.homeUnreachable, tone: PanelTone.neutral)
        }
        return PanelRail(icon: icon, word: snap.summary.headline, detail: batteryRailDetail(snap.summary),
                         tone: PanelTone.neutral)
    case .ready, .empty, .choose:
        guard !rows.isEmpty else {
            return PanelRail(icon: BatteryPanelCopy.goodIcon, word: BatteryPanelCopy.none, detail: "",
                             tone: PanelTone.neutral)
        }
        return PanelRail(icon: icon, word: snap.summary.headline, detail: batteryRailDetail(snap.summary),
                         tone: batteryRailTone(snap.summary.tone))
    }
}

/// How many are tracked, and how many of those can't be read: "of 4 tracked · 1 unavailable".
/// No names: the list under it is sorted lowest first and already says which.
func batteryRailDetail(_ summary: BatterySummary) -> String {
    let unavailable = summary.rows.filter { !$0.available }.count
    let tracked = "of \(summary.rows.count) tracked"
    return unavailable > 0 ? "\(tracked) · \(unavailable) \(PanelCopy.unavailable.lowercased())" : tracked
}

/// "+3 more", with how many of those can't be read: "+3 more · 1 unavailable".
public func batteryMoreLabel(_ rows: [BatteryPanelRow], page: PanelPage<BatteryPanelRow>) -> String? {
    guard let more = page.moreLabel else { return nil }
    let unavailable = rows.dropFirst(page.shown.count).filter { $0.tone == .unavailable }.count
    return unavailable > 0 ? "\(more) · \(unavailable) \(PanelCopy.unavailable.lowercased())" : more
}

/// Green "All good", amber "N low". A nearly empty battery is red in its own row; the rail keeps
/// to the three two-panel tones.
private func batteryRailTone(_ tone: DoorsTone) -> DoorsTone {
    switch tone {
    case .calm: PanelTone.settled
    case .warn, .alert: PanelTone.active
    case .unknown: PanelTone.neutral
    }
}
