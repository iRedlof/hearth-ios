import CoreGraphics

/// The bars of the ChargePoint and Thermostat placeholders (F-75, `BeaconPlaceholderSkeleton`):
/// where a card's text goes, as a fraction of the panel's width at the text's line height.
public enum WidgetPlaceholderLayout {
    public struct Row: Sendable, Equatable {
        public let widthFraction: CGFloat
        public let height: CGFloat
    }

    /// Apple's placeholder grey: the card's ink, faded.
    public static let barOpacity: Double = 0.28
    public static let rowGap: CGFloat = 7

    /// The rail: the glyph, the hero number, and two short lines.
    public static let railRows = [Row(widthFraction: 0.22, height: 14), Row(widthFraction: 0.6, height: 26),
                                  Row(widthFraction: 0.8, height: 10), Row(widthFraction: 0.55, height: 10)]
    /// The body: its title, then four reading lines.
    public static let bodyRows = [Row(widthFraction: 0.45, height: 14), Row(widthFraction: 1, height: 9),
                                  Row(widthFraction: 1, height: 9), Row(widthFraction: 0.85, height: 9),
                                  Row(widthFraction: 0.7, height: 9)]
    /// The small square: the temperature and two lines.
    public static let squareRows = [Row(widthFraction: 0.55, height: 26), Row(widthFraction: 0.85, height: 10),
                                    Row(widthFraction: 0.6, height: 10)]
    /// The Lock Screen rectangle: three lines.
    public static let lockRows = [Row(widthFraction: 0.7, height: 11), Row(widthFraction: 0.9, height: 9),
                                  Row(widthFraction: 0.5, height: 9)]

    /// The height the rows take, gaps included.
    public static func height(_ rows: [Row]) -> CGFloat {
        rows.reduce(0) { $0 + $1.height } + rowGap * CGFloat(max(0, rows.count - 1))
    }
}
