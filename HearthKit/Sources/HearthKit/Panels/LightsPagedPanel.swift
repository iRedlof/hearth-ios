import Foundation

private enum LightsPagedCopy {
    /// Filled in every state: only the tone says a light is off.
    static let icon = "lightbulb.fill"
    /// Home Assistant has no lights at all (today's Lights prompt).
    static let noneFound = "No lights found"
    /// Every light is hidden: the body's line in place of the tiles.
    static let noneVisible = "No lights to show"
    static let allOff = "All off"
    static let noun = "light"
    static let turningOn = "Turning on…"
    static let turningOff = "Turning off…"
}

/// One page of the Lights widget: the header counts, the page's tiles and the pager position. Only
/// the page's tiles are kept; of the whole list only the ids, in order (`drawn`). Hidden lights count nowhere: not in `onCount`,
/// `total`, `onSignature` or the tiles.
public struct LightsPagedPanel: Equatable, Sendable {
    /// Visible lights that are on and reporting ("3 on").
    public let onCount: Int
    /// Visible lights ("of 35").
    public let total: Int
    /// The page's tiles in widget order.
    public let tiles: [PanelTile]
    /// The ids of the page's tiles waiting for Home Assistant to confirm a tap. Each keeps its real
    /// state (ruling R5), reads "Turning on…" / "Turning off…" and is drawn pressed.
    public let pending: Set<String>
    /// The page shown, `0..<pageCount`.
    public let page: Int
    public let pageCount: Int
    /// The visible lit lights the page was resolved under (`lightsOnSignature`).
    public let onSignature: String
    /// The body's line when no light is visible ("No lights to show"); nil while tiles or a prompt show.
    public let empty: String?
    /// The time after "Checked"; nil: no stamp.
    public let checked: String?
    /// Shown in place of the tiles; nil: the tiles are shown.
    public let prompt: PanelPrompt?
    /// The line under the header beside the tiles ("Can't reach Home Assistant · last checked 8:00 AM").
    public let notice: String?
    /// Home Assistant's read failed: every light is last known (Unavailable).
    public let lastKnown: Bool
    /// What its tiles and page keys carry to a tap.
    public let drawn: LightsDrawn

    /// The header beside "Lights" (`lightsHeaderCounts`).
    public var header: (pill: String?, detail: String) {
        lightsHeaderCounts(onCount: onCount, total: total, lastKnown: lastKnown)
    }
}

/// The header beside "Lights": the pill and its detail ("3 on", "of 35"), or no pill and
/// "All off · 35" while nothing is on. While the lights are last known nothing is known to be on or
/// off, so there is no pill and only the count ("35 lights").
public func lightsHeaderCounts(onCount: Int, total: Int, lastKnown: Bool = false) -> (pill: String?, detail: String) {
    if lastKnown { return (nil, PanelCopy.counted(total, LightsPagedCopy.noun)) }
    return onCount > 0 ? ("\(onCount) on", "of \(total)") : (nil, "\(LightsPagedCopy.allOff) · \(total)")
}

