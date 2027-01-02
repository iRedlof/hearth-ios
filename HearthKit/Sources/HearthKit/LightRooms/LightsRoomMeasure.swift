import CoreGraphics
import Foundation

/// The type the Lights widget's tiles and header are set in.
public enum LightsTextStyle: Hashable, Sendable {
    /// A tile's name.
    case name
    /// A state line, "of 32", the stamp.
    case reading
    /// A count in its pill.
    case count
}

/// Widths and heights of text exactly as drawn. The view measures with its own fonts; tests count letters.
public protocol LightsTextMeasure {
    func width(_ text: String, _ style: LightsTextStyle, scale: CGFloat) -> CGFloat
    func lineHeight(_ style: LightsTextStyle, scale: CGFloat) -> CGFloat
    /// The title's own font, which the phone's text size doesn't change.
    func titleWidth(_ text: String, size: CGFloat) -> CGFloat
    func titleLineHeight(size: CGFloat) -> CGFloat
}

/// Remembers what was measured: a fit asks for the same words at every grid.
final class LightsMeasured {
    private struct Key: Hashable { let text: String; let style: LightsTextStyle; let scale: CGFloat }
    private let measure: any LightsTextMeasure
    private var widths: [Key: CGFloat] = [:]

    init(_ measure: any LightsTextMeasure) { self.measure = measure }

    func width(_ text: String, _ style: LightsTextStyle, _ scale: CGFloat = 1) -> CGFloat {
        let key = Key(text: text, style: style, scale: scale)
        if let known = widths[key] { return known }
        let width = measure.width(text, style, scale: scale)
        widths[key] = width
        return width
    }

    func line(_ style: LightsTextStyle, _ scale: CGFloat = 1) -> CGFloat { measure.lineHeight(style, scale: scale) }
    func title(_ text: String, _ size: CGFloat) -> CGFloat { measure.titleWidth(text, size: size) }
    func titleLine(_ size: CGFloat) -> CGFloat { measure.titleLineHeight(size: size) }
}

/// The fixed parts of the widget in points, already grown for its size. The view fills it from the
/// constants it draws with.
public struct LightsRoomMetrics: Equatable, Sendable {
    /// A line at the plain text size.
    static let plainLine: CGFloat = 14

    public var growth: CGFloat
    public var gap: CGFloat
    /// Left and right of a tile's words.
    public var tilePadding: CGFloat
    /// The bulb, and the gap after it.
    public var disk: CGFloat, diskGap: CGFloat
    /// Between a light's two lines, and a room's.
    public var lineGap: CGFloat, roomGap: CGFloat
    /// A room tile's chevron with its gap.
    public var chevron: CGFloat
    public var pillHorizontal: CGFloat, pillVertical: CGFloat
    public var pagerKey: CGFloat
    /// The least room between a page key and the dots.
    public var pagerGap: CGFloat
    /// The least height the pager needs for its keys and dots.
    public var pagerHeight: CGFloat { LightsPagerFit.leastHeight(key: pagerKey, gap: pagerGap, growth: growth) }
    /// Its two keys without dots, where no tile would be left otherwise.
    var barePagerHeight: CGFloat { 2 * pagerKey }
    // The header
    public var headerHeight: CGFloat
    public var titleChevron: CGFloat
    /// Between the title and what follows, between the counts, and before ↻ at least.
    public var titleGap: CGFloat, countGap: CGFloat, headerGap: CGFloat
    public var stampGap: CGFloat

    public init(growth: CGFloat, gap: CGFloat, tilePadding: CGFloat, disk: CGFloat, diskGap: CGFloat, lineGap: CGFloat, roomGap: CGFloat,
                chevron: CGFloat, pillHorizontal: CGFloat, pillVertical: CGFloat, pagerKey: CGFloat, pagerGap: CGFloat, headerHeight: CGFloat,
                titleChevron: CGFloat, titleGap: CGFloat, countGap: CGFloat, headerGap: CGFloat, stampGap: CGFloat) {
        self.growth = growth; self.gap = gap; self.tilePadding = tilePadding; self.disk = disk; self.diskGap = diskGap
        self.lineGap = lineGap; self.roomGap = roomGap; self.chevron = chevron
        self.pillHorizontal = pillHorizontal; self.pillVertical = pillVertical
        self.pagerKey = pagerKey; self.pagerGap = pagerGap; self.headerHeight = headerHeight
        self.titleChevron = titleChevron; self.titleGap = titleGap; self.countGap = countGap; self.headerGap = headerGap
        self.stampGap = stampGap
    }
}
