import SwiftUI

/// Lays its children left to right and starts a new line when the next one does not fit: chips
/// and inline facts keep their own width and never wrap inside themselves.
public struct HearthFlowLayout: Layout {
    private let spacing: CGFloat
    private let lineSpacing: CGFloat

    public init(spacing: CGFloat = HearthMetrics.smallPadding, lineSpacing: CGFloat = HearthMetrics.smallPadding) {
        self.spacing = spacing
        self.lineSpacing = lineSpacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        let width = rows.map(\.width).max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(rows.count - 1, 0))
        return CGSize(width: proposal.width.map { min($0, width) } ?? width, height: height)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for index in row.indices {
                let size = subviews[index].sizeThatFits(.unspecified)
                subviews[index].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), proposal: .unspecified)
                x += size.width + spacing
            }
            y += row.height + lineSpacing
        }
    }

    private struct Row { var indices: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var current = Row()
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            if needed > width, !current.indices.isEmpty {
                rows.append(current)
                current = Row()
            }
            current.width = current.indices.isEmpty ? size.width : current.width + spacing + size.width
            current.height = max(current.height, size.height)
            current.indices.append(index)
        }
        if !current.indices.isEmpty { rows.append(current) }
        return rows
    }
}

/// A light line of facts, glyph + words, that does not look tappable: "Close garage · Lights off ·
/// Lock · Arm", "Drive now · Move your car · …". Neutral grey, no card, no tiles (Android's inline lists).
public struct HearthInlineFacts: View {
    public struct Fact: Hashable {
        public let icon: String
        public let label: String
        public init(_ icon: String, _ label: String) { self.icon = icon; self.label = label }
    }

    private let facts: [Fact]
    @Environment(\.colorScheme) private var scheme

    public init(_ facts: [Fact]) { self.facts = facts }

    public var body: some View {
        HearthFlowLayout(spacing: HearthMetrics.mediumPadding) {
            ForEach(facts, id: \.self) { fact in
                HStack(spacing: 4) {
                    Image(systemName: fact.icon)
                        .font(HearthFont.footnote.font)
                        .accessibilityHidden(true)
                    Text(fact.label)
                        .font(HearthFont.subtitle.font)
                        .lineLimit(1)
                }
                .foregroundStyle(HearthColor.sub(scheme))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, HearthMetrics.labelInset)
        .accessibilityElement(children: .combine)
    }
}
