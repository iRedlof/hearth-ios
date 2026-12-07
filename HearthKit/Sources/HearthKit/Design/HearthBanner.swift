import SwiftUI

/// The one banner for "this needs you": an amber card with an icon, what is wrong, what it means
/// and, when there is something to do, one small ink button. At the largest text sizes the button
/// drops under the words.
public struct HearthBanner: View {
    private let icon: String
    private let title: String
    private let detail: String?
    private let actionTitle: String?
    private let action: (() -> Void)?
    /// The icon in an amber tile, like the row icons (the Home sign-in banner, as on Android).
    private let tiled: Bool
    /// The detail in amber (what is paused). A settings sheet's warning keeps it in the secondary
    /// grey: amber is for the icon and the fill.
    private let detailWarn: Bool

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    public init(icon: String, title: String, detail: String? = nil,
                actionTitle: String? = nil, detailWarn: Bool = true, tiled: Bool = false,
                action: (() -> Void)? = nil) {
        self.tiled = tiled
        self.detailWarn = detailWarn
        self.icon = icon
        self.title = title
        self.detail = detail
        self.actionTitle = actionTitle
        self.action = action
    }

    public var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: HearthMetrics.mediumPadding) {
                    message
                    button
                }
            } else {
                HStack(spacing: HearthMetrics.mediumPadding) {
                    message
                    Spacer(minLength: HearthMetrics.smallPadding)
                    button
                }
            }
        }
        .padding(.horizontal, HearthMetrics.rowSidePadding)
        .padding(.vertical, HearthMetrics.groupInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(HearthColor.amberBg(scheme))
        .clipShape(RoundedRectangle(cornerRadius: HearthMetrics.groupRadius, style: .continuous))
        .padding(.horizontal, HearthMetrics.groupInset)
    }

    private var message: some View {
        HStack(spacing: HearthMetrics.mediumPadding) {
            Group {
                if tiled {
                    IconTile(systemName: icon, hue: .amber)
                } else {
                    Image(systemName: icon)
                        .font(HearthFont.iconMedium.font)
                        .foregroundStyle(HearthColor.amber(scheme))
                        .frame(minWidth: HearthMetrics.iconLarge)
                }
            }
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(HearthFont.rowTitle.font)
                    .foregroundStyle(HearthColor.ink(scheme))
                    .fixedSize(horizontal: false, vertical: true)

                if let detail {
                    Text(detail)
                        .font(HearthFont.subtitle.font)
                        .foregroundStyle(detailWarn ? HearthColor.amber(scheme) : HearthColor.sub(scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private var button: some View {
        if let actionTitle, let action {
            Button(actionTitle, action: action)
                .hearthInkSmall()
        }
    }
}

#Preview("Banner — Light") {
    VStack(spacing: 20) {
        HearthBanner(icon: "lock.fill", title: "Home Assistant needs sign-in",
                     detail: "Home alarm and Lights are paused", actionTitle: "Sign in") {}
        HearthBanner(icon: "exclamationmark.lock", title: "Calendar access is restricted",
                     detail: "Screen Time settings prevent calendar access.")
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(HearthColor.page(.light))
    .preferredColorScheme(.light)
}
