import SwiftUI

extension View {
    /// iOS's waiting look on a widget's text from a tap until the fresh reading lands, with the widget's own catcher
    /// (`catcher`) over it. The look alone takes the touch from the catcher under the card, and iOS then gives the tap to
    /// a key up to about 6 pt away: a tap on the Alarm card's stamp unlocked the front door, one on the Lights card's
    /// switched a light (tapped on the Simulator, 2026-12-23; `allowsHitTesting(false)` doesn't help there).
    /// Only for content that holds no control. `isOn` false: neither, as in the app and in the Live Activity.
    @ViewBuilder func waitingLook<Catcher: View>(_ isOn: Bool = true, catcher: () -> Catcher) -> some View {
        if isOn { invalidatableContent().overlay { catcher() } } else { self }
    }
}
