import Foundation

/// Where a widget's setup key opens Hearth.
public enum WidgetSetupDestination: Sendable, Equatable {
    /// The widget's own page, where its devices are chosen (Uses).
    case widgetPage(HomeWidgetKind)
    /// The Home Assistant page: connect first.
    case homeAssistant
    /// Sign in to Home Assistant again.
    case signIn
}

/// The page a widget's setup key ("Choose favourites", "Connect", "Choose a door in Settings")
/// opens. Signed out: sign in again. Not connected: the Home Assistant page. Connected: the
/// widget's own page, as Android's keys open that widget's Settings scope. `kindID` is the
/// WidgetKit kind; none (a key drawn by an older widget) keeps the Home Assistant page.
public func widgetSetupDestination(kindID: String?, haConnected: Bool, reconnect: Bool) -> WidgetSetupDestination {
    if reconnect { return .signIn }
    guard haConnected, let kindID, let kind = HomeWidgetKind(widgetKitKind: kindID) else { return .homeAssistant }
    return .widgetPage(kind)
}
