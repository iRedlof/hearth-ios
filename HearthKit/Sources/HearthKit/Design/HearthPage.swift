import SwiftUI

/// A page's title: big, on the left, the same on every page and sheet (as "Hearth" on Home).
/// An optional line under it says what the page is for; `accessory` sits beside the title (the
/// rename pencil on a widget's page).
public struct HearthPageTitle<Accessory: View>: View {
    /// What UI tests look for to tell which page is up.
    public static var accessibilityID: String { "hearth.pageTitle" }

    private let title: String
    private let subtitle: String?
    @ViewBuilder private let accessory: () -> Accessory
    @Environment(\.colorScheme) private var scheme

    public init(_ title: String, subtitle: String? = nil, @ViewBuilder accessory: @escaping () -> Accessory) {
        self.title = title
        self.subtitle = subtitle
        self.accessory = accessory
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: HearthMetrics.smallPadding) {
                Text(title)
                    .font(HearthFont.largeTitle.font)
                    .foregroundStyle(HearthColor.ink(scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityIdentifier(Self.accessibilityID)
                accessory()
            }
            if let subtitle {
                Text(subtitle)
                    .font(HearthFont.callout.font)
                    .foregroundStyle(HearthColor.sub(scheme))
                    .fixedSize(horizontal: false, vertical: true)
                    // Read the "·" between two facts as a pause, not as "middle dot".
                    .accessibilityLabel(subtitle.replacingOccurrences(of: " · ", with: ", "))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, HearthMetrics.pagePadding)
        .padding(.top, HearthMetrics.pageTitleTop)
    }
}

extension HearthPageTitle where Accessory == EmptyView {
    public init(_ title: String, subtitle: String? = nil) {
        self.init(title, subtitle: subtitle) { EmptyView() }
    }
}

/// The scaffold every page and sheet is built on: the paper background, the big left title, then
/// the page's sections one under another with the same gap. Put it in a `NavigationStack` and add
/// `hearthCloseButton` for the control that leaves the page.
public struct HearthPage<Accessory: View, Content: View>: View {
    private let title: String
    private let subtitle: String?
    private let alignment: HorizontalAlignment
    @ViewBuilder private let accessory: () -> Accessory
    @ViewBuilder private let content: () -> Content

    public init(_ title: String, subtitle: String? = nil, alignment: HorizontalAlignment = .center,
                @ViewBuilder titleAccessory: @escaping () -> Accessory,
                @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.alignment = alignment
        self.accessory = titleAccessory
        self.content = content
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: alignment, spacing: HearthMetrics.sectionSpacing) {
                HearthPageTitle(title, subtitle: subtitle, accessory: accessory)
                content()
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, HearthMetrics.pagePadding)
        }
        .hearthPageChrome()
    }
}

extension HearthPage where Accessory == EmptyView {
    public init(_ title: String, subtitle: String? = nil, alignment: HorizontalAlignment = .center,
                @ViewBuilder content: @escaping () -> Content) {
        self.init(title, subtitle: subtitle, alignment: alignment, titleAccessory: { EmptyView() }, content: content)
    }
}

/// The paper background and an empty bar: the title is the page's own big left one, so the bar
/// only holds Done or Back.
private struct HearthPageChrome: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .background(HearthColor.page(scheme).ignoresSafeArea())
            .navigationTitle("")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            // The bar is the page's own paper, so scrolled content never runs under Done / Back
            // and the keys at the top (a page's ? key) stay readable.
            .toolbarBackground(HearthColor.page(scheme), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            #endif
    }
}

/// The one control that leaves a page: top left, the same words and look everywhere.
private struct HearthCloseButton: ViewModifier {
    let title: String
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button(title, action: action)
                    .font(HearthFont.button.font)
                    .tint(HearthColor.ink(scheme))
            }
        }
    }
}

/// The control that keeps an editor's change: top right, opposite Cancel.
private struct HearthSaveButton: ViewModifier {
    let title: String
    let disabled: Bool
    let prominent: Bool
    let action: () -> Void
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content.toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if prominent {
                    // The one thing the sheet is for: filled, as Android's primary Save.
                    Button(title, action: action)
                        .font(HearthFont.button.font)
                        .buttonStyle(.borderedProminent)
                        .tint(HearthColor.ink(scheme))
                        .foregroundStyle(HearthColor.onAccent(scheme))
                        .disabled(disabled)
                } else {
                    Button(title, action: action)
                        .font(HearthFont.button.font)
                        .tint(HearthColor.ink(scheme))
                        .disabled(disabled)
                }
            }
        }
    }
}

extension View {
    /// The page look without the scaffold, for a page that lays out its own scrolling.
    public func hearthPageChrome() -> some View {
        modifier(HearthPageChrome())
    }

