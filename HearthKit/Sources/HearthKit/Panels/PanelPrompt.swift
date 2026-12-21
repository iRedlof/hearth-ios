import Foundation

/// The one button a body can offer when it has no items to show. Each opens Hearth through
/// `HaSetupIntent`, exactly as the flat cards' Connect / Open Settings buttons did.
public enum PanelAction: Sendable, Equatable {
    case connect, signIn, openSettings
    /// Nothing chosen yet: the key says what to choose ("Choose favourites") and opens the
    /// widget's own page (`widgetSetupDestination`).
    case choose(String)

    public var label: String {
        switch self {
        case .connect: "Connect"
        case .signIn: "Sign in"
        case .openSettings: "Open Settings"
        case .choose(let label): label
        }
    }

    /// Whether Hearth should open on signing in again rather than on Settings.
    public var reconnect: Bool { self == .signIn }

    /// F-106: a fix key, the one a card needs the person for (Sign in, Open Settings). It is drawn as
    /// Car's "Open Settings" and spoken with its card's name; Connect and Choose… keep their own look.
    public var isFix: Bool { self == .signIn || self == .openSettings }

    /// What VoiceOver says for the key (F-106): "Sign in to Alarm", "Open Quick actions settings";
    /// any other key, its own words.
    public func spokenLabel(card: String) -> String {
        switch self {
        case .signIn: "Sign in to \(card)"
        case .openSettings: "Open \(card) settings"
        case .connect, .choose: label
        }
    }
}

/// What a body shows in place of its items: one message, and a button when the person can act.
public struct PanelPrompt: Sendable, Equatable {
    public let message: String
    public let action: PanelAction?
    /// The message is already on the rail ("Connect Home Assistant"): the body shows only the key.
    public let keyOnly: Bool

    public init(message: String, action: PanelAction?, keyOnly: Bool = false) {
        self.message = message; self.action = action; self.keyOnly = keyOnly
    }
}

/// The prompt for a snapshot, or nil when the body shows its items.
///
/// A failed read keeps its last-known items on screen, unless the failure is one only the person
/// can fix (sign in again, a missing entity): then the way back into the app comes first. That holds
/// for a read that partly answered too (one chosen script gone, the others read): the card still
/// needs Settings, so it shows its fix key (F-106), never only a notice.
public func panelPrompt(state: TileSnapshotState, error: String?, hasItems: Bool,
                        choice: String, empty: String, chooseKey: String? = nil) -> PanelPrompt? {
    switch state {
    case .setup:
        return PanelPrompt(message: PanelCopy.connectHome, action: .connect, keyOnly: true)
    case .choose:
        return PanelPrompt(message: choice, action: chooseKey.map(PanelAction.choose) ?? .openSettings)
    case .loading:
        return PanelPrompt(message: PanelCopy.checking, action: nil)
    case .failed, .ready, .empty:
        if let fix = panelFixPrompt(error) { return fix }
        if state != .failed { return hasItems ? nil : PanelPrompt(message: empty, action: nil) }
        return hasItems ? nil : PanelPrompt(message: error ?? PanelCopy.couldNotRead, action: nil)
    }
}

/// The prompt for an error only the person can put right (F-106): the reason, and "Sign in" when it
/// is auth, otherwise "Open Settings". Nil for any other error (↻ reads again).
private func panelFixPrompt(_ error: String?) -> PanelPrompt? {
    guard let error, beaconNeedsSettings(error) else { return nil }
    return PanelPrompt(message: error, action: beaconNeedsSignIn(error) ? .signIn : .openSettings)
}

/// The line under the header while items are shown: why the read failed ("Can't reach Home
/// Assistant"). A prompt already carries its own message.
public func panelNotice(error: String?, prompt: PanelPrompt?) -> String? {
    prompt == nil ? error : nil
}
