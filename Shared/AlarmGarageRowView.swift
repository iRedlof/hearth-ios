import SwiftUI
import AppIntents
import HearthKit

/// The Alarm card's Garage row: last reported state and one button — Open when closed, Close when
/// open, Stop while moving, none when unavailable or its reading failed. A failed command shows its
/// reason in the status line and keeps the button for a retry. The button runs the guarded door
/// command with the account scope and door-command origin rendered here: `DoorCloseIntent` for
/// Close, in place; the authenticated `DoorActionIntent` for Open and Stop (`DoorActionPolicy`).
struct AlarmGarageRowView: View {
    let garage: AlarmGarageRow
    /// The account scope the card was rendered for; empty in fixtures, which keeps the button inert.
    let scope: String
    let look: BeaconLook
    let layout: AlarmDoorRowsLayout

    private var ink: Color { Color(argb: look.ink) }
    private var needsSignIn: Bool { garage.error.map(beaconNeedsSignIn) == true }
    private var needsSettings: Bool { garage.error.map(beaconNeedsSettings) == true }
    private var hasOrigin: Bool { !scope.isEmpty && !garage.actionRevision.isEmpty }

    var body: some View {
        // The short title fits the row; VoiceOver keeps the cover's full name.
        AlarmCompactDoorRow(icon: icon, name: garage.title,
            statusLines: alarmGarageStatusLines(garage),
            statusColor: statusColor, ink: ink, fill: Color(argb: look.chipFaint), layout: layout,
            accessibilityText: "\(garage.name), \(garage.stale ? "last known " : "")\(garage.state). \(garage.error ?? "")") {
            control
        }
    }

    private var icon: String {
        if garage.stale { return "clock" }
        guard let open = garage.open else { return "questionmark.circle" }
        return open ? "door.garage.open" : "door.garage.closed"
    }

    /// The lock row's rule: green when shut, red when open, plain ink while moving, unknown or last known.
    /// A command that didn't go through reads in amber, like the "Try again" key: it's what someone walks away from.
    private var statusColor: Color {
        if garage.commandNotice != nil { return Color(argb: look.heat) }
        if garage.stale || garage.error != nil || garage.moving { return ink.opacity(PanelMetrics.secondaryOpacity) }
        switch garage.open {
        case .some(false): return Color(argb: look.secure)
        case .some(true): return Color(argb: look.alert)
        case nil: return ink.opacity(PanelMetrics.secondaryOpacity)
        }
    }

    @ViewBuilder private var control: some View {
        if let action = garage.action {
            if hasOrigin, !DoorActionPolicy.requiresAuthentication(action) {
                // Close secures the house: it runs in place.
                Button(intent: DoorCloseIntent(scope: scope, revision: garage.actionRevision, id: garage.entityID)) {
                    label(action.label)
                }.buttonStyle(.plain)
                    .accessibilityLabel(rowKeyAccessibilityLabel(action.label, on: garage.name))
            } else if hasOrigin {
                // Open and Stop ask for the iPhone's authentication first.
                Button(intent: DoorActionIntent(scope: scope, revision: garage.actionRevision, id: garage.entityID,
                    action: action, replacingOperation: action == .stop ? garage.replacingOperation : "")) {
                    label(action.label)
                }.buttonStyle(.plain)
                    .accessibilityLabel(rowKeyAccessibilityLabel(action.label, on: garage.name))
            } else {
                label(action.label)
            }
        } else if needsSignIn || needsSettings {
            Button(intent: HaSetupIntent(reconnect: needsSignIn, kind: "com.rohit.hearth.alarm")) {
                label(needsSignIn ? "Sign in" : "Settings")
            }.buttonStyle(.plain)
        }
    }

    /// After a command that didn't go through, the retry key takes the same amber as the "Try again" key.
    private func label(_ text: String) -> some View {
        let retry = garage.commandNotice != nil && garage.action != nil
        return AlarmCompactDoorLabel(text: text, ink: retry ? Color(argb: look.heat) : ink,
                                     fill: Color(argb: look.chip), layout: layout)
    }
}
