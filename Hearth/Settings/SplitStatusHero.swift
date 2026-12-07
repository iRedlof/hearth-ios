import SwiftUI
import HearthKit

/// A connection page's hero (Home Assistant, ChargePoint), in the widgets' language (Android's split card): a coloured
/// status rail on the left (small filled glyph top-left, the status word in bold at the foot, one
/// line under it) and a panel on the right with what it means and its one key.
struct SplitStatusHero<Key: View>: View {
    let tone: BeaconTone
    let icon: String
    let word: String
    let detail: String?
    let title: String
    var counts: [HeroCount] = []
    var note: String?
    @ViewBuilder let key: () -> Key

    @Environment(\.colorScheme) private var scheme
    @Environment(\.dynamicTypeSize) private var typeSize

    private var ink: Color { Color(argb: tone.inkARGB) }

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                VStack(spacing: 0) { rail; panel }
            } else {
                HStack(spacing: 0) {
                    rail.frame(width: Metrics.railWidth)
                    panel
                }
                .frame(minHeight: Metrics.minHeight)
                // Both halves as tall as the taller one, and never shorter than the minimum.
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .background(HearthColor.card(scheme))
        .clipShape(RoundedRectangle(cornerRadius: HearthMetrics.groupRadius, style: .continuous))
        .padding(.horizontal, HearthMetrics.groupInset)
    }

    private var rail: some View {
        VStack(alignment: .leading, spacing: 2) {
            Image(systemName: icon)
                .font(.system(size: Metrics.glyph, weight: .semibold))
                .foregroundStyle(ink)
                .accessibilityHidden(true)
            Spacer(minLength: HearthMetrics.mediumPadding)
            Text(word)
                .font(HearthFont.rowTitle.font.weight(.bold))
                .foregroundStyle(ink)
                .fixedSize(horizontal: false, vertical: true)
            if let detail {
                Text(detail)
                    .font(HearthFont.caption.font)
                    .foregroundStyle(ink.opacity(0.8))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(Metrics.padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(argb: tone.fillARGB))
        .accessibilityElement(children: .combine)
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(HearthFont.rowTitle.font.weight(.semibold))
                .foregroundStyle(HearthColor.ink(scheme))
                .fixedSize(horizontal: false, vertical: true)
            if !counts.isEmpty {
                HStack(alignment: .top, spacing: Metrics.countSpacing) {
                    ForEach(counts, id: \.self) { count in
                        VStack(alignment: .leading, spacing: 0) {
                            Text(count.value)
                                .font(HearthFont.cardHeading.font.weight(.semibold))
                                .foregroundStyle(HearthColor.ink(scheme))
                            Text(count.label)
                                .font(HearthFont.caption.font)
                                .foregroundStyle(HearthColor.sub(scheme))
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            }
            if let note {
                Text(note)
                    .font(HearthFont.subtitle.font)
                    .foregroundStyle(HearthColor.sub(scheme))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: HearthMetrics.smallPadding)
            key()
        }
        .padding(Metrics.padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// One figure in the hero's panel: "1720 / entities".
struct HeroCount: Hashable {
    let value: String
    let label: String
}

private enum Metrics {
    static let railWidth: CGFloat = 132
    static let padding: CGFloat = 14
    static let minHeight: CGFloat = 132
    static let glyph: CGFloat = 17
    static let countSpacing: CGFloat = 16
}


/// The hero's small pill key: grey for a check, light for the one thing to do (Sign in again).
struct HeroPillKey: View {
    let title: String
    let icon: String
    var prominent = false
    var busy = false
    let action: () -> Void

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                if busy {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: icon).font(HearthFont.footnote.font.weight(.semibold))
                        .accessibilityHidden(true)
                }
                Text(title).font(HearthFont.callout.font.weight(.medium))
            }
            .foregroundStyle(prominent ? HearthColor.onAccent(scheme) : HearthColor.ink(scheme))
            .padding(.horizontal, 12)
            .frame(minHeight: HearthMetrics.buttonHSmall)
            .background(Capsule().fill(prominent ? HearthColor.ink(scheme) : HearthColor.tint(scheme)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(busy)
    }
}
