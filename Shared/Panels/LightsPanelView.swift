import SwiftUI
import HearthKit

/// The Lights widget. Medium: the home's rooms; a tap opens one in place, where each light has its tile
/// (`LightsRoomPanelView`). Large: one page of light tiles that toggle (`LightToggleIntent`), the lights that are on first,
/// paged with the right-edge ▲ / ▼ (`LightsPageIntent`).
///
/// The widget draws what its provider resolved. Previews, the gallery and the parity fixtures draw a snapshot on a chosen
/// page, or in a chosen room (`place`), resolved for the slot they are drawn in.
public struct LightsPanelView: View {
    private enum Source {
        case panel(LightsPagedPanel)
        case rooms(LightsRoomInput, date: Date)
        case snapshot(LightsSnapshot, hidden: Set<String>, page: Int, pending: [String: LightPending], place: LightsPlace?, now: Date?)
    }

    private let source: Source
    @Environment(\.panelSize) private var panelSize

    public init(_ panel: LightsPagedPanel) { source = .panel(panel) }
    public init(_ rooms: LightsRoomInput, date: Date) { source = .rooms(rooms, date: date) }

    /// `snap` on page `page` (from 0, clamped to the pages there are), `hidden` left out. `pending`
    /// taps are judged at `now` (nil: the moment it draws), so a fixture can show a pending tile.
    public init(_ snap: LightsSnapshot, hidden: Set<String> = [], page: Int = 0,
                pending: [String: LightPending] = [:], place: LightsPlace? = nil, now: Date? = nil) {
        source = .snapshot(snap, hidden: hidden, page: page, pending: pending, place: place, now: now)
    }

    public var body: some View {
        switch source {
        case .panel(let panel): LightsPagedPanelView(panel: panel)
        case .rooms(let input, let date): LightsRoomPanelView(input: input, date: date)
        case .snapshot(let snap, let hidden, let page, let pending, let place, let now):
            let date = now ?? .now
            if panelSize == .medium {
                LightsRoomPanelView(input: LightsRoomInput(snapshot: snap, hidden: hidden, pending: pending, place: place ?? Self.rooms(page, now: date)),
                                    date: date)
            } else {
                LightsPagedPanelView(panel: Self.paged(snap, hidden: hidden, page: page, pending: pending, size: panelSize, now: date))
            }
        }
    }

    private static func rooms(_ page: Int, now: Date) -> LightsPlace? {
        page == 0 ? nil : LightsPlace(view: .rooms, page: page, roomsPage: page, roomOrder: [], touchedAt: now)
    }

    private static func paged(_ snap: LightsSnapshot, hidden: Set<String>, page: Int, pending: [String: LightPending], size: PanelSize,
                              now: Date) -> LightsPagedPanel {
        let stored = LightsPageState(page: page, onSignature: lightsOnSignature(orderedLights(snap.lights, hidden: hidden)))
        return lightsPagedPanel(snap, hidden: hidden, pending: pending, stored: stored, size: size, now: now).panel
    }
}
