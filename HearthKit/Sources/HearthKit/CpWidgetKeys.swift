import Foundation

/// What one key of the ChargePoint widget does when tapped, as Android's widget wires it
/// (`ChargePointWidget` keys and `cpConfirmAction`). An iPhone widget can't show a dialog, so a key
/// Android confirms opens Hearth on the matching sheet (`hearth://chargepoint/<kind>`).
public enum CpKeyRoute: Equatable, Sendable {
    /// Hearth's confirm or picker sheet for the key (`CpConfirmRequest`).
    case confirm(URL)
    /// Sent at once, as on Android: ChargePoint's own question answered on the card.
    case command(String)
    /// ChargePoint's own app (`chargepoint://`, by way of Hearth).
    case openApp
    /// The header's own reload, as a key.
    case checkAgain
    /// The phone's ChargePoint sign-in.
    case signIn
    /// The phone's location setup.
    case location
    /// Brain mode: the Hearth Brain page in Home Assistant, where its sign-in and location live.
    case brainPage
    /// Hearth itself, where Home Assistant's sign-in lives (`hearth://home`).
    case openHearth
    /// Drawn, but not a control (dimmed while a command runs, or with nothing to act on).
    case off
}

/// The two keys Android sends without asking: its answer to ChargePoint's "Still need to charge?".
let cpDirectCommands: Set<String> = ["still", "done"]

/// The keys Android confirms first, by the sheet each opens.
let cpConfirmedCommands: [String: CpConfirmKind] = [
    "accept": .accept, "snooze": .snooze, "leave": .leave, "unsnooze": .unsnooze, "rejoin": .unsnooze, "stop": .stop,
]

/// Opens Hearth on Home (the link Hearth itself takes no further).
public let cpHearthHomeLink = URL(string: "hearth://home")!

public extension CpSnapshot {
    /// A brain card's keys carry Hearth Brain's origin; the phone's never do.
    var inBrainMode: Bool { brainOrigin != nil }
}

/// A key in the card's key row. `origin` is the encoded origin the keys send (empty: none).
/// While a command runs only Open app takes a tap (Android `cpKeyTappable`); a failed check never
/// turns a key off by itself: the runtime's own origin check refuses a tap on a changed card.
public func cpKeyRoute(_ command: String, in snap: CpSnapshot, origin: String) -> CpKeyRoute {
    if command == "open" { return .openApp }
    if snap.working { return .off }
    if command == cpCheckAgainCommand { return .checkAgain }
    guard !origin.isEmpty, snap.brainKeyIsLive(command) else { return .off }
    if cpDirectCommands.contains(command) { return .command(command) }
    guard let kind = cpConfirmedCommands[command] else { return .off }
    return confirm(kind, origin: origin, charger: snap.goTo)
}

/// The card's primary key when it has no key row: Join, Sign in, Choose location, Open app.
public func cpPrimaryKeyRoute(_ snap: CpSnapshot, origin: String) -> CpKeyRoute {
    if snap.bigAnswer == "Set up" { return snap.inBrainMode ? .brainPage : .location }
    switch snap.actionLabel {
    case cpBrainPageActionLabel: return .brainPage
    case CpBrainNotice.openHearth: return .openHearth
    case "Open": return .openApp
    case "Sign in": return snap.inBrainMode ? .brainPage : .signIn
    case "Join": return snap.working || origin.isEmpty ? .off : confirm(.join, origin: origin)
    default: return .off
    }
}

/// "Join + Auto" beside Join: the Auto pill's own "Start auto-run?" sheet.
public func cpJoinAutoKeyRoute(_ snap: CpSnapshot, origin: String) -> CpKeyRoute {
    snap.working || origin.isEmpty ? .off : confirm(.auto, origin: origin, autoMode: .join)
}

/// The Auto pill: Android's "Start / Resume / Stop auto-run?" sheet, or sign-in when that is what
/// Auto waits for (the Hearth Brain page in brain mode).
public func cpAutoPillRoute(_ snap: CpSnapshot, origin: String) -> CpKeyRoute {
    switch snap.autoControl {
    case .disabled: return .off
    case .signin: return snap.inBrainMode ? .brainPage : .signIn
    case .stop, .resume, .join:
        guard !origin.isEmpty, !(snap.working && !snap.autoOn) else { return .off }
        let mode: CpDesiredAutoAction = snap.autoControl == .stop ? .pause : snap.autoControl == .join ? .join : .resume
        return confirm(.auto, origin: origin, autoMode: mode)
    }
}

private func confirm(_ kind: CpConfirmKind, origin: String, autoMode: CpDesiredAutoAction? = nil,
                     charger: String? = nil) -> CpKeyRoute {
    // A name too long to carry is left out: the sheet then says "the charger".
    let named = charger.flatMap { $0.count <= CpConfirmRequest.maximumChargerLength ? $0 : nil }
    guard let url = CpConfirmRequest(kind: kind, origin: origin, autoMode: autoMode, charger: named)?.url else { return .off }
    return .confirm(url)
}
