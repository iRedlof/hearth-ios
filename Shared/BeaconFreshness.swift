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
/// Android. The reload control itself answers a tap (see `refreshLabel`); the stamp stays still.
struct BeaconFreshness: View {
    let checkedAt: String
    let kind: String      // widget kind id, for WidgetRefreshIntent
    var ink: Color
    var interactionsEnabled: Bool = true
    var thermostatSelection: ThermostatSelectionOrigin? = nil
    /// False when the header has no room for the stamp: the reload button then stands alone.
    var showsStamp: Bool = true
    /// A command is running: "Checking" over the time, and the reload ring dimmed.
    var inFlight: Bool = false
    /// The time a header with no room for its stamp still has VoiceOver say, on the reload key.
    var spokenTime: String? = nil
    @Environment(\.cardStyle) private var cardStyle
    @Environment(\.cardTextScale) private var textScale
    @Environment(\.panelSize) private var panelSize
    /// Nil when there is no check time to print (not set up, never read): never "Checked —".
    private var checkedTime: String? { showsStamp ? panelCheckedTime(checkedAt) : nil }

    var body: some View {
        HStack(spacing: PanelMetrics.stampSpacing) {
            // "Checked …" is small print: Card style can hide it (Android `BeaconChrome.kt:248`).
            if let checkedTime, cardShowsCheckedStamp(smallPrint: cardStyle.smallPrint) {
                // Each line keeps its own width. Squeezed by a long title, the stamp used to
                // break mid-word ("Checke" / "d"); now the title gives way instead.
                VStack(alignment: .trailing, spacing: PanelMetrics.stampLineOverlap) {
                    Text(inFlight ? "Checking" : "Checked").font(HearthFont.caption.font(scale: textScale))
                    Text(checkedTime).font(HearthFont.caption.font(scale: textScale))
                }
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity))
                // iOS's waiting look from a ↻ tap until the fresh reading lands: on the stamp, never
                // in the ring's label (QA-94, below).
                .waitingLook(interactionsEnabled) { stampCatcher }
            }
            if interactionsEnabled && kind == CpWidgetRefreshIntent.kind {
                // ChargePoint's refresh runs in the app's process, so it can update the Live Activity.
                Button(intent: CpWidgetRefreshIntent()) { refreshLabel }.buttonStyle(.plain)
            } else if interactionsEnabled && (kind != "com.rohit.hearth.thermostat" || thermostatSelection != nil) {
                Button(intent: WidgetRefreshIntent(kind, thermostatOrigin: thermostatOriginBinding(thermostatSelection))) { refreshLabel }
                    .buttonStyle(.plain)
            } else {
                refreshLabel
            }
        }
    }

    /// The widget's own catcher, over the stamp (`waitingLook`).
    @ViewBuilder private var stampCatcher: some View {
        if kind == CpWidgetRefreshIntent.kind { CpWidgetTapCatcher() } else { WidgetTapCatcher(kind: kind) }
    }

    /// The reload control is a pulse ring: a dot inside a ring, nothing that turns (a turning
    /// arrow never sat on its own centre). From the tap until the fresh reading lands iOS shows
    /// its own "waiting" look on it (`invalidatableContent`); the fresh drawing is then a new
    /// ring and dot (their identity is the tap count), so the old ring ripples outwards and
    /// fades while the new dot grows in. Apple: associate the view with its data using `id(_:)`
    /// and add a transition; a widget animation lasts at most two seconds.
    private var refreshLabel: some View {
        let taps = RefreshTurnsStore.turns(kind: kind)
        let glyph = ink.opacity(inFlight ? PanelMetrics.reloadInFlightOpacity : PanelMetrics.reloadGlyphOpacity)
        return ZStack {
            Circle()
                .stroke(glyph, lineWidth: PanelMetrics.reloadRingLine)
                .frame(width: PanelMetrics.reloadRingSize * panelSize.growth, height: PanelMetrics.reloadRingSize * panelSize.growth)
                .id(taps)
                .transition(.asymmetric(insertion: .opacity,
                                        removal: .scale(scale: PanelMetrics.reloadRippleScale).combined(with: .opacity)))
            Circle()
                .fill(glyph)
                .frame(width: PanelMetrics.reloadDotSize * panelSize.growth, height: PanelMetrics.reloadDotSize * panelSize.growth)
                .id(taps)
                .transition(.asymmetric(insertion: .scale(scale: PanelMetrics.reloadDotGrowFrom).combined(with: .opacity),
                                        removal: .opacity))
        }
        .animation(.easeOut(duration: PanelMetrics.reloadRippleSeconds), value: taps)
        // No `invalidatableContent` here: the widget lies on a full-bleed control
        // (`WidgetTapCatcher`, F-104a; ChargePoint's `CpWidgetTapCatcher`, F-103), and a label holding invalidatable content loses its tap to it
        // (proved on the Simulator, #284). The stamp carries the waiting look.
        .frame(width: PanelMetrics.reloadButtonSize * panelSize.growth, height: PanelMetrics.reloadButtonSize * panelSize.growth)
        .background(ink.opacity(PanelMetrics.reloadFillOpacity), in: Circle())
        .accessibilityLabel("Check again")
        .accessibilityValue(spokenTime.map { "Checked \($0)" } ?? "")
    }
}
