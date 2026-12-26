import SwiftUI

private struct DrawsKeysOnlyKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True on a card of sample data on the Home Screen: the one iOS draws while a widget loads, and the widget gallery's
    /// picture. Its keys and links look as on a real card but are only their labels, so a tap lands on the widget's catcher
    /// (`WidgetTapCatcher`) and does nothing. As keys they would command a light or script of the home with a sample's id (QA-474).
    var drawsKeysOnly: Bool {
        get { self[DrawsKeysOnlyKey.self] }
        set { self[DrawsKeysOnlyKey.self] = newValue }
    }
}
