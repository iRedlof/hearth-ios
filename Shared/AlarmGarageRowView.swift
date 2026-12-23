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
    /// The row's width, for fitting its key's word.
    var rowWidth: CGFloat = 0

    private var ink: Color { Color(argb: look.ink) }
    private var needsSignIn: Bool { garage.error.map(beaconNeedsSignIn) == true }
    private var needsSettings: Bool { garage.error.map(beaconNeedsSettings) == true }
    /// The garage's fix (F-106): Sign in when its read was refused, otherwise Open Settings.
    private var fix: PanelAction { panelRecoveryAction(setup: false, needsSignIn: needsSignIn) }
    private static let kind = "com.rohit.hearth.alarm"
    private var hasOrigin: Bool { !scope.isEmpty && !garage.actionRevision.isEmpty }

    var body: some View {
        // The short title fits the row; VoiceOver keeps the cover's full name.
        AlarmCompactDoorRow(icon: icon, name: garage.title,
            statusLines: alarmGarageStatusLines(garage),
            statusColor: statusColor, ink: ink, fill: Color(argb: look.chipFaint), layout: layout,
            accessibilityText: "\(garage.name), \(garage.stale ? "last known " : "")\(garage.state). \(garage.error ?? "")",
            stepLine: stepLine, travel: garage.progress?.travel) {
            control
        }
    }

    /// The step's own line while it runs or is held (progress transparency); nil: the status.
    private var stepLine: WidgetLineForms? {
        if garage.duplicateTap == true || garage.held != nil { return WidgetLineForms(held: alarmGarageStatusLines(garage)) }
        guard let progress = garage.progress else { return nil }
        return WidgetLineForms(progress: progress, drawnAt: garage.progressDrawnAt ?? progress.startedAt)
    }

    private var icon: String {
        if garage.stale { return "clock" }
        guard let open = garage.open else { return "questionmark.circle" }
        return open ? "door.garage.open" : "door.garage.closed"
    }

    /// The lock row's rule: green when shut, red when open, plain ink while moving, unknown or last known.
    /// A command that didn't go through reads in amber, like the "Try again" key: it's what someone walks away from.
    private var statusColor: Color {
        if garage.commandNotice != nil || garage.held != nil { return Color(argb: look.heat) }
        if garage.stale || garage.error != nil || garage.moving { return ink.opacity(PanelMetrics.secondaryOpacity) }
        switch garage.open {
        case .some(false): return Color(argb: look.secure)
        case .some(true): return Color(argb: look.alert)
        case nil: return ink.opacity(PanelMetrics.secondaryOpacity)
        }
    }

    @ViewBuilder private var control: some View {
        if let held = garage.held, held.key == .checkAgain {
            if hasOrigin, let operation = garage.heldOperation {
                // No answer: Check again re-reads only (never a send).
                GrownKey(intent: DoorCheckAgainIntent(scope: scope, operation: operation)) {
                    label(checkAgainWord)
                }
                    .accessibilityLabel(rowKeyAccessibilityLabel(widgetCheckAgain, on: garage.name))
            } else {
                label(checkAgainWord)
            }
        } else if let progress = garage.progress, garage.action == nil {
            // Its own step runs on a garage without Stop: the running word with the ring, inert.
            // Its ring moves, so the catcher lies on it (`AlarmCompactDoorRow`).
            label(progress.action.keyWord, ring: progress.ring).overlay { WidgetTapCatcher(kind: Self.kind) }
        } else if let action = garage.action {
            if hasOrigin, !DoorActionPolicy.requiresAuthentication(action) {
                // Close secures the house: it runs in place.
                GrownKey(intent: DoorCloseIntent(scope: scope, revision: garage.actionRevision, id: garage.entityID)) {
                    label(keyWord(action))
                }
                    .accessibilityLabel(rowKeyAccessibilityLabel(keyWord(action) == action.label ? action.label
                                                                 : "\(widgetTryAgain), \(action.label)", on: garage.name))
            } else if hasOrigin {
                // Open and Stop ask for the iPhone's authentication first.
                GrownKey(intent: DoorActionIntent(scope: scope, revision: garage.actionRevision, id: garage.entityID,
                    action: action, replacingOperation: action == .stop ? garage.replacingOperation : "")) {
                    label(keyWord(action), ring: action == .stop ? garage.progress?.ring : nil)
                }
                    .accessibilityLabel(rowKeyAccessibilityLabel(keyWord(action) == action.label ? action.label
                                                                 : "\(widgetTryAgain), \(action.label)", on: garage.name))
            } else {
                label(keyWord(action), ring: action == .stop ? garage.progress?.ring : nil)
            }
        } else if needsSignIn || needsSettings {
            // Sign in / Open Settings in the row's key slot (F-106), spoken with the card.
            GrownKey(intent: HaSetupIntent(reconnect: fix.reconnect, kind: Self.kind)) {
                label(fixWord(fix))
            }
                .accessibilityLabel(fix.spokenLabel(card: widgetCardName(kindID: Self.kind)))
        }
    }

    /// After a command that didn't go through, the retry key takes the same amber as the "Try again" key.
    private func label(_ text: String, ring: ClosedRange<Date>? = nil) -> some View {
        let retry = (garage.commandNotice != nil || garage.held != nil) && (garage.action != nil || garage.held?.key == .checkAgain)
        return AlarmCompactDoorLabel(text: text, ink: retry ? Color(argb: look.heat) : ink,
                                     fill: Color(argb: look.chip), layout: layout, ring: ring)
    }

    /// "Open Settings", or "Settings" where the whole phrase would leave the row's shortest line no room.
    private func fixWord(_ fix: PanelAction) -> String {
        alarmFixWord(fix, rowWidth: rowWidth, layout: layout, shortestStatus: alarmGarageStatusLines(garage).last ?? "")
    }

    /// "Check again", or "Check" where the whole phrase would leave the row's shortest line no room.
    private var checkAgainWord: String {
        alarmDoorKeyWord(widgetCheckAgain, short: widgetCheckShort, rowWidth: rowWidth, layout: layout,
                         shortestStatus: alarmGarageStatusLines(garage).last ?? "")
    }

    /// A held "Didn't open"'s key reads Try again: the same Open, exactly once (the row's action
    /// still equals it, or the held line would have given the key back).
    private func keyWord(_ action: DoorAction) -> String {
        garage.held?.key == .tryAgain ? widgetTryAgain : action.label
    }
}
