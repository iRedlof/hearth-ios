import SwiftUI
import HearthKit

/// The sizes every widget card shares: the five two-panel widgets and the Alarm, Thermostat, Car
/// and ChargePoint cards. Text sizes come from `HearthFont` and the Card style's text size; these
/// are the fixed parts around them. The parts a layout counts in points live in HearthKit
/// (`PanelLayout`) and are only repeated here as `CGFloat`.
enum PanelMetrics {
    // Rail
    static let railHorizontalPadding: CGFloat = 13
    static let railVerticalPadding: CGFloat = 12
    /// A rail that lists readings (Thermostat, Car) keeps all its rows in a compact card with less.
    static let railCompactVerticalPadding: CGFloat = 8
    static let railGlyphGap: CGFloat = 4
    static let railDetailGap: CGFloat = 3
    static let railWordTracking: CGFloat = -0.5
    /// A one-line answer shrinks this far before it is cut.
    static let railWordShrink: CGFloat = 0.6
    /// How far a rail's detail line may shrink to keep its last word.
    static let railLineShrink: CGFloat = 0.7
    /// A detail line is tried at this size on one line before it wraps.
    static let railDetailShrink: CGFloat = 0.88
    static let railFade: Double = 0.88
    static let railDetailOpacity: Double = 0.82

    // A rail whose answer is a number (Thermostat, Car, ChargePoint's countdown)
    static let heroSize: CGFloat = 34
    static let heroTracking: CGFloat = -1
    static let heroUnitSize: CGFloat = 15
    static let heroRowHeight: CGFloat = 41
    static let heroGlyphOpacity: Double = 0.9
    /// A line under the hero, and a row of the readings under the rule.
    static let railLineHeight: CGFloat = 15
    static let railRowHeight: CGFloat = 17
    static let railCompactRowHeight: CGFloat = 16
    static let railRowGap: CGFloat = 3
    static let railRuleOpacity: Double = 0.26
    static let railRulePadding: CGFloat = 2
    static let railCompactRulePadding: CGFloat = 1
    static let railValueShrink: CGFloat = 0.9

    // Body
    static let bodyHorizontalPadding: CGFloat = 13
    static let bodyTopPadding = CGFloat(PanelLayout.bodyTopPadding)
    static let bodyBottomPadding = CGFloat(PanelLayout.bodyBottomPadding)
    /// Between the header, the notice and the items, and above the keys.
    static let sectionGap = CGFloat(PanelLayout.sectionGap)
    /// Above and below a well that is centred between the header and the keys.
    static let middlePadding: CGFloat = 8
    static let noticeGap: CGFloat = 4
    static let secondaryOpacity: Double = 0.78
    static let faintOpacity: Double = 0.62
    static let dimGlyphOpacity: Double = 0.45

    // Header
    static let titleSize: CGFloat = 16
    static let headerSpacing: CGFloat = 6
    /// The title's size is tried at each of these before the "Checked" stamp is given up.
    static let titleShrinkSteps: [CGFloat] = [1, 0.9, 0.8]
    static let stampSpacing: CGFloat = 6
    static let stampLineOverlap: CGFloat = -1
    static let reloadButtonSize = CGFloat(PanelLayout.reloadButtonSize)
    static let reloadGlyphOpacity: Double = 0.9
    /// The reload control's pulse ring: a ring half the button wide around a small dot.
    static let reloadRingSize = reloadButtonSize * 0.5
    static let reloadRingLine: CGFloat = 1.6
    static let reloadDotSize = reloadButtonSize * 0.19
    /// When a fresh reading lands the old ring grows to this and fades: one ripple, inside the button.
    static let reloadRippleScale: CGFloat = 1.9
    /// …while the new dot grows in from this.
    static let reloadDotGrowFrom: CGFloat = 0.3
    /// How long that takes (Apple caps a widget animation at two seconds).
    static let reloadRippleSeconds: Double = 0.9
    static let reloadFillOpacity: Double = 0.14

    // Prompt ("Connect Home Assistant" + Connect)
    static let promptWellMaximumHeight: CGFloat = 72
    static let promptWellRadius: CGFloat = 13
    static let promptMessageShrink: CGFloat = 0.8

    // Keys (Connect, Arm home, Open Tesla, Join, Mode / Fan / Resume)
    static let keyHeight = CGFloat(PanelLayout.keyHeight)
    static let keyRadius: CGFloat = 10
    /// Between two keys side by side: the grid's own spacing.
    static let keySpacing: CGFloat = gridSpacing
    static let keyHorizontalPadding: CGFloat = 3
    static let keyIconGap: CGFloat = 5
    /// A label that does not fit its key shrinks this far; it is never cut ("Arm ho…").
    static let keyLabelShrink: CGFloat = 0.7
    static let keyWrapLines = 2
    /// A key beside the main one that is only as wide as its word (Open).
    static let keyNarrowPadding: CGFloat = 16
    /// A key that shows a command still running.
    static let keyPendingOpacity: Double = 0.7

    // Tiles and chips
    static let gridSpacing: CGFloat = 6
    static let tileRadius: CGFloat = 11
    static let tileHorizontalPadding: CGFloat = 8
    static let tileVerticalPadding: CGFloat = 4
    static let tileMaximumHeight: CGFloat = 56
    static let tileGlyphSize: CGFloat = 11
    static let tileGlyphGap: CGFloat = 4
    static let tileLineGap: CGFloat = 1
    static let chipMinimumHeight: CGFloat = 32
    static let chipMaximumHeight: CGFloat = 50
    static let chipVerticalPadding: CGFloat = 5
    static let chipRoomyNameLines = 2
    static let nameShrink: CGFloat = 0.85
    static let chipNameShrink: CGFloat = 0.8
    /// A reading is a fixed word ("Unavailable"): beside its glyph in half a compact card at
    /// Larger text it needs this much to stay whole.
    static let readingShrink: CGFloat = 0.75

    // Rows
    static let rowSpacing: CGFloat = 2
    static let rowVerticalPadding: CGFloat = 2
    static let rowMaximumHeight: CGFloat = 30
    static let rowColumnGap: CGFloat = 6
    /// Wide enough for a same-day time ("10:30 AM") at the card's Normal text size; a time with
    /// its day ("Yest 9:30 PM") wraps under itself.
    static let activityTimeWidth: CGFloat = 49
    static let activityGlyphWidth: CGFloat = 13
    static let activityColumnGap: CGFloat = 5
    static let activityTextLines = 2
    /// An event's text is tried at this size on one line before it wraps.
    static let activityTextShrink: CGFloat = 0.86
    static let moreGap: CGFloat = 2
}
