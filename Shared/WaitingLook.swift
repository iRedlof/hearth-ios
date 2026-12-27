import SwiftUI

extension View {
    /// iOS's waiting look on a widget's text from a tap until the fresh reading lands, with the widget's own catcher
    /// (`catcher`) over it, so that a tap there reaches no key.
    /// Only for content that holds no control. `isOn` false: neither, as in the Live Activity.
    @ViewBuilder func waitingLook<Catcher: View>(_ isOn: Bool = true, catcher: () -> Catcher) -> some View {
        if isOn { invalidatableContent().overlay { catcher() } } else { self }
    }
}
