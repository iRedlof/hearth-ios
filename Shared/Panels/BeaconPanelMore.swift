import SwiftUI
import AppIntents
import HearthKit

/// "+2 more" under a body's items: only a count, never a control (F-104a, QA-94). A tap on it lands
/// on the widget's catcher and does nothing; the rest are reached in Hearth or by paging.
struct BeaconPanelMore: View {
    let label: String
    /// Kept for its callers; "+N more" opens nothing either way (F-104a).
    let opensSettings: Bool
    let ink: Color
    var kind = ""
    @Environment(\.cardTextScale) private var textScale

    var body: some View { text }

    private var text: some View {
        Text(label).font(HearthFont.caption.font(scale: textScale))
            .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity)).lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
