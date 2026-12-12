import Foundation

/// Settings' Auto-waitlist row, on both Settings pages (the phone's own ChargePoint page and the
/// Hearth Brain account rows). A Settings switch never joins the waitlist: Join and Auto-run are
/// asked for on the ChargePoint card, behind its confirm step. Not in line with
/// Auto off, the row is words only. Android's Settings switch is the same: a preference that
/// never joins (`ChargePointRepository.setAutoEnabled`); joining is the card's Join step, "Auto-run".
public enum CpSettingsAutoRow: Equatable, Sendable {
    /// A switch: on arms Auto for the place in line, off disarms it.
    case toggle(on: Bool)
    /// Not in line, Auto off: nothing to switch. Auto turns on when you join with Auto-run.
    case joinFirst

    /// Auto that is on can always be turned off; off, only a place in line can be armed.
    public init(autoOn: Bool, inLine: Bool) {
        self = autoOn || inLine ? .toggle(on: autoOn) : .joinFirst
    }

    /// What a flip of the switch asks for: on in line resumes Auto, off pauses it. Never `.join`:
    /// on while not in line asks for nothing.
    public static func desired(on: Bool, inLine: Bool) -> CpDesiredAutoAction? {
        guard on else { return .pause }
        return inLine ? .resume : nil
    }

    /// Whether a Settings edit may ask for `desired`: never a join.
    public static func allows(_ desired: CpDesiredAutoAction) -> Bool { desired != .join }
}

/// Settings' words for the Auto-waitlist row and its alerts. They name the Join step's orange key,
/// "Auto-run" (`cpConfirmContent`), in Android's words (hearth#43).
public enum CpSettingsAutoText {
    /// The row while there is nothing to switch.
    public static let joinFirst = "Off · Turns on when you join: choose “Auto-run” on the ChargePoint card"
    /// The row's switch.
    public static let toggleSubtitle = "When you choose “Auto-run” on the ChargePoint card, Hearth takes the plug, snoozes once, then tells you to drive"
    /// The footnote under the alerts sent only while Auto runs.
    public static let alertsWhileAutoRuns = "Only when you chose “Auto-run” on the ChargePoint card."
}
