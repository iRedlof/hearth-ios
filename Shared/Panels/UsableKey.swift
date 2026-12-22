import SwiftUI
import AppIntents

/// A widget key that can be unusable for now: − / + at the thermostat's limit or on an old reading, the Lights pager
/// at either end. While it is, it is only its label, dimmed by `dimmed`: no control, so a tap on it reaches the
/// widget's catcher (`WidgetTapCatcher`) and nothing happens. A `.disabled` Button instead keeps the tap from the
/// catcher without an action of its own, and iOS then opens Hearth (QA-223).
///
/// A usable key takes taps in its planned area (`GrownKey`); an unusable one has no area of its own.
/// The caller gives the spoken label, which says "unavailable" while it is; VoiceOver reads it as text, not as a button.
struct UsableKey<Action: AppIntent, Label: View>: View {
    let intent: Action
    let enabled: Bool
    /// The label's opacity while the key can't be used.
    let dimmed: Double
    @ViewBuilder let label: () -> Label

    var body: some View {
        if enabled {
            GrownKey(intent: intent, label: label)
        } else {
            label().opacity(dimmed)
                .accessibilityElement(children: .ignore).accessibilityAddTraits(.isStaticText)
        }
    }
}
