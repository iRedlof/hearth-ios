import CoreGraphics
import Foundation

/// The Lock Screen widgets' sizes and type, as the approved mock draws them (a 158 × 72 pt
/// rectangle, a 72 pt circle, SF at fixed sizes). Every size scales with the slot iOS gives; type
/// does not follow Dynamic Type (the slot is fixed, as the Thermostat's Lock Screen pair, R4), so a
/// line that fits at the default size fits at every text size.
public enum CpLockMetrics {
    public static let rectReference = CGSize(width: 158, height: 72)
    public static let circleReference: CGFloat = 72

    public static let rectHorizontalPadding: CGFloat = 11
    public static let rectVerticalPadding: CGFloat = 6
    public static let rectCorner: CGFloat = 16
    public static let titleSize: CGFloat = 11.5
    public static let bodySize: CGFloat = 19
    public static let subSize: CGFloat = 12
    public static let boltSize: CGFloat = 10
    public static let boltGap: CGFloat = 4
    public static let barHeight: CGFloat = 5
    public static let barGap: CGFloat = 4

    public static let valueSize: CGFloat = 19
    public static let unitSize: CGFloat = 10
    public static let glyphSize: CGFloat = 18
    /// The share of the circle's width its number and unit may take, inside the ring.
    public static let circleTextShare: CGFloat = 0.6

    /// The inline line's text size as iOS draws it (it ignores the widget's own fonts), and the
    /// bolt before it.
    public static let inlineSize: CGFloat = 15
    public static let inlineBolt: CGFloat = 20

    /// Each slot's size on the iPhones Hearth supports (SE to Pro Max), in points.
    public static let rectSizes: [CGSize] = [CGSize(width: 153, height: 66), CGSize(width: 157, height: 66),
                                             CGSize(width: 160, height: 72), CGSize(width: 170, height: 76),
                                             CGSize(width: 172, height: 76)]
    public static let circleSizes: [CGFloat] = [66, 68, 70, 72, 76]
    /// The inline line's room beside the date, narrowest first.
    public static let inlineWidths: [CGFloat] = [150, 180, 205, 234, 257]

    public static func rectScale(_ size: CGSize) -> CGFloat {
        min(size.height / rectReference.height, size.width / rectReference.width)
    }

    /// The rectangle's room for a line of text.
    public static func rectTextWidth(_ size: CGSize) -> CGFloat {
        size.width - 2 * rectHorizontalPadding * rectScale(size)
    }

    /// The circle's room for its number or unit.
    public static func circleTextWidth(_ side: CGFloat) -> CGFloat { side * circleTextShare }
}

/// One line as drawn: the form chosen and the share of its size it is drawn at.
public struct CpLockFitted: Sendable, Equatable {
    public let text: String
    public let scale: Double

    public init(text: String, scale: Double) { self.text = text; self.scale = scale }
}

/// The steps a Lock Screen line takes before a shorter form: full size, then 90 %, then 80 %.
public let cpLockFormScales: [Double] = [1, 0.9, 0.8]

/// The first of `forms` (longest first) that fits `width` whole: each form at full size, then 90 %,
/// then 80 %, before the next shorter form, so "Accept by 12:06" shrinks a little before it becomes
/// "By 12:06" (`measure`: a line's width at a scale of its size). Kept phrases never split. nil when
/// none fits: the caller draws the shortest form at the smallest scale, which the fit tests prove
/// never happens with these words.
public func cpLockFit(_ forms: [String], width: CGFloat, measure: (String, Double) -> CGFloat) -> CpLockFitted? {
    for form in forms.map(widgetKeepPhrases) {
        for scale in cpLockFormScales where measure(form, scale) <= width {
            return CpLockFitted(text: form, scale: scale)
        }
    }
    return nil
}
