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
/// reload control to its RIGHT** (ported from Android's raised circular refresh). Used everywhere so
/// the wording and the control are identical across all widgets.
///
/// The control is a `Toggle`, not a `Button`, because of how Apple describes the two in a widget
/// ("Adding interactivity to widgets and Live Activities"): a button "doesn't remain in a pressed
/// state", while a toggle "updates its appearance optimistically and indicates its new state
/// immediately". So the tap itself shows "Checking…" and turns the arrow, as Android's does, and
/// the fresh timeline puts the control back to rest with the new time.
struct BeaconFreshness: View {
    let checkedAt: String
    let kind: String      // widget kind id, for WidgetRefreshIntent
    var ink: Color
    var interactionsEnabled: Bool = true
    var thermostatSelection: ThermostatSelectionOrigin? = nil
    /// False when the header has no room for the stamp: the reload control then stands alone.
    var showsStamp: Bool = true
    @Environment(\.cardStyle) private var cardStyle

    private var style: ReloadToggleStyle {
        ReloadToggleStyle(checkedTime: panelCheckedTime(checkedAt), hasRoom: showsStamp,
                          smallPrint: cardStyle.smallPrint, textScale: cardStyle.textSize.scale,
                          ink: ink, turns: RefreshTurnsStore.turns(kind: kind))
    }

    var body: some View {
        if interactionsEnabled && (kind != "com.rohit.hearth.thermostat" || thermostatSelection != nil) {
            // Always drawn "off": a tap flips it at once, and the reload that follows draws it off again.
            Toggle(isOn: false,
                   intent: WidgetRefreshIntent(kind, thermostatOrigin: thermostatOriginBinding(thermostatSelection))) {
                EmptyView()
            }
            .toggleStyle(style)
            .accessibilityLabel("Check again")
        } else {
            style.cluster(checking: false)
        }
    }
}

/// How the reload control looks at rest and from the moment it is tapped.
struct ReloadToggleStyle: ToggleStyle {
    let checkedTime: String?
    let hasRoom: Bool
    let smallPrint: Bool
    let textScale: CGFloat
    let ink: Color
    let turns: Int

    func makeBody(configuration: Configuration) -> some View {
        cluster(checking: configuration.isOn)
    }

    func cluster(checking: Bool) -> some View {
        HStack(spacing: PanelMetrics.stampSpacing) {
            if let stamp = reloadStamp(checkedTime: checkedTime, checking: checking,
                                       smallPrint: smallPrint, hasRoom: hasRoom) {
                // Each line keeps its own width. Squeezed by a long title, the stamp used to
                // break mid-word ("Checke" / "d"); now the title gives way instead.
                VStack(alignment: .trailing, spacing: PanelMetrics.stampLineOverlap) {
                    Text(stamp.word).font(HearthFont.caption.font(scale: textScale))
                    if let time = stamp.time {
                        Text(time).font(HearthFont.caption.font(scale: textScale))
                    }
                }
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(ink.opacity(PanelMetrics.secondaryOpacity))
                // Apple: the waiting look goes on "views that receive updated data".
                .invalidatableContent()
            }
            arrow(checking: checking)
        }
    }

    /// One turn further on from the tap (an animation in a widget may last at most two seconds,
    /// so it cannot keep spinning); see `RefreshTurns.degrees(turns:checking:)`.
    private func arrow(checking: Bool) -> some View {
        let degrees = RefreshTurns.degrees(turns: turns, checking: checking)
        return Image(systemName: "arrow.clockwise")
            .font(HearthFont.footnote.font.weight(.semibold))
            .foregroundStyle(ink.opacity(PanelMetrics.reloadGlyphOpacity))
            .rotationEffect(.degrees(degrees))
            .animation(.easeInOut(duration: PanelMetrics.reloadSpinSeconds), value: degrees)
            .frame(width: PanelMetrics.reloadButtonSize, height: PanelMetrics.reloadButtonSize)
            .background(ink.opacity(checking ? PanelMetrics.reloadCheckingFillOpacity : PanelMetrics.reloadFillOpacity),
                        in: Circle())
    }
}