/// The page the widget draws now, the page state to store, and the pending taps still live. The
/// lights are `snap.lights` exactly as Home Assistant reported them (never flipped by a tap), less
/// `hidden`, in widget order; the page is `stored` unless the lit set changed, clamped to the pages
/// there are. A failed read keeps the stored page and its lit set (clamped): its last-known lights all
/// read off, which is not a change of what is lit. For two minutes after a tap on a light both the order and the page stay as
/// they were tapped (`LightsOrderHold`, QA-367). The prompt, notice and stamp are the other tile
/// widgets' (`panelPrompt`, `panelFailureNotice`, `panelHeaderChecked`). `readAt`: when `snap` was read, for an entry drawn ahead; a
/// tap that ran out since then reads "No answer", as what was read before it did is no longer known to be so (QA-390).
public func lightsPagedPanel(_ snap: LightsSnapshot, hidden: Set<String>, pending: [String: LightPending],
                             stored: LightsPageState?, size: PanelSize,
                             readAt: Date? = nil, now: Date)
    -> (panel: LightsPagedPanel, page: LightsPageState, remaining: [String: LightPending]) {
    let applied = applyLightPending(snap.lights, pending: pending, now: now)
    let unanswered = applyLightPending(snap.lights, pending: pending, now: readAt ?? now).pendingIds.subtracting(applied.pendingIds)
    let sorted = orderedLights(applied.lights, hidden: hidden)
    let hold = stored?.hold.flatMap { $0.isActive(at: now) ? $0.adding(sorted) : nil }
    let ordered = hold.map { lightsInHeldOrder(sorted, $0) } ?? sorted
    let pageSize = lightsPageSize(size)
    let pageCount = lightsPageCount(items: ordered.count, pageSize: pageSize)
    let signature = lightsOnSignature(ordered)
    let failed = snap.state == .failed
    let state = if let hold, let stored {
        LightsPageState(page: lightsClampedPage(stored.page, pageCount: pageCount), onSignature: stored.onSignature, hold: hold)
    } else {
        resolveLightsPage(stored, onSignature: failed ? stored?.onSignature ?? signature : signature, pageCount: pageCount)
    }
    let tiles = lightsPageTiles(ordered, page: state.page, pageSize: pageSize, unreachable: failed,
                                pending: applied.remaining, unanswered: unanswered)
    let prompt = panelPrompt(state: snap.state, error: snap.error, hasItems: !snap.lights.isEmpty,
                             choice: LightsPagedCopy.noneFound, empty: LightsPagedCopy.noneFound)
    let panel = LightsPagedPanel(
        onCount: ordered.filter(lightIsLit).count, total: ordered.count, tiles: tiles,
        pending: Set(tiles.filter { $0.live && applied.pendingIds.contains($0.id) }.map(\.id)),
        page: state.page, pageCount: pageCount, onSignature: state.onSignature,
        empty: prompt == nil && ordered.isEmpty ? LightsPagedCopy.noneVisible : nil,
        checked: panelHeaderChecked(snap.checkedAt, failed: failed), prompt: prompt,
        notice: panelFailureNotice(error: snap.error, prompt: prompt, checkedAt: snap.checkedAt, failed: failed),
        lastKnown: failed,
        drawn: LightsDrawn(size: size, order: ordered.map(\.id), page: state.page, onSignature: state.onSignature, isHeld: hold != nil))
    return (panel, state, applied.remaining)
}

/// The tiles of one page. Names and tie-breakers are chosen across every visible light, so a light
/// keeps the same tie-breaker on any page; one is drawn only while a same-named tile shares the page.
private func lightsPageTiles(_ ordered: [Light], page: Int, pageSize: Int, unreachable: Bool,
                             pending: [String: LightPending], unanswered: Set<String>) -> [PanelTile] {
    let named = panelNamedTiles(ordered.map {
        lightsTile($0, unreachable: unreachable, pending: pending[$0.id], unanswered: unanswered.contains($0.id))
    })
    return panelShownTiles(lightsPage(named, page: page, pageSize: pageSize))
}

/// A light's tile. It is live only when it reports and Home Assistant answered; otherwise it is last
/// known: "Unavailable" and not tappable. A live light with a tap pending keeps its real state and
/// reads what was asked for ("Turning on…"). An `unanswered` one keeps its last look and reads "No answer"; its tap asks for the same
/// again. Not "Check again", as on a favourite: a tap here switches the light, it doesn't only read it.
func lightsTile(_ light: Light, unreachable: Bool, pending: LightPending?, unanswered: Bool = false) -> PanelTile {
    let live = light.available && !unreachable
    let lit = live && light.on
    let reading: String
    if !live {
        reading = PanelCopy.unavailable
    } else if let pending {
        reading = pending.turnOn ? LightsPagedCopy.turningOn : LightsPagedCopy.turningOff
    } else if unanswered {
        reading = PanelCopy.noAnswer
    } else {
        // One state line: "On · 80%", "On", "Off".
        reading = light.on ? (light.percent.map { "On · \($0)%" } ?? "On") : "Off"
    }
    return PanelTile(id: light.id, name: light.name, reading: reading, icon: LightsPagedCopy.icon, lit: lit,
                     live: live, turnOn: !light.on, accentARGB: lit ? light.rgb : nil, showsTap: live && unanswered)
}
