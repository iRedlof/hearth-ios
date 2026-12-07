import SwiftUI
import HearthKit

/// First-run Get-started card shown until Home Assistant is connected AND at least one widget is configured.
/// Two steps, each one row with its key at the right end and a hairline between them (Android's card):
/// the step still to do has a filled badge, a done step a green check and a green helper line.
struct GetStartedCard: View {
    private let haConnected: Bool
    private let hasWidget: Bool
    private let onConnect: () -> Void
    private let onAddWidget: () -> Void

    @Environment(\.colorScheme) private var scheme

    private static let badgeSize: CGFloat = 28
    private static let stepSpacing: CGFloat = 14

    init(
        haConnected: Bool,
        hasWidget: Bool,
        onConnect: @escaping () -> Void,
        onAddWidget: @escaping () -> Void
    ) {
        self.haConnected = haConnected
        self.hasWidget = hasWidget
        self.onConnect = onConnect
        self.onAddWidget = onAddWidget
    }

    /// The first step not done yet: its badge is the filled one.
    private var currentStep: Int? { !haConnected ? 1 : (!hasWidget ? 2 : nil) }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Get started")
                    .font(HearthFont.cardHeading.font.weight(.medium))
                    .foregroundStyle(HearthColor.ink(scheme))

                Text("2 steps · this card goes away when you finish")
                    .font(HearthFont.subtitle.font)
                    .foregroundStyle(HearthColor.sub(scheme))
            }

            VStack(alignment: .leading, spacing: 0) {
                step(1, done: haConnected, title: "Connect Home Assistant",
                     helper: "Your alarm, heat, lights and car",
                     key: haConnected ? nil : ("Connect", onConnect))
                Rectangle()
                    .fill(HearthColor.line(scheme))
                    .frame(height: 1)
                    .padding(.leading, Self.badgeSize + Self.stepSpacing)
                step(2, done: hasWidget, title: "Add your first widget",
                     helper: "Pick one of \(HomeWidgetKind.allCases.count) for your home screen",
                     key: haConnected && !hasWidget ? ("Add", onAddWidget) : nil)
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HearthColor.card(scheme))
        .clipShape(RoundedRectangle(cornerRadius: HearthMetrics.groupRadius, style: .continuous))
        .padding(.horizontal, HearthMetrics.groupInset)
    }

    private func step(_ number: Int, done: Bool, title: String, helper: String,
                      key: (title: String, action: () -> Void)?) -> some View {
        HStack(spacing: Self.stepSpacing) {
            stepIndicator(number: number, done: done)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(HearthFont.rowTitle.font.weight(.medium))
                    .foregroundStyle(HearthColor.ink(scheme))
                    .fixedSize(horizontal: false, vertical: true)
                Text(helper)
                    .font(HearthFont.subtitle.font)
                    .foregroundStyle(done ? HearthColor.green(scheme) : HearthColor.sub(scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }

            Spacer(minLength: 8)

            if let key {
                Button(key.title, action: key.action)
                    .hearthInkSmall()
            }
        }
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func stepIndicator(number: Int, done: Bool) -> some View {
        let current = currentStep == number
        ZStack {
            Circle()
                .fill(done ? HearthColor.green(scheme) : (current ? HearthColor.ink(scheme) : HearthColor.tint(scheme)))
                .frame(width: Self.badgeSize, height: Self.badgeSize)

            if done {
                Image(systemName: "checkmark")
                    .font(HearthFont.callout.font.weight(.bold))
                    .foregroundStyle(HearthColor.onAccent(scheme))
            } else {
                Text("\(number)")
                    .font(HearthFont.subtitle.font.weight(current ? .semibold : .regular))
                    .foregroundStyle(current ? HearthColor.onAccent(scheme) : HearthColor.mute(scheme))
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Previews

#Preview("Step 1 incomplete — Light") {
    GetStartedCard(
        haConnected: false,
        hasWidget: false,
        onConnect: {},
        onAddWidget: {}
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(HearthColor.page(.light))
    .preferredColorScheme(.light)
}

#Preview("Step 1 incomplete — Dark") {
    GetStartedCard(
        haConnected: false,
        hasWidget: false,
        onConnect: {},
        onAddWidget: {}
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(HearthColor.page(.dark))
    .preferredColorScheme(.dark)
}

#Preview("Step 1 done — Light") {
    GetStartedCard(
        haConnected: true,
        hasWidget: false,
        onConnect: {},
        onAddWidget: {}
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(HearthColor.page(.light))
    .preferredColorScheme(.light)
}

#Preview("Step 1 done — Dark") {
    GetStartedCard(
        haConnected: true,
        hasWidget: false,
        onConnect: {},
        onAddWidget: {}
    )
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(HearthColor.page(.dark))
    .preferredColorScheme(.dark)
}
