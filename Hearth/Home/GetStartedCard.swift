import SwiftUI
import HearthKit

/// First-run Get started card: only the steps still to do (`getStartedSteps`), one row each with a
/// hairline between them (Android's card). The first row is the current step: the filled badge and
/// the only key, at its right end (F-104); a later step is listed, not tappable. Putting a widget
/// on the Home Screen is the person's to do (iOS doesn't let an app place one), so when that is
/// the current step its key opens the three-step how-to in place.
struct GetStartedCard: View {
    private let steps: [GetStartedStep]
    private let onStep: (GetStartedStep) -> Void

    @Environment(\.colorScheme) private var scheme
    #if DEBUG
    /// Render harness: `-getStartedHowTo` opens the widget how-to.
    @State private var showsHowTo = ProcessInfo.processInfo.arguments.contains("-getStartedHowTo")
    #else
    @State private var showsHowTo = false
    #endif

    private static let badgeSize: CGFloat = 28
    private static let stepSpacing: CGFloat = 14

    init(steps: [GetStartedStep], onStep: @escaping (GetStartedStep) -> Void) {
        self.steps = steps
        self.onStep = onStep
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(GetStartedText.title)
                    .font(HearthFont.cardHeading.font.weight(.medium))
                    .foregroundStyle(HearthColor.ink(scheme))
                Text(GetStartedText.header(steps.count))
                    .font(HearthFont.subtitle.font)
                    .foregroundStyle(HearthColor.sub(scheme))
            }

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(getStartedRows(steps).enumerated()), id: \.offset) { index, state in
                    if index > 0 {
                        Rectangle()
                            .fill(HearthColor.line(scheme))
                            .frame(height: 1)
                            .padding(.leading, Self.badgeSize + Self.stepSpacing)
                    }
                    row(state)
                    if state.showsHowTo(expanded: showsHowTo) { howTo }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HearthColor.card(scheme))
        .clipShape(RoundedRectangle(cornerRadius: HearthMetrics.groupRadius, style: .continuous))
        .padding(.horizontal, HearthMetrics.groupInset)
    }

    /// One row, read by VoiceOver as one element: "Step 2 of 2, …, after step 1"; the current
    /// step's element is a button that does what its key does.
    private func row(_ state: GetStartedRowState) -> some View {
        let text = state.text
        let step = state.step
        let current = state.hasKey
        let keyTitle = step == .addWidget && showsHowTo ? "Hide" : text.button
        let act = { if step == .addWidget { showsHowTo.toggle() } else { onStep(step) } }
        return HStack(spacing: Self.stepSpacing) {
            badge(state.number, current: current)
            VStack(alignment: .leading, spacing: 2) {
                Text(text.title)
                    .font(HearthFont.rowTitle.font.weight(.medium))
                    .foregroundStyle(HearthColor.ink(scheme))
                    .fixedSize(horizontal: false, vertical: true)
                Text(text.helper)
                    .font(HearthFont.subtitle.font)
                    .foregroundStyle(HearthColor.sub(scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            // Only the current step has its key (F-104); a later one is listed, not tappable.
            if current {
                Button(keyTitle, action: act).hearthInkSmall()
            }
        }
        .padding(.vertical, 12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(state.accessibilityLabel)
        .modifier(GetStartedRowAction(title: current ? keyTitle : nil, action: act))
    }

    /// iOS's own steps for adding a widget, in the order they happen.
    private var howTo: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(Self.howToLines.enumerated()), id: \.offset) { index, line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("\(index + 1).").monospacedDigit()
                    Text(line).fixedSize(horizontal: false, vertical: true)
                }
                .font(HearthFont.subtitle.font)
                .foregroundStyle(HearthColor.sub(scheme))
            }
        }
        .padding(.leading, Self.badgeSize + Self.stepSpacing)
        .padding(.bottom, 12)
    }

    static let howToLines = [
        "Go to your Home Screen and touch and hold an empty spot",
        "Tap Edit, then Add Widget",
        "Search for Hearth, pick a widget and tap Add Widget",
    ]

    private func badge(_ number: Int, current: Bool) -> some View {
        ZStack {
            Circle()
                .fill(current ? HearthColor.ink(scheme) : HearthColor.tint(scheme))
                .frame(width: Self.badgeSize, height: Self.badgeSize)
            Text("\(number)")
                .font(HearthFont.subtitle.font.weight(current ? .semibold : .regular))
                .foregroundStyle(current ? HearthColor.onAccent(scheme) : HearthColor.mute(scheme))
        }
        .accessibilityHidden(true)
    }
}

/// The current step's row, as one VoiceOver element, acts as its key; a later step's has no action.
private struct GetStartedRowAction: ViewModifier {
    let title: String?
    let action: () -> Void

    func body(content: Content) -> some View {
        if let title {
            content
                .accessibilityAddTraits(.isButton)
                .accessibilityHint(title)
                .accessibilityAction(.default) { action() }
        } else {
            content
        }
    }
}

// MARK: - Previews

#Preview("After sign-in — Dark") {
    GetStartedCard(steps: [.chooseDevices([.garage]), .addWidget], onStep: { _ in })
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HearthColor.page(.dark))
        .preferredColorScheme(.dark)
}

#Preview("Not connected — Light") {
    GetStartedCard(steps: [.connectHomeAssistant, .addWidget], onStep: { _ in })
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HearthColor.page(.light))
        .preferredColorScheme(.light)
}
