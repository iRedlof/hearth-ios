import SwiftUI
import AppIntents
import HearthKit

private struct KeyTouchGrowthKey: EnvironmentKey {
    static let defaultValue = KeyTouchGrowth.none
}

extension EnvironmentValues {
    /// How far the keys inside may take taps around their drawing (`KeyTouchArea`); none unless a card
    /// planned it.
    var keyTouchGrowth: KeyTouchGrowth {
        get { self[KeyTouchGrowthKey.self] }
        set { self[KeyTouchGrowthKey.self] = newValue }
    }
}

/// A widget key whose touch area reaches past its drawing by the planned `keyTouchGrowth` (QA-177), with no
/// visible change: the label is padded and takes taps over all of it, and the same padding is taken back
/// outside the button, so everything around it is laid out as before. A view that clips to its shape must
/// not hold one: the clip would cut the area too.
struct GrownKey<Action: AppIntent, Label: View>: View {
    let intent: Action
    @ViewBuilder let label: () -> Label
    @Environment(\.keyTouchGrowth) private var growth

    init(intent: Action, @ViewBuilder label: @escaping () -> Label) {
        self.intent = intent; self.label = label
    }

    var body: some View {
        Button(intent: intent) {
            label().padding(insets(1)).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(insets(-1))
    }

    private func insets(_ sign: Double) -> EdgeInsets {
        EdgeInsets(top: sign * growth.top, leading: sign * growth.leading,
                   bottom: sign * growth.bottom, trailing: sign * growth.trailing)
    }
}
