import CoreGraphics

public enum HearthMetrics {
    // Radius tokens
    public static let groupRadius: CGFloat = 24
    public static let chipRadius: CGFloat = 8
    public static let iconTileRadius: CGFloat = 12
    public static let miniCardRadius: CGFloat = 22

    // Spacing tokens
    public static let smallPadding: CGFloat = 8
    public static let mediumPadding: CGFloat = 12
    public static let groupInset: CGFloat = 16
    public static let pagePadding: CGFloat = 20
    /// Between a page's sections (title, groups, banners, footers).
    public static let sectionSpacing: CGFloat = 20
    /// Between a group's label and its card, and between a card and the helper text under it.
    public static let labelSpacing: CGFloat = 8
    /// A page's big left title, under the bar that holds Done or Back.
    public static let pageTitleTop: CGFloat = 8
    /// The left edge of text that sits outside a card (group labels, helper text): the card's inset
    /// plus the distance to where a card's own text would start.
    /// A row that is part of the row above it (Morning commute under Auto-waitlist) starts this far in.
    public static let childRowIndent: CGFloat = 24
    public static let labelInset: CGFloat = groupInset + mediumPadding

    // Row & card metrics
    public static let rowMinHeight: CGFloat = 62
    public static let rowSidePadding: CGFloat = 16
    public static let cardRowHeight: CGFloat = 56
    public static let dividerInset: CGFloat = 66

    // Widget metrics
    public static let iconTile: CGFloat = 36
    public static let miniCardW: CGFloat = 174

    // Control metrics
    public static let switchW: CGFloat = 46
    public static let switchH: CGFloat = 28
    public static let switchThumb: CGFloat = 20
    public static let buttonH: CGFloat = 40
    public static let buttonHSmall: CGFloat = 32
    public static let chipH: CGFloat = 30
    /// The least height of anything tappable.
    public static let minTapTarget: CGFloat = 44

    // Icon sizes (SF Symbols)
    public static let iconSmall: CGFloat = 14
    public static let iconMedium: CGFloat = 20
    public static let iconLarge: CGFloat = 24
    public static let iconHero: CGFloat = 48
}
