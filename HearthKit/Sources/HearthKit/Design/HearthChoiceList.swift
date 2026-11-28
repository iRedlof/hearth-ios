import SwiftUI

/// The search field of a picker: a card-coloured capsule under the page title.
public struct HearthSearchField: View {
    @Binding private var text: String
    private let prompt: String
    private let capitalizesWords: Bool
    @Environment(\.colorScheme) private var scheme

    /// `capitalizesWords` is for a field that takes names and addresses rather than entity ids.
    public init(text: Binding<String>, prompt: String = "Search", capitalizesWords: Bool = false) {
        _text = text
        self.prompt = prompt
        self.capitalizesWords = capitalizesWords
    }

    public var body: some View {
        HStack(spacing: HearthMetrics.smallPadding) {
            Image(systemName: "magnifyingglass")
                .font(HearthFont.callout.font)
                .foregroundStyle(HearthColor.sub(scheme))
                .accessibilityHidden(true)

            TextField("", text: $text, prompt: Text(prompt).foregroundStyle(HearthColor.mute(scheme)))
                .font(HearthFont.rowTitle.font)
                .foregroundStyle(HearthColor.ink(scheme))
                .autocorrectionDisabled(!capitalizesWords)
                #if os(iOS)
                .textInputAutocapitalization(capitalizesWords ? .words : .never)
                .submitLabel(.search)
                #endif
                .accessibilityLabel(prompt)
                .accessibilityAddTraits(.isSearchField)

            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(HearthFont.callout.font)
                        .foregroundStyle(HearthColor.mute(scheme))
                        .frame(width: HearthMetrics.buttonHSmall, height: HearthMetrics.buttonHSmall)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, HearthMetrics.rowSidePadding)
        .padding(.trailing, text.isEmpty ? HearthMetrics.rowSidePadding : HearthMetrics.smallPadding)
        .frame(minHeight: HearthMetrics.minTapTarget)
        .background(HearthColor.card(scheme), in: Capsule())
        .padding(.horizontal, HearthMetrics.groupInset)
    }
}

/// One choice in a picker: a name, an optional second line, and a tick when it is chosen.
public struct HearthChoiceRow: View {
    private let title: String
    private let subtitle: String?
    private let selected: Bool
    @Environment(\.colorScheme) private var scheme

    public init(_ title: String, subtitle: String? = nil, selected: Bool) {
        self.title = title
        self.subtitle = subtitle
        self.selected = selected
    }

    public var body: some View {
        HStack(spacing: HearthMetrics.mediumPadding) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(HearthFont.rowTitle.font)
                    .foregroundStyle(HearthColor.ink(scheme))
                    .fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(subtitle)
                        .font(HearthFont.subtitle.font)
                        .foregroundStyle(HearthColor.sub(scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: HearthMetrics.smallPadding)
            if selected {
                Image(systemName: "checkmark")
                    .font(HearthFont.callout.font.weight(.semibold))
                    .foregroundStyle(HearthColor.ink(scheme))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, HearthMetrics.rowSidePadding)
        .padding(.vertical, HearthMetrics.mediumPadding)
        .frame(minHeight: HearthMetrics.rowMinHeight)
        // The whole row is the target, blank space included.
        .contentShape(Rectangle())
    }
}

/// A group card whose rows are built only as they scroll into view, for lists that can run to
/// hundreds of rows (a picker's entities). It looks like `HearthGroup`: the same card, corners and
/// hairlines, here starting at the rows' text because these rows have no icon tile.
public struct HearthLazyGroup<Data: RandomAccessCollection, ID: Hashable, Row: View>: View {
    private let label: String?
    private let data: Data
    private let id: KeyPath<Data.Element, ID>
    private let row: (Data.Element) -> Row
    @Environment(\.colorScheme) private var scheme

    public init(_ data: Data, id: KeyPath<Data.Element, ID>, label: String? = nil,
                @ViewBuilder row: @escaping (Data.Element) -> Row) {
        self.label = label
        self.data = data
        self.id = id
        self.row = row
    }

    public var body: some View {
        let items = data.enumerated().map { Indexed(index: $0.offset, element: $0.element, id: $0.element[keyPath: id]) }
        VStack(alignment: .leading, spacing: HearthMetrics.labelSpacing) {
            if let label { HearthSectionLabel(label) }
            LazyVStack(spacing: 0) {
                ForEach(items) { item in
                    VStack(spacing: 0) {
                        if item.index > 0 {
                            Rectangle()
                                .fill(HearthColor.line(scheme))
                                .frame(height: 1)
                                .padding(.leading, HearthMetrics.rowSidePadding)
                        }
                        row(item.element)
                    }
                    .background(HearthColor.card(scheme))
                    .clipShape(shape(index: item.index, count: items.count))
                }
            }
            .padding(.horizontal, HearthMetrics.groupInset)
        }
    }

    private struct Indexed: Identifiable {
        let index: Int
        let element: Data.Element
        let id: ID
    }

    /// The card's corners belong to its first and last rows.
    private func shape(index: Int, count: Int) -> UnevenRoundedRectangle {
        let top = index == 0 ? HearthMetrics.groupRadius : 0
        let bottom = index == count - 1 ? HearthMetrics.groupRadius : 0
        return UnevenRoundedRectangle(topLeadingRadius: top, bottomLeadingRadius: bottom,
                                      bottomTrailingRadius: bottom, topTrailingRadius: top,
                                      style: .continuous)
    }
}

/// A card that says something is being fetched.
public struct HearthLoadingGroup: View {
    private let text: String
    @Environment(\.colorScheme) private var scheme

    public init(_ text: String = "Loading…") { self.text = text }

    public var body: some View {
        HearthGroup {
            HStack(spacing: HearthMetrics.mediumPadding) {
                ProgressView()
                Text(text)
                    .font(HearthFont.rowTitle.font)
                    .foregroundStyle(HearthColor.sub(scheme))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, HearthMetrics.rowSidePadding)
            .frame(minHeight: HearthMetrics.rowMinHeight)
        }
    }
}

/// A card that says what went wrong, with one way to try again.
public struct HearthFailureGroup: View {
    private let message: String
    private let retryTitle: String
    private let retry: () -> Void

    public init(_ message: String, retryTitle: String = "Try again", retry: @escaping () -> Void) {
        self.message = message
        self.retryTitle = retryTitle
        self.retry = retry
    }

    public var body: some View {
        HearthGroup {
            VStack(alignment: .leading, spacing: 0) {
                HearthTextRow(message, tone: .critical)
                Button(retryTitle, action: retry)
                    .hearthInline()
                    .padding(.horizontal, HearthMetrics.rowSidePadding)
                    .padding(.bottom, HearthMetrics.mediumPadding)
            }
        }
    }
}
