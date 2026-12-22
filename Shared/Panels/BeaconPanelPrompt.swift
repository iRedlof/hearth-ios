import SwiftUI
import AppIntents
import HearthKit

/// What a body shows in place of its items: one message in a well ("Connect Home Assistant",
/// "Checking…"), and under it the one key the person can use (Connect / Sign in / Open
/// Settings), which opens Hearth through `HaSetupIntent`. The same on every card; Sign in and Open
/// Settings are the fix key (`BeaconFixKey`, F-106).
struct BeaconPanelPrompt: View {
    let prompt: PanelPrompt
    let look: BeaconLook
    /// The widget's WidgetKit kind: its key opens that widget's page in Hearth.
    var kind = ""
    /// False in an inert sample: the key is drawn but is not a control.
    var interactionsEnabled = true
    /// The message is a helper line, not a row: plain secondary text at the title's left edge,
    /// with the key as the one bright action (the Alarm card's "Connect your alarm").
    var helper = false
    @Environment(\.cardTextScale) private var textScale

    var body: some View {
        VStack(spacing: 0) {
            if helper {
                helperMessage
            } else if prompt.keyOnly {
                // The rail already says it ("Connect Home Assistant"): only the key, at the foot.
                Spacer(minLength: 0)
            } else {
                BeaconMiddle(maximumHeight: PanelMetrics.promptWellMaximumHeight) {
                    BeaconPanelWell(look: look) {
                        Text(prompt.message).font(HearthFont.callout.font(scale: textScale).weight(.semibold))
                            .foregroundStyle(Color(argb: look.ink)).multilineTextAlignment(.center)
                            .lineLimit(2).minimumScaleFactor(PanelMetrics.promptMessageShrink)
                    }
                }
            }
            if let action = prompt.action {
                if action.isFix {
                    // Sign in / Open Settings: Car's key, spoken with its card (F-106).
                    BeaconFixKey(action: action, kind: kind, style: keyStyle, interactionsEnabled: interactionsEnabled)
                } else if interactionsEnabled {
                    Button(intent: HaSetupIntent(reconnect: action.reconnect, kind: kind)) { key(action) }
                        .buttonStyle(.plain)
                } else {
                    key(action)
                }
            }
        }
    }

    private var helperMessage: some View {
        Text(prompt.message).font(HearthFont.callout.font(scale: textScale))
            .foregroundStyle(Color(argb: look.ink).opacity(PanelMetrics.secondaryOpacity))
            .multilineTextAlignment(.leading)
            .lineLimit(2).minimumScaleFactor(PanelMetrics.promptMessageShrink)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func key(_ action: PanelAction) -> BeaconPanelKey {
        BeaconPanelKey(title: action.label, style: keyStyle)
    }

    private var keyStyle: BeaconKeyStyle { helper ? .primary : .plain }
}

/// The recessed well a body centres between its header and its keys: the prompt's message, the
/// Thermostat card's "Off".
struct BeaconPanelWell<Content: View>: View {
    let look: BeaconLook
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .padding(.horizontal, PanelMetrics.tileHorizontalPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(argb: look.chipFaint),
                        in: RoundedRectangle(cornerRadius: PanelMetrics.promptWellRadius))
    }
}
