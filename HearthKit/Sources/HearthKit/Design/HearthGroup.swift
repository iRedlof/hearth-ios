import SwiftUI

/// A labeled card container for settings rows.
/// Automatically inserts hairline dividers between rows.
public struct HearthGroup<Content: View>: View {
    private let label: String?
    private let dividerInset: CGFloat
    @ViewBuilder private let content: () -> Content
    @Environment(\.colorScheme) private var scheme

    /// `dividerInset` is where the hairlines between rows start: past the icon tile by default; pass
    /// `HearthMetrics.rowSidePadding` for rows that have no icon tile.
    public init(_ label: String? = nil, dividerInset: CGFloat = HearthMetrics.dividerInset,
                @ViewBuilder content: @escaping () -> Content) {
        self.label = label
        self.dividerInset = dividerInset
        self.content = content
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: HearthMetrics.labelSpacing) {
            if let label { HearthSectionLabel(label) }
            _VariadicView.Tree(HearthRowStack(scheme: scheme, dividerInset: dividerInset)) { content() }
                .background(HearthColor.card(scheme))
                .clipShape(RoundedRectangle(cornerRadius: HearthMetrics.groupRadius, style: .continuous))
                .padding(.horizontal, HearthMetrics.groupInset)
        }
    }
}

private struct HearthRowStack: _VariadicView.MultiViewRoot {
    let scheme: ColorScheme
    let dividerInset: CGFloat

    func body(children: _VariadicView.Children) -> some View {
        VStack(spacing: 0) {
            ForEach(children) { child in
                if child.id != children.first?.id {
                    Rectangle()
                        .fill(HearthColor.line(scheme))
                        .frame(height: 1)
                        .padding(.leading, dividerInset)
                }
                child
            }
        }
    }
}
