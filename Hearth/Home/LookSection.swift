import SwiftUI
import HearthKit

/// The "Look" section of the iOS Home dashboard.
/// Single row for Card style: the All-cards style in a few words underneath and its swatch before
/// the chevron (Android `HomeScreen.kt:91-93`).
struct LookSection: View {
    private let style: CardStyle
    private let onTap: (HomeRoute) -> Void

    init(style: CardStyle, onTap: @escaping (HomeRoute) -> Void) {
        self.style = style
        self.onTap = onTap
    }

    var body: some View {
        HearthGroup("Look") {
            Button {
                onTap(.cardStyle(nil))
            } label: {
                HearthRow(
                    icon: "paintpalette.fill",
                    hue: .neutral,
                    title: "Card style",
                    subtitle: cardStyleRowSummary(style)
                ) {
                    HStack(spacing: HearthMetrics.mediumPadding) {
                        CardStyleSwatch(background: style.background)
                        HearthChevron()
                    }
                }
            }
            .buttonStyle(.plain)
        }
    }
}

/// The All-cards background as a small two-tone pill: the status rail colours for Status, the
/// colour's gradient ends for a colour, black for Black.
private struct CardStyleSwatch: View {
    let background: CardBackground

    private var tones: (UInt32, UInt32) {
        switch background {
        case .status: (BeaconTone.mint.fillARGB, BeaconSurfaceColors.graphiteARGB)
        case .colour(let colour): (colour.topARGB, colour.bottomARGB)
        case .black: (Self.blackTop, Self.blackBottom)
        }
    }

    private static let blackTop: UInt32 = 0xFF2A2A2A
    private static let blackBottom: UInt32 = 0xFF000000
    private static let size = CGSize(width: 30, height: 16)

    var body: some View {
        HStack(spacing: 0) {
            Color(argb: tones.0)
            Color(argb: tones.1)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipShape(Capsule())
        .accessibilityHidden(true)
    }
}

// MARK: - Previews

#Preview("Look — Light") {
    LookSection(style: .default, onTap: { _ in })
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HearthColor.page(.light))
        .preferredColorScheme(.light)
}

#Preview("Look — Dark") {
    LookSection(style: .default, onTap: { _ in })
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HearthColor.page(.dark))
        .preferredColorScheme(.dark)
}
