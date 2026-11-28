import SwiftUI

// MARK: - InkButtonStyle

/// The primary action: an ink capsule. `.small` is the same button at the in-row height, for a
/// primary action that sits inside a row, a card or a banner.
public struct InkButtonStyle: ButtonStyle {
    public enum Size: Sendable {
        case regular, small

        var height: CGFloat { self == .regular ? HearthMetrics.buttonH : HearthMetrics.buttonHSmall }
        var sidePadding: CGFloat { self == .regular ? 20 : 16 }
    }

    public static let height: CGFloat = HearthMetrics.buttonH
    public static let smallHeight: CGFloat = HearthMetrics.buttonHSmall

    private let size: Size

    public init(size: Size = .regular) { self.size = size }

    public func makeBody(configuration: Configuration) -> some View {
        InkButtonView(configuration: configuration, size: size)
    }

    private struct InkButtonView: View {
        let configuration: Configuration
        let size: Size
        @Environment(\.colorScheme) var colorScheme
        @Environment(\.isEnabled) var isEnabled

        var body: some View {
            configuration.label
                .font(HearthFont.button.font)
                .foregroundStyle(HearthColor.onAccent(colorScheme))
                .padding(.horizontal, size.sidePadding)
                .frame(minHeight: size.height)
                .background(
                    Capsule()
                        .fill(HearthColor.accent(colorScheme))
                )
                .contentShape(hearthTapShape(drawnHeight: size.height))
                .opacity(configuration.isPressed ? 0.7 : (isEnabled ? 1.0 : 0.45))
                .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
                .animation(HearthMotion.press, value: configuration.isPressed)
        }
    }
}

// MARK: - DestructiveButtonStyle

/// An action that removes or signs out: red words, no fill, a full tap target. The confirmation
/// that follows carries the weight, so the button itself stays quiet.
public struct DestructiveButtonStyle: ButtonStyle {
    public static let height: CGFloat = HearthMetrics.minTapTarget

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        DestructiveButtonView(configuration: configuration)
    }

    private struct DestructiveButtonView: View {
        let configuration: Configuration
        @Environment(\.colorScheme) var colorScheme

        var body: some View {
            configuration.label
                .font(HearthFont.button.font)
                .foregroundStyle(HearthColor.red(colorScheme))
                .padding(.horizontal, 20)
                .frame(minHeight: DestructiveButtonStyle.height)
                .contentShape(Rectangle())
                .opacity(configuration.isPressed ? 0.6 : 1.0)
                .animation(HearthMotion.press, value: configuration.isPressed)
        }
    }
}

// MARK: - InlineRowButtonStyle

public struct InlineRowButtonStyle: ButtonStyle {
    public static let height: CGFloat = HearthMetrics.buttonHSmall

    public init() {}

    public func makeBody(configuration: Configuration) -> some View {
        InlineRowButtonView(configuration: configuration)
    }

    private struct InlineRowButtonView: View {
        let configuration: Configuration
        @Environment(\.colorScheme) var colorScheme
        @Environment(\.isEnabled) var isEnabled

        var body: some View {
            configuration.label
                .font(HearthFont.button.font)
                .foregroundStyle(HearthColor.ink(colorScheme))
                .padding(.horizontal, 16)
                .frame(minHeight: InlineRowButtonStyle.height)
                .background(
                    Capsule()
                        .fill(HearthColor.tint(colorScheme))
                )
                .contentShape(hearthTapShape(drawnHeight: InlineRowButtonStyle.height))
                .opacity(configuration.isPressed ? 0.7 : (isEnabled ? 1.0 : 0.45))
                .scaleEffect(configuration.isPressed ? 0.98 : 1.0)
                .animation(HearthMotion.press, value: configuration.isPressed)
        }
    }
}

// MARK: - Tap target

/// How far a button's tap area reaches past what is drawn, so a 32 or 40 pt capsule is still a
/// full `minTapTarget` to tap.
func hearthTapOutset(drawnHeight: CGFloat) -> CGFloat {
    max(0, (HearthMetrics.minTapTarget - drawnHeight) / 2)
}

private func hearthTapShape(drawnHeight: CGFloat) -> some Shape {
    Rectangle().inset(by: -hearthTapOutset(drawnHeight: drawnHeight))
}

// MARK: - View Extensions

extension View {
    public func hearthInk() -> some View {
        buttonStyle(InkButtonStyle())
    }

    /// The primary action at the in-row height: inside a row, a card or a banner.
    public func hearthInkSmall() -> some View {
        buttonStyle(InkButtonStyle(size: .small))
    }

    public func hearthInline() -> some View {
        buttonStyle(InlineRowButtonStyle())
    }

    public func hearthDestructive() -> some View {
        buttonStyle(DestructiveButtonStyle())
    }
}

// MARK: - Preview

#Preview("Light Mode") {
    VStack(spacing: 24) {
        Button("Add to Home Screen") {}
            .hearthInk()

        Button("Test now") {}
            .hearthInline()
    }
    .padding()
    .frame(maxWidth: 400)
    .preferredColorScheme(.light)
}

#Preview("Dark Mode") {
    VStack(spacing: 24) {
        Button("Add to Home Screen") {}
            .hearthInk()

        Button("Test now") {}
            .hearthInline()
    }
    .padding()
    .frame(maxWidth: 400)
    .preferredColorScheme(.dark)
}
