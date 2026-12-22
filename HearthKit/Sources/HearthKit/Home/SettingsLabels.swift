import Foundation

/// Settings labels that say what they do (F-104, QA-103, the mirror of Android QA-93).
public enum SettingsLabelText {
    /// The widget page's row that opens the how-to sheet (an app can't remove a widget itself).
    public static let howToRemoveWidget = "How to remove from home screen"
}

/// Where Goodnight's "Add Alarm" goes (QA-103 APP-GOODNIGHT-ADDALARM): the Alarm widget's page,
/// where its alarm panel is chosen, once Home Assistant is connected; else the Home Assistant page
/// to connect first. As a widget's own setup key routes (`widgetSetupDestination`).
public func goodnightAddAlarmDestination(haConnected: Bool) -> WidgetSetupDestination {
    widgetSetupDestination(kindID: HomeWidgetKind.alarm.widgetKitKind, haConnected: haConnected, reconnect: false)
}
