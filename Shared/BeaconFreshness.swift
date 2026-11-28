import SwiftUI
import AppIntents
import HearthKit

/// The card remains compact while its host's middle region expands between header and footer.
struct BeaconMiddle<Content: View>: View {
    var maximumHeight: CGFloat
    @ViewBuilder let content: () -> Content

    var body: some View {
        GeometryReader { geometry in
            content()
                .frame(maxWidth: .infinity)
                .frame(height: min(maximumHeight, geometry.size.height))
                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
        .padding(.vertical, PanelMetrics.middlePadding)
    }
}

/// The shared freshness cluster for every widget header: the "Checked <time>" stamp with a **circular
/// reload button to its RIGHT** (ported from Android's raised circular refresh). Used everywhere so the
/// wording ("Checked") and the reload button are identical across all widgets, iOS and — once ported —
/// Android. `invalidatableContent()` dims the stamp "updating" from tap until fresh data lands.
struct BeaconFreshness: View {
    let checkedAt: String
    let kind: String      // widget kind id, for WidgetRefreshIntent
    var ink: Color
    var interactionsEnabled: Bool = true
    var thermostatSelection: ThermostatSelectionOrigin? = nil
    /// False when the header has no room for the stamp: the reload button then stands alone.
    var showsStamp: Bool = true
    @Environment(\.cardStyle) private var cardStyle

    private var textScale: CGFloat { cardStyle.textSize.scale }
    /// Nil when there is no check time to print (not set up, never read): never "Checked —".
    private var checkedTime: String? { showsStamp ? panelCheckedTime(checkedAt) : nil }

    var body: some View {
        HStack(spacing: PanelMetrics.stampSpacing) {
            // "Checked …" is small print: Card style can hide it (Android `BeaconChrome.kt:248`).
            if let checkedTime, cardShowsCheckedStamp(smallPrint: cardStyle.smallPrint) {
                // Each line keeps its own width. Squeezed by a long title, the stamp used to
                // break mid-word ("Checke" / "d"); now the title gives way instead.
                VStack(alignment: .trailing, spacing: PanelMetrics.stampLineOverlap) {
                    Text("Checked").font(HearthFont.caption.font(scale: textScale))
                    Text(checkedTime).font(HearthFont.caption.font(scale: textScale))
                }
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity))
                .invalidatableContent()
            }
            if interactionsEnabled && (kind != "com.rohit.hearth.thermostat" || thermostatSelection != nil) {
                Button(intent: WidgetRefreshIntent(kind, thermostatOrigin: thermostatOriginBinding(thermostatSelection))) { refreshLabel }
                    .buttonStyle(.plain)
            } else {
                refreshLabel
            }
        }
    }

    private var refreshLabel: some View {
        Image(systemName: "arrow.clockwise")
            .font(HearthFont.footnote.font.weight(.semibold))
            .foregroundStyle(ink.opacity(PanelMetrics.reloadGlyphOpacity))
            .frame(width: PanelMetrics.reloadButtonSize, height: PanelMetrics.reloadButtonSize)
            .background(ink.opacity(PanelMetrics.reloadFillOpacity), in: Circle())
    }
}
