import CoreGraphics
import CoreText
import Foundation

/// Text measured as CoreText lays it out, the way the widget draws it: font fallback included, so
/// an emoji or a CJK name measures at the fallback font's real width and height, not Roboto's
/// (QA-116, F-108: measured equals drawn). Shared by the widget's measurer (`PanelTextMeasurer`,
/// with its Dynamic Type fonts) and the fit-audit tests (with the bundled Roboto Flex).
public enum PanelCoreText {
    /// One line's width in `font`, in whole points.
    public static func width(_ text: String, font: CTFont) -> CGFloat { exactWidth(text, font: font).rounded(.up) }

    /// One line's width in `font`, not rounded.
    public static func exactWidth(_ text: String, font: CTFont) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        return CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(attributed(text, font: font)), nil, nil, nil))
    }

    /// `lines` drawn as one text in `font` (one line each): its height, the tallest line counted,
    /// and never less than the font's own line height times the lines.
    public static func height(_ lines: [String], font: CTFont) -> CGFloat {
        guard !lines.isEmpty else { return 0 }
        let setter = CTFramesetterCreateWithAttributedString(attributed(lines.joined(separator: "\n"), font: font))
        let unbounded = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        let laid = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRange(location: 0, length: 0), nil,
                                                                unbounded, nil).height
        return max(laid, CGFloat(lines.count) * lineHeight(font)).rounded(.up)
    }

    /// The font's own line: ascent + descent + leading.
    public static func lineHeight(_ font: CTFont) -> CGFloat {
        CTFontGetAscent(font) + CTFontGetDescent(font) + CTFontGetLeading(font)
    }

    /// Roboto Flex (registered from HearthKit's bundle) at `size` and a CoreText `weight` (-1…1;
    /// bold is 0.4).
    public static func robotoFlex(size: CGFloat, weight: CGFloat) -> CTFont {
        HearthFontRegistration.registerIfNeeded()
        let traits = [kCTFontWeightTrait: weight] as CFDictionary
        let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: "Roboto Flex",
                                                               kCTFontTraitsAttribute: traits] as CFDictionary)
        return CTFontCreateWithFontDescriptor(descriptor, size, nil)
    }

    private static func attributed(_ text: String, font: CTFont) -> CFAttributedString {
        NSAttributedString(string: text, attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
            as CFAttributedString
    }
}
