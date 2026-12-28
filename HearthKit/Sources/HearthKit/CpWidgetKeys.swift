import Foundation

/// What one key of the ChargePoint widget does when tapped, as Android's widget wires it
/// (`ChargePointWidget` keys and `cpConfirmAction`). A key Android confirms asks in the widget
/// itself: its first tap opens the key's confirm or choice step there (`CpPendingConfirm`), never
/// the app.
public enum CpKeyRoute: Equatable, Sendable {
    /// The key's confirm or choice step, in Android's words, bound to the origin it was drawn with.
    case confirm(CpConfirmRequest)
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
    /// Where this Hearth is updated: TestFlight, else Hearth's TestFlight link (`cpUpdateHearthLink`, QA-105).
    case updateHearth
    /// Every charger is excluded (brain 0.3.9): Settings › ChargePoint › Excluded chargers
    /// (`cpExcludedChargersLink`).
    case excludedChargers
    /// Drawn, but not a control (dimmed while a command runs, or with nothing to act on).
    case off
}

/// The key sent without asking: Keep charging, ChargePoint's "Still need to charge?" answered yes
/// (F-105 Q6: not destructive). I'm done always asks first (F-85, QA-110), unlike Android's.
let cpDirectCommands: Set<String> = ["still"]

/// The keys that ask first, by the sheet each opens.
let cpConfirmedCommands: [String: CpConfirmKind] = [
    "accept": .accept, "snooze": .snooze, "leave": .leave, "unsnooze": .unsnooze, "rejoin": .unsnooze, "stop": .stop,
    "done": .done,
]

/// Whether the first tap on a key that carries its own command sends it (`CpCommandIntent`). A card
/// stays on the Home Screen until it is drawn again, so its keys may be an earlier Hearth's. I'm done
/// always asks first (QA-707), and only on a card drawn with its question: such a tap draws the card
/// again, whose own key asks. Every other command goes on as it was drawn.
public func cpDrawnCommandSends(_ command: String) -> Bool { command != "done" }

/// Opens Hearth on Home (the link Hearth itself takes no further).
public let cpHearthHomeLink = URL(string: "hearth://home")!

/// "Update Hearth" (QA-105, F-105 Q10): Hearth hands it on to TestFlight, else Hearth's TestFlight link
/// (`hearthUpdateTargets`). A widget's link always opens Hearth first; never the ChargePoint app.
public let cpUpdateHearthLink = URL(string: "hearth://update")!

/// Whether `url` is exactly `cpUpdateHearthLink`.
public func cpIsUpdateHearthLink(_ url: URL) -> Bool { url.absoluteString == cpUpdateHearthLink.absoluteString }

/// Opens Settings › ChargePoint › Excluded chargers: the zero-included card's key (brain 0.3.9).
public let cpExcludedChargersLink = URL(string: "hearth://chargepoint-excluded")!

/// Whether `url` is exactly `cpExcludedChargersLink`.
public func cpIsExcludedChargersLink(_ url: URL) -> Bool { url.absoluteString == cpExcludedChargersLink.absoluteString }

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
    return confirm(kind, origin: origin)
}

/// The card's primary key when it has no key row: Join, Sign in, Choose location, Open app.
/// `brainMode`: Hearth Brain runs ChargePoint here (the App Group verdict, not the card's origin),
/// so sign-in and location are the Hearth Brain page's, never the phone's own.
public func cpPrimaryKeyRoute(_ snap: CpSnapshot, origin: String, brainMode: Bool) -> CpKeyRoute {
    if snap.bigAnswer == "Set up" { return brainMode ? .brainPage : .location }
    // Every charger excluded: never a Join that would send none, but the page that fixes it.
    if snap.zeroIncluded == true { return .excludedChargers }
    switch snap.actionLabel {
    case cpExcludedChargersActionLabel: return .excludedChargers
    case cpBrainPageActionLabel: return .brainPage
    case CpBrainNotice.openHearth: return .openHearth
    case CpBrainNotice.updateHearthLabel: return .updateHearth
    case "Open": return .openApp
    case "Sign in": return brainMode ? .brainPage : .signIn
    case "Join": return snap.working || origin.isEmpty ? .off : confirm(.join, origin: origin)
    default: return .off
    }
}

/// "Join + Auto" beside Join: the Auto pill's own "Start auto-run?" step.
public func cpJoinAutoKeyRoute(_ snap: CpSnapshot, origin: String) -> CpKeyRoute {
    snap.working || origin.isEmpty ? .off : confirm(.auto, origin: origin, autoMode: .join)
}

/// The Auto pill: Android's "Start / Resume / Stop auto-run?" sheet, or sign-in when that is what
/// Auto waits for (the Hearth Brain page in brain mode, as `cpPrimaryKeyRoute` decides it).
public func cpAutoPillRoute(_ snap: CpSnapshot, origin: String, brainMode: Bool) -> CpKeyRoute {
    switch snap.autoControl {
    case .disabled: return .off
    case .signin: return brainMode ? .brainPage : .signIn
    case .stop, .resume, .join:
        guard !origin.isEmpty, !(snap.working && !snap.autoOn) else { return .off }
        let mode: CpDesiredAutoAction = snap.autoControl == .stop ? .pause : snap.autoControl == .join ? .join : .resume
        return confirm(.auto, origin: origin, autoMode: mode)
    }
}

private func confirm(_ kind: CpConfirmKind, origin: String, autoMode: CpDesiredAutoAction? = nil) -> CpKeyRoute {
    guard let request = CpConfirmRequest(kind: kind, origin: origin, autoMode: autoMode) else { return .off }
    return .confirm(request)
}
