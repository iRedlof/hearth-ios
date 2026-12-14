import SwiftUI
import HearthKit

/// The Lights widget, medium and large: one page of light tiles that toggle (`LightToggleIntent`),
/// the lights that are on first, paged with the right-edge ▲ / ▼ (`LightsPageIntent`). When Home
/// Assistant can't be reached the last-known lights stay listed as Unavailable and take no tap.
///
/// The widget draws the page its provider resolved (`init(_: LightsPagedPanel)`). Previews, the
/// gallery and the parity fixtures draw a snapshot on a chosen page, resolved for the slot they
/// are drawn in.
public struct LightsPanelView: View {
    private enum Source {
        case panel(LightsPagedPanel)
        case snapshot(LightsSnapshot, hidden: Set<String>, page: Int, pending: [String: LightPending], now: Date?)
    }

    private let source: Source
    @Environment(\.panelSize) private var panelSize

    public init(_ panel: LightsPagedPanel) { source = .panel(panel) }

    /// `snap` on page `page` (from 0, clamped to the pages there are), `hidden` left out. `pending`
    /// taps are judged at `now` (nil: the moment it draws), so a fixture can show a pending tile.
    public init(_ snap: LightsSnapshot, hidden: Set<String> = [], page: Int = 0,
                pending: [String: LightPending] = [:], now: Date? = nil) {
        source = .snapshot(snap, hidden: hidden, page: page, pending: pending, now: now)
    }

    public var body: some View {
        LightsPagedPanelView(panel: resolved)
    }

    private var resolved: LightsPagedPanel {
        switch source {
        case .panel(let panel):
            return panel
        case .snapshot(let snap, let hidden, let page, let pending, let now):
            let stored = LightsPageState(page: page, onSignature: lightsOnSignature(orderedLights(snap.lights, hidden: hidden)))
            return lightsPagedPanel(snap, hidden: hidden, pending: pending, stored: stored, size: panelSize,
                                    now: now ?? .now).panel
        }
    }
}
