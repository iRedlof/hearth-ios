import Foundation

/// The fixed parts every widget card shares, in points: the body's insets, the gap between its
/// sections, a key, the reload button. All nine cards draw with these (`PanelMetrics` in the
/// views), and the layouts that are planned in points (the Alarm card's door rows) count with the
/// same numbers, so a card cannot drift from the others.
public enum PanelLayout {
    public static let bodyTopPadding = 9.0
    public static let bodyBottomPadding = 6.0
    /// Between the header and what is under it, and between that and the keys.
    public static let sectionGap = 5.0
    /// Above and below a well that is centred between the header and the keys.
    public static let middlePadding = 8.0
    /// A key at the bottom of a body: Connect, Arm home, Open Tesla, Join, a Mode chip.
    public static let keyHeight = 34.0
    /// The round reload button in every header.
    public static let reloadButtonSize = 26.0
    /// A card lower than this is the small iPhones' medium widget (155pt against 170pt): the
    /// rails that list readings (Thermostat, Car) tighten their rows to keep all of them.
    public static let compactHeight = 165.0
}

/// The one key a card offers when only the person can put it right: sign in again when the
/// session ended, connect when nothing is set up, otherwise Settings (a missing entity).
/// A setup card's key: sign in again when signed out; once Home Assistant is connected, what to
/// choose ("Choose alarm"; Android has no copy of its own for this case); else Connect.
public func widgetSetupAction(needsSignIn: Bool, haConnected: Bool, choose: String) -> PanelAction {
    if needsSignIn { return .signIn }
    return haConnected ? .choose(choose) : .connect
}

public func panelRecoveryAction(setup: Bool, needsSignIn: Bool) -> PanelAction {
    if needsSignIn { return .signIn }
    return setup ? .connect : .openSettings
}

/// QA-95 / F-106: the compact Thermostat's key when its card needs the person: Connect before
/// Home Assistant is, Sign in or Open Settings for a fix; nil when nothing is to fix. Its message
/// card said "Tap to connect" and had no key at all.
public func compactThermostatSetupAction(_ snap: ThermostatSnapshot) -> PanelAction? {
    if snap.setup { return .connect }
    return snap.needsSettings ? panelRecoveryAction(setup: false, needsSignIn: snap.needsSignIn) : nil
}

/// The key Car's readable summary (the accessibility sizes) draws in place of Open Tesla: Connect
/// before Home Assistant is set up (as the card's own prompt), Sign in or Open Settings for a fix
/// (F-106); nil when nothing needs the person.
public func carSummaryFixAction(_ snap: CarSnapshot) -> PanelAction? {
    guard snap.needsSettings else { return nil }
    return snap.needsSetup ? .connect : panelRecoveryAction(setup: false, needsSignIn: snap.needsSignIn)
}

/// F-109e: Car's readable summary keeps its title row (the state word) only when the word, the
/// Readings link and the keys all fit the card's height as drawn.
public func carSummaryTitleRowFits(height: CGFloat, padding: CGFloat, gap: CGFloat,
                                   title: CGFloat, link: CGFloat, keys: CGFloat) -> Bool {
    2 * padding + title + gap + link + gap + keys <= height
}

/// The size steps the Readings link's words take when the state word joins them ("Open · Readings").
public let carSummaryLinkScales: [CGFloat] = [1, 0.85, 0.7]

/// The largest step at which `label` fits `width` (`measure`: its width at a step); else the last.
public func carSummaryLinkScale(_ label: String, width: CGFloat, measure: (String, CGFloat) -> CGFloat) -> CGFloat {
    carSummaryLinkScales.first { measure(label, $0) <= width } ?? carSummaryLinkScales.last ?? 1
}