    /// "Done" at the top left: leaves a page or sheet. An editor passes "Cancel" and adds
    /// `hearthSaveButton`.
    public func hearthCloseButton(_ title: String = "Done", action: @escaping () -> Void) -> some View {
        modifier(HearthCloseButton(title: title, action: action))
    }

    /// "Save" at the top right of an editor.
    public func hearthSaveButton(_ title: String = "Save", disabled: Bool = false, prominent: Bool = false,
                                 action: @escaping () -> Void) -> some View {
        modifier(HearthSaveButton(title: title, disabled: disabled, prominent: prominent, action: action))
    }
}

/// A section's label: small capitals above a card, or above anything else that starts a section.
public struct HearthSectionLabel: View {
    private let text: String
    @Environment(\.colorScheme) private var scheme

    public init(_ text: String) { self.text = text }

    public var body: some View {
        // Capitals are how it is drawn; assistive technology still reads the words as written.
        Text(text)
            .textCase(.uppercase)
            .font(HearthFont.groupLabel.font)
            .foregroundStyle(HearthColor.sub(scheme))
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, HearthMetrics.labelInset)
            .accessibilityAddTraits(.isHeader)
    }
}

/// Helper text outside a card: what a group does, or a page's closing note. With an icon it is a
/// note line (the icon in the text's colour, on the left).
public struct HearthFootnote: View {
    private let text: String
    private let icon: String?
    @Environment(\.colorScheme) private var scheme

    public init(_ text: String, icon: String? = nil) {
        self.text = text
        self.icon = icon
    }

    public var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: HearthMetrics.mediumPadding) {
            if let icon {
                Image(systemName: icon)
                    .font(HearthFont.callout.font)
                    .frame(minWidth: HearthMetrics.iconMedium)
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(HearthFont.subtitle.font)
                .fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(HearthColor.sub(scheme))
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, HearthMetrics.labelInset)
    }
}

/// A row without an icon tile: a small label over its value, with an optional note (readings).
public struct HearthValueRow: View {
    private let label: String
    private let value: String
    private let note: String?
    @Environment(\.colorScheme) private var scheme

    public init(_ label: String, value: String, note: String? = nil) {
        self.label = label
        self.value = value
        self.note = note
    }

    public var body: some View {
        // Label and value on one line when they fit, the note as one dim line under them (Android's
        // readings); otherwise stacked.
        ViewThatFits(in: .horizontal) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: HearthMetrics.smallPadding) {
                    Text(label)
                        .font(HearthFont.rowTitle.font)
                        .foregroundStyle(HearthColor.sub(scheme))
                    Spacer(minLength: HearthMetrics.smallPadding)
                    Text(value)
                        .font(HearthFont.rowTitle.font)
                        .foregroundStyle(HearthColor.ink(scheme))
                }
                .lineLimit(1)
                if let note {
                    Text(note)
                        .font(HearthFont.subtitle.font)
                        .foregroundStyle(HearthColor.mute(scheme))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, HearthMetrics.rowSidePadding)
            .padding(.vertical, HearthMetrics.mediumPadding)
            .accessibilityElement(children: .combine)
            stacked
        }
    }

    private var stacked: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(HearthFont.subtitle.font)
                .foregroundStyle(HearthColor.sub(scheme))
            Text(value)
                .font(HearthFont.rowTitle.font)
                .foregroundStyle(HearthColor.ink(scheme))
            if let note {
                Text(note)
                    .font(HearthFont.subtitle.font)
                    .foregroundStyle(HearthColor.sub(scheme))
                    .padding(.top, 2)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, HearthMetrics.rowSidePadding)
        .padding(.vertical, HearthMetrics.mediumPadding)
        .accessibilityElement(children: .combine)
    }
}

/// Plain text inside a card: an explanation, an empty state or an error.
public struct HearthTextRow: View {
    public enum Tone { case ink, sub, critical }

    private let text: String
    private let tone: Tone
    @Environment(\.colorScheme) private var scheme

    public init(_ text: String, tone: Tone = .sub) {
        self.text = text
        self.tone = tone
    }

    public var body: some View {
        Text(text)
            .font(HearthFont.rowTitle.font)
            .foregroundStyle(colour)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, HearthMetrics.rowSidePadding)
            .padding(.vertical, HearthMetrics.mediumPadding)
    }

    private var colour: Color {
        switch tone {
        case .ink: HearthColor.ink(scheme)
        case .sub: HearthColor.sub(scheme)
        case .critical: HearthColor.red(scheme)
        }
    }
}

/// The mark at the end of a row that opens something: the same size and colour everywhere.
public struct HearthChevron: View {
    @Environment(\.colorScheme) private var scheme

    public init() {}

    public var body: some View {
        Image(systemName: "chevron.right")
            .font(HearthFont.callout.font.weight(.semibold))
            .foregroundStyle(HearthColor.mute(scheme))
            .accessibilityHidden(true)
    }
}
