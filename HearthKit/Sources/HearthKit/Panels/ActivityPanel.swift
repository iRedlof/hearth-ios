import Foundation

private enum ActivityPanelCopy {
    static let icon = "clock.arrow.circlepath"
    static let quiet = "Quiet"
    /// Carries the window the title no longer names.
    static let quietDetail = "No events in the last 24 hours"
    static let choose = "Choose events"
    static let empty = "No recent activity"
    static let nothingElse = "Nothing else recent"
}

/// Everything the Activity widget draws.
public struct ActivityPanel: Sendable, Equatable {
    public let rail: PanelRail
    public let prompt: PanelPrompt?
    public let notice: String?
    /// One row per device (`activityGroups`); the view pages them (`panelRowPage`).
    public let rows: [ActivityGroupRow]
    /// Shown instead of rows when there is nothing beside the rail's own device.
    public let note: String?
    public let checked: String?
}

/// The glyph for a kind of event.
public func activityIcon(_ kind: ActivityKind) -> String {
    switch kind {
    case .alarm: "shield.fill"
    case .lock: "lock.fill"
    case .carLock: "car.fill"
    case .garage: "door.garage.closed"
    case .door: "door.left.hand.closed"
    case .charge: "bolt.fill"
    }
}

/// The notice in fewer words, for a medium card at large text: the whole one is cut there ("last c…") and takes a row's
/// room. VoiceOver keeps the full line.
public func activityShortNotice(_ notice: String) -> String {
    notice.hasPrefix("Can't reach Home Assistant") ? "Can't reach home" : notice
}

/// The Activity widget: the latest event of the last 24 hours on the rail (what, then when), the
/// day's events in the body, one row per device. It only informs, so its rail is always neutral.
public func activityPanel(_ snap: ActivitySnapshot, now: Date, zone: TimeZone = .current,
                          locale: Locale = .current) -> ActivityPanel {
    let items = activityInWindow(snap.items, now: now)
    let time: (ActivityItem) -> String = { activityTimeLabel($0.at, now: now, zone: zone, locale: locale) }
    // Nothing happened: the rail says so once; the body stays empty under its header.
    let quiet = items.isEmpty && [.ready, .empty].contains(snap.state)
    let prompt = quiet ? nil : panelPrompt(state: snap.state, error: snap.error, hasItems: !items.isEmpty,
                                           choice: ActivityPanelCopy.choose, empty: ActivityPanelCopy.empty)
    let rows = activityGroups(snap.items, now: now, zone: zone, locale: locale)
    let failed = snap.state == .failed
    return ActivityPanel(rail: activityRail(snap.state, latest: items.first, time: time), prompt: prompt,
                         notice: panelFailureNotice(error: snap.error, prompt: prompt, checkedAt: snap.checkedAt, failed: failed),
                         rows: rows,
                         note: prompt == nil && rows.isEmpty && !quiet ? ActivityPanelCopy.nothingElse : nil,
                         checked: panelHeaderChecked(snap.checkedAt, failed: failed))
}

/// The name and verb as the panel words them: a door or garage that closed is "shut", the word
/// the Alarm card's door table uses.
func activityPanelParts(_ item: ActivityItem) -> ActivityDisplayParts {
    let parts = activityDisplayParts(item)
    guard [.door, .garage].contains(item.kind), parts.action == "closed" else { return parts }
    return ActivityDisplayParts(name: parts.name, action: "shut")
}

/// A door that opened and a lock that was unlocked are drawn open. The car's own symbol has no open form.
func activityPanelIcon(_ item: ActivityItem, verb: String) -> String {
    switch (item.kind, verb) {
    case (.door, "opened"): "door.left.hand.open"
    case (.lock, "unlocked"), (.lock, "open"): "lock.open.fill"
    default: activityIcon(item.kind)
    }
}

/// "by Ring Armed & Home routine", or nil when nothing says who.
func activityAttribution(_ item: ActivityItem) -> String? {
    guard let by = item.by?.trimmingCharacters(in: .whitespaces), !by.isEmpty else { return nil }
    return by.lowercased().hasPrefix("by ") ? by : "by \(by)"
}

private func activityRail(_ state: TileSnapshotState, latest: ActivityItem?,
                          time: (ActivityItem) -> String) -> PanelRail {
    let icon = ActivityPanelCopy.icon
    switch state {
    case .setup:
        return panelConnectRail(icon: icon)
    case .loading:
        return panelCheckingRail(icon: icon)
    case .failed, .ready, .empty, .choose:
        guard let latest else {
            return state == .failed
                ? PanelRail(icon: icon, word: PanelCopy.cantRead, detail: PanelCopy.homeUnreachable, tone: PanelTone.neutral)
                : PanelRail(icon: icon, word: ActivityPanelCopy.quiet, detail: ActivityPanelCopy.quietDetail,
                            tone: PanelTone.neutral)
        }
        let parts = activityPanelParts(latest)
        // One sub-line under the hero, "shut · 9:55 AM", then who did it when known.
        let when = [parts.action, time(latest)].filter { !$0.isEmpty }.joined(separator: " · ")
        return PanelRail(icon: activityPanelIcon(latest, verb: parts.action), word: parts.name,
                         detail: ([when] + [activityAttribution(latest)].compactMap { $0 }).joined(separator: "\n"),
                         tone: PanelTone.neutral)
    }
}
