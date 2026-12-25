import Foundation

/// The status a healthy, set-up widget page shows. Only a preview drawn from the person's own
/// data may sit above this line (see `widgetPreviewCaption`).
let widgetPageOnHomeScreen = "On your home screen"
/// The same line for a widget that is set up in Hearth but not placed on any Home Screen.
let widgetPageNotOnHomeScreen = "Not on your home screen yet"

/// Returns the status line for a widget settings page based on health, freshness, and setup state.
/// `service` is what the widget reads from, so a ChargePoint problem does not send the person to
/// Home Assistant.
///
/// `placed` is what iOS reports: whether this widget is on a Home Screen at all (nil while that is
/// still being asked). The page never claims "On your home screen" for a widget that is not there.
public func widgetPageStatus(health: WidgetHealth, fresh: String?, isSetUp: Bool,
                             service: String = "Home Assistant", placed: Bool? = true) -> String {
    // Not set up case
    if !isSetUp || health == .setup {
        return "Example · yours appears after setup"
    }

    // Health-based warnings (take precedence over freshness)
    switch health {
    case .error:
        return "Couldn't update · check \(service) connection"
    case .needsSignIn:
        return "Sign in to \(service) to update"
    case .stale:
        return "Hasn't updated in a while · check \(service) connection"
    case .offline:
        return "\(service) is offline"
    case .paused:
        return "Updates paused"
    case .ok, .setup:
        // OK: say where the widget is (when known), with optional freshness
        let place: String? = placed.map { $0 ? widgetPageOnHomeScreen : widgetPageNotOnHomeScreen }
        switch (place, fresh) {
        case let (place?, fresh?): return "\(place) · updated \(fresh)"
        case let (place?, nil): return place
        case let (nil, fresh?): return "Updated \(fresh)"
        case (nil, nil): return "Ready"
        }
    }
}

/// Where the preview card on a widget page gets what it draws.
public enum WidgetPreviewSource: Equatable, Sendable {
    /// The person's own current data.
    case live
    /// Their own data is on its way; nothing made-up is shown as theirs meanwhile.
    case loading
    /// Made-up sample data, labelled as an example.
    case example
}

/// A preview is live only for a set-up widget whose page can load its data. Until that data
/// arrives it is `loading`, never the sample: a sample under "On your home screen" reads as real.
public func widgetPreviewSource(isSetUp: Bool, supportsLive: Bool, hasLiveData: Bool) -> WidgetPreviewSource {
    guard isSetUp, supportsLive else { return .example }
    return hasLiveData ? .live : .loading
}

/// The line under the preview. The "On your home screen" claim is kept only for a live preview;
/// warnings and the not-set-up line pass through unchanged.
public func widgetPreviewCaption(_ source: WidgetPreviewSource, status: String) -> String {
    guard status.hasPrefix(widgetPageOnHomeScreen) else { return status }
    switch source {
    case .live: return status
    case .loading: return "Loading your widget…"
    case .example: return "Example · your widget shows your own data"
    }
}

/// The line under "ChargePoint" on the Home tile: the widget's answer together with what it counts,
/// so "77" reads as "77 plugs free".
public func cpTileStateLine(bigAnswer: String, unit: String, stale: Bool) -> String {
    if stale { return "Stale data" }
    let unit = unit.trimmingCharacters(in: .whitespaces)
    return unit.isEmpty ? bigAnswer : "\(bigAnswer) \(unit)"
}

/// A picker row's summary: the picked names when they fit on one line ("Kitchen, Porch"), else the
/// first names and "and N more"; "None" when nothing is picked.
public func pickedNamesSummary(_ names: [String], maxCharacters: Int = 36) -> String {
    guard !names.isEmpty else { return "None" }
    let all = names.joined(separator: ", ")
    if all.count <= maxCharacters { return all }
    var shown: [String] = []
    for name in names {
        let rest = names.count - shown.count - 1
        let candidate = (shown + [name]).joined(separator: ", ") + (rest > 0 ? " and \(rest) more" : "")
        if candidate.count > maxCharacters && !shown.isEmpty { break }
        shown.append(name)
    }
    let more = names.count - shown.count
    return shown.joined(separator: ", ") + (more > 0 ? " and \(more) more" : "")
}

/// The widget page's Goodnight key row: on/off and what it means for this widget.
/// Alarm: "On · 9 PM–5 AM · starts from Shortcuts"; Lights: "On · keeps Porch on at night".
public func widgetGoodnightSubtitle(enabled: Bool, hours: String, keepOn: [String]?) -> String {
    guard enabled else { return goodnightRowSubtitle(enabled: false, hours: hours) }
    guard let keepOn else { return "On · \(hours) · starts from Shortcuts" }
    return keepOn.isEmpty ? "On · turns every light off" : "On · keeps \(pickedNamesSummary(keepOn, maxCharacters: 24)) on at night"
}
