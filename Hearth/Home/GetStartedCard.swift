import SwiftUI
import HearthKit

/// First-run Get started card: only the steps still to do (`getStartedSteps`), each one row with its
/// key at the right end and a hairline between them (Android's card). The first row is the next
/// step, with the filled badge. Putting a widget on the Home Screen is the person's to do (iOS
/// doesn't let an app place one), so its key opens the two-line how-to in place.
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
                ForEach(Array(steps.enumerated()), id: \.offset) { index, step in
                    if index > 0 {
                        Rectangle()
                            .fill(HearthColor.line(scheme))
                            .frame(height: 1)
                            .padding(.leading, Self.badgeSize + Self.stepSpacing)
                    }
                    row(index + 1, step, current: getStartedRowHasKey(index: index))
                    if step == .addWidget && showsHowTo { howTo }
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HearthColor.card(scheme))
        .clipShape(RoundedRectangle(cornerRadius: HearthMetrics.groupRadius, style: .continuous))
        .padding(.horizontal, HearthMetrics.groupInset)
    }

    private func row(_ number: Int, _ step: GetStartedStep, current: Bool) -> some View {
        let text = GetStartedText.row(step)
        return HStack(spacing: Self.stepSpacing) {
            badge(number, current: current)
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
                Button(step == .addWidget && showsHowTo ? "Hide" : text.button) {
                    if step == .addWidget { showsHowTo.toggle() } else { onStep(step) }
                }
                .hearthInkSmall()
            }
        }
        .padding(.vertical, 12)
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
