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

/// One earlier event in the body: when, its glyph, what, and what happened to it.
public struct ActivityPanelRow: Sendable, Equatable, Identifiable {
    public let id: String
    public let time: String
    /// SF Symbol name.
    public let icon: String
    /// The whole event in words ("Front Door unlocked"), for VoiceOver.
    public let text: String
    /// The device ("Front Door"); it truncates, the verb never does.
    public let name: String
    /// What happened ("unlocked"), in its own trailing column.
    public let verb: String
    /// Who or what did it ("by Ring Armed & Home routine"), a grey second line when there is room.
    public let by: String?

    public init(id: String, time: String, icon: String, text: String, name: String = "", verb: String = "",
                by: String? = nil) {
        self.id = id; self.time = time; self.icon = icon; self.text = text
        self.name = name.isEmpty ? text : name; self.verb = verb; self.by = by
    }
}

/// Everything the Activity widget draws.
public struct ActivityPanel: Sendable, Equatable {
    public let rail: PanelRail
    public let prompt: PanelPrompt?
    public let notice: String?
    /// The events before the latest, newest first; the view pages them (`panelPage`).
    public let rows: [ActivityPanelRow]
    /// Shown instead of rows when the latest event is the only one.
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

/// The Activity widget: the latest event of the last 24 hours on the rail (what, then when), the
/// events before it in the body. It only informs, so its rail is always neutral.
public func activityPanel(_ snap: ActivitySnapshot, now: Date, zone: TimeZone = .current,
                          locale: Locale = .current) -> ActivityPanel {
    let items = activityInWindow(snap.items, now: now)
    let time: (ActivityItem) -> String = { activityTimeLabel($0.at, now: now, zone: zone, locale: locale) }
    // Nothing happened: the rail says so once; the body stays empty under its header.
    let quiet = items.isEmpty && [.ready, .empty].contains(snap.state)
    let prompt = quiet ? nil : panelPrompt(state: snap.state, error: snap.error, hasItems: !items.isEmpty,
                                           choice: ActivityPanelCopy.choose, empty: ActivityPanelCopy.empty)
    let rows = items.dropFirst().enumerated().map { index, item in
        let parts = activityPanelParts(item)
        return ActivityPanelRow(id: "\(index)|\(item.eventKey)", time: time(item), icon: activityPanelIcon(item, verb: parts.action),
                                text: [parts.name, parts.action].filter { !$0.isEmpty }.joined(separator: " "),
                                name: parts.name, verb: parts.action, by: activityAttribution(item))
    }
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

/// A door that opened is drawn open.
private func activityPanelIcon(_ item: ActivityItem, verb: String) -> String {
    item.kind == .door && verb == "opened" ? "door.left.hand.open" : activityIcon(item.kind)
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
