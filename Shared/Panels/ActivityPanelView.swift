import SwiftUI
import HearthKit

/// The Activity widget (medium, two-panel, read-only). Rail: the latest event of the last 24
/// hours, what and when. Body: one row per device, what is jammed or was opened last first, then
/// "+N more", which names what of that it hides. When Home Assistant can't be reached the
/// last-known events stay under a notice.
public struct ActivityPanelView: View {
    public let snap: ActivitySnapshot
    private let referenceNow: Date?
    @Environment(\.cardStyle) private var cardStyle
    @Environment(\.cardTextScale) private var textScale
    @Environment(\.panelSize) private var panelSize
    @Environment(\.dynamicTypeSize) private var dynamicType
    /// Fixtures pass `now`; the Home Screen widget uses the time it is drawn.
    public init(_ snap: ActivitySnapshot, now: Date? = nil) { self.snap = snap; self.referenceNow = now }

    private var look: BeaconLook { beaconLook(cardStyle) }
    private var ink: Color { Color(argb: look.ink) }

    public var body: some View {
        let panel = activityPanel(snap, now: referenceNow ?? Date())
        BeaconTwoPanel {
            BeaconStatusRail(panel.rail, compactGlyph: true)
        } surface: {
            BeaconPanelBody(title: "Activity", kind: "com.rohit.hearth.activity", checked: panel.checked,
                            notice: notice(panel.notice), prompt: panel.prompt,
                            noticeSpoken: panel.notice) {
                if let note = panel.note {
                    Text(note).font(HearthFont.footnote.font(scale: textScale))
                        .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity))
                } else {
                    ActivityGroupRowsView(rows: panel.rows, look: look)
                }
            }
        }
    }

    private func notice(_ whole: String?) -> String? {
        panelSize == .medium && dynamicType >= .xxLarge ? whole.map(activityShortNotice) : whole
    }
}
