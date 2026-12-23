import SwiftUI
import HearthKit

/// The Activity widget (medium, two-panel, read-only). Rail: the latest event of the last 24
/// hours, what and when. Body: the events before it, three rows at most, then "+N more". When
/// Home Assistant can't be reached the last-known events stay under a notice.
public struct ActivityPanelView: View {
    public let snap: ActivitySnapshot
    private let referenceNow: Date?
    @Environment(\.cardStyle) private var cardStyle
    @Environment(\.cardTextScale) private var textScale
    @Environment(\.panelSize) private var panelSize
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
                            notice: panel.notice, prompt: panel.prompt,
                            // QA-154: one row with its one line, as `ActivityPanelRowView` draws it.
                            itemsMinimum: { $0.lineHeight(token: .footnote, weight: .regular)
                                + 2 * PanelMetrics.rowVerticalPadding }) {
                if let note = panel.note {
                    Text(note).font(HearthFont.footnote.font(scale: textScale))
                        .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity))
                } else {
                    // The most rows that fit, with who did it while there is room for that too.
                    ViewThatFits(in: .vertical) {
                        ForEach(panelSize.rowChoices, id: \.self) { limit in
                            rows(panel.rows, limit: limit, attribution: true)
                            rows(panel.rows, limit: limit, attribution: false)
                        }
                    }
                }
            }
        }
    }

    private func rows(_ all: [ActivityPanelRow], limit: Int, attribution: Bool) -> some View {
        let page = panelRowPage(all, limit: limit)
        return VStack(alignment: .leading, spacing: PanelMetrics.rowSpacing) {
            // A single row carries the hidden count for VoiceOver; "+N more" is never drawn alone.
            let unsaid = panelDrawsMore(page) ? "" : page.moreLabel ?? ""
            ForEach(page.shown) { ActivityPanelRowView(row: $0, ink: ink, showsAttribution: attribution).accessibilityValue(unsaid) }
            if panelDrawsMore(page), let more = page.moreLabel {
                BeaconPanelMore(label: more, opensSettings: false, ink: ink).padding(.top, PanelMetrics.moreGap)
            }
        }
    }
}
