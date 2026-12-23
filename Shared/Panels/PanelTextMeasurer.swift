import SwiftUI
import UIKit
import CoreText
import HearthKit

/// Widths of a card's text as drawn: Roboto Flex for a `HearthFont` token at the card's text
/// scale and the current Dynamic Type size. Widgets fit their text with these once per layout
/// (`panelFittedText`, `panelReadingPlan`) instead of offering SwiftUI every shorter cut
/// (`ViewThatFits`), which took the Lights widget past its memory limit (TestFlight 80).
struct PanelTextMeasurer {
    let textScale: CGFloat
    let dynamicType: DynamicTypeSize

    /// A whole point of slack, so a line measured to fit never wraps again when drawn.
    private static let slack: CGFloat = 1

    /// A tile's name (footnote, bold).
    func name(_ text: String) -> CGFloat { width(text, token: .footnote, weight: .bold) }
    /// A tile's state line (caption) at `scale` of the card's text size.
    func reading(_ text: String, scale: CGFloat) -> CGFloat { width(text, token: .caption, weight: .regular, scale: scale) }

    /// A tile name's font at a step (F-108): footnote bold, or one step smaller (caption bold), the
    /// step every name of a page takes together.
    static func tileNameToken(_ step: PanelTileNameStep) -> HearthFont { step == .full ? .footnote : .caption }

    private func tileNameFont(_ font: PanelTileNameFont) -> CTFont {
        ctFont(Self.tileNameToken(font.step), weight: .bold, scale: font.scale)
    }

    /// The tile plan's measure (`panelTilePlan`): the actual strings, as CoreText lays them out in
    /// the fonts the tile draws with (Dynamic Type included), so an emoji or CJK line measures as
    /// tall as it draws (`PanelCoreText`).
    var tileMeasure: PanelTileMeasure {
        let measurer = self
        return PanelTileMeasure(
            name: { PanelCoreText.width($0, font: measurer.tileNameFont($1)) + Self.slack },
            nameHeight: { PanelCoreText.height($0, font: measurer.tileNameFont($1)) },
            reading: { PanelCoreText.width($0, font: measurer.ctFont(.caption, weight: .regular, scale: $1)) + Self.slack },
            readingHeight: { PanelCoreText.height([$0], font: measurer.ctFont(.caption, weight: .regular, scale: $1)) },
            moreLineHeight: PanelCoreText.height(["+9 more"], font: ctFont(.caption, weight: .regular, scale: 1)))
    }

    /// One line of a tile's name as drawn (Roboto Flex's ascender + descender + leading).
    var nameLineHeight: CGFloat { uiFont(.footnote, weight: .bold, scale: 1).lineHeight.rounded(.up) }

    func width(_ text: String, token: HearthFont, weight: Font.Weight, scale: CGFloat = 1) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        return naturalWidth(text, token: token, weight: weight, scale: scale) + Self.slack
    }

    /// The width without the slack: for text drawn at its natural width beside the one being
    /// fitted (the "Checked" stamp, `fixedSize`), which never wraps itself.
    func naturalWidth(_ text: String, token: HearthFont, weight: Font.Weight, scale: CGFloat = 1) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let font = uiFont(token, weight: weight, scale: scale)
        return (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
    }

    /// A token's point size as drawn: the card's text scale × `scale`, at the Dynamic Type size.
    /// A glyph beside a fitted line is drawn in a box this wide (`glyphBox`), so it is measured exactly.
    func pointSize(_ token: HearthFont, scale: CGFloat = 1) -> CGFloat {
        uiFont(token, weight: .regular, scale: scale).pointSize.rounded(.up)
    }

    /// An action tile's own glyph and its state line, measured exactly (`PanelActionMeasure`).
    func actionMeasure(growth: CGFloat) -> PanelActionMeasure {
        let measurer = self
        return PanelActionMeasure(glyphWidth: { PanelActionGlyph($0, growth: growth).width },
                                  line: { PanelCoreText.exactWidth($0, font: measurer.ctFont(.caption, weight: .regular, scale: $1)) })
    }

    /// One line's height of a token as drawn (ascender + descender + leading), at `scale`.
    func lineHeight(token: HearthFont, weight: Font.Weight, scale: CGFloat = 1) -> CGFloat {
        uiFont(token, weight: weight, scale: scale).lineHeight.rounded(.up)
    }

    /// A line in the system font at a fixed `size` (`Font.system(size:weight:)`, which Dynamic Type
    /// does not scale) with `tracking` after each character, as `.tracking` draws it.
    func systemWidth(_ text: String, size: CGFloat, weight: Font.Weight, tracking: CGFloat = 0) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let font = UIFont.systemFont(ofSize: size, weight: UIFont.Weight(weight))
        return (text as NSString).size(withAttributes: [.font: font, .kern: tracking]).width.rounded(.up) + Self.slack
    }

    /// The same font, as CoreText takes it (UIFont and CTFont are toll-free bridged).
    func ctFont(_ token: HearthFont, weight: Font.Weight, scale: CGFloat) -> CTFont {
        uiFont(token, weight: weight, scale: scale) as CTFont
    }

    /// One line's height in the system font at a fixed `size` (`Font.system(size:weight:)`).
    func systemLineHeight(size: CGFloat, weight: Font.Weight) -> CGFloat {
        UIFont.systemFont(ofSize: size, weight: UIFont.Weight(weight)).lineHeight.rounded(.up)
    }

    /// An SF Symbol as drawn in the system font at a fixed `size` (`Image(systemName:)` with
    /// `.font(.system(size:weight:))`).
    func symbolSize(_ name: String, size: CGFloat, weight: Font.Weight) -> CGSize {
        symbolSize(name, font: UIFont.systemFont(ofSize: size, weight: UIFont.Weight(weight)))
    }

    /// An SF Symbol as drawn in a token's font, at the card's text scale and Dynamic Type size.
    func symbolSize(_ name: String, token: HearthFont, weight: Font.Weight, scale: CGFloat = 1) -> CGSize {
        symbolSize(name, font: uiFont(token, weight: weight, scale: scale))
    }

    private func symbolSize(_ name: String, font: UIFont) -> CGSize {
        let image = UIImage(systemName: name, withConfiguration: UIImage.SymbolConfiguration(font: font))
        let size = image?.size ?? CGSize(width: font.pointSize, height: font.lineHeight)
        return CGSize(width: size.width.rounded(.up), height: size.height.rounded(.up))
    }

    private func uiFont(_ token: HearthFont, weight: Font.Weight, scale: CGFloat) -> UIFont {
        let size = token.pointSize(scale: textScale * scale)
        return PanelFontCache.shared.font(PanelFontKey(token: token, weight: weight, size: size, dynamicType: dynamicType)) {
            let descriptor = UIFontDescriptor(fontAttributes: [.family: "Roboto Flex"])
                .addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: UIFont.Weight(weight)]])
            let base = UIFont(descriptor: descriptor, size: size)
            let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicType))
            return UIFontMetrics(forTextStyle: UIFont.TextStyle(token.textStyle)).scaledFont(for: base, compatibleWith: traits)
        }
    }
}

/// An action's bare glyph at its designed size, or smaller when it is wider than the box the plan
/// allows it ("tv.fill" draws 19 pt wide, the box is 14): its size, and its width as drawn.
struct PanelActionGlyph {
    let size: CGFloat
    let width: CGFloat

    init(_ icon: String, growth: CGFloat) {
        let designed = PanelMetrics.tileActionGlyphSize * growth
        let box = PanelMetrics.tileDiskSize * growth
        func drawn(_ size: CGFloat) -> CGFloat {
            UIImage(systemName: icon,
                    withConfiguration: UIImage.SymbolConfiguration(pointSize: size, weight: .semibold))?.size.width ?? 0
        }
        size = panelGlyphPointSize(designed: designed, box: box, width: drawn)
        width = drawn(size)
    }
}

private struct PanelFontKey: Hashable {
    let token: HearthFont
    let weight: Font.Weight
    let size: CGFloat
    let dynamicType: DynamicTypeSize
}

/// One font per style, size and Dynamic Type size: a page measures many lines in the same few.
private final class PanelFontCache: @unchecked Sendable {
    static let shared = PanelFontCache()
    private let lock = NSLock()
    private var fonts: [PanelFontKey: UIFont] = [:]

    func font(_ key: PanelFontKey, make: () -> UIFont) -> UIFont {
        lock.lock(); defer { lock.unlock() }
        if let font = fonts[key] { return font }
        let font = make()
        fonts[key] = font
        return font
    }
}

extension UIFont.Weight {
    init(_ weight: Font.Weight) {
        switch weight {
        case .ultraLight: self = .ultraLight
        case .thin: self = .thin
        case .light: self = .light
        case .medium: self = .medium
        case .semibold: self = .semibold
        case .bold: self = .bold
        case .heavy: self = .heavy
        case .black: self = .black
        default: self = .regular
        }
    }
}

extension UIFont.TextStyle {
    init(_ style: Font.TextStyle) {
        switch style {
        case .largeTitle: self = .largeTitle
        case .title: self = .title1
        case .title2: self = .title2
        case .title3: self = .title3
        case .headline: self = .headline
        case .subheadline: self = .subheadline
        case .callout: self = .callout
        case .footnote: self = .footnote
        case .caption: self = .caption1
        case .caption2: self = .caption2
        default: self = .body
        }
    }
}

private extension UIContentSizeCategory {
    init(_ size: DynamicTypeSize) {
        switch size {
        case .xSmall: self = .extraSmall
        case .small: self = .small
        case .medium: self = .medium
        case .large: self = .large
        case .xLarge: self = .extraLarge
        case .xxLarge: self = .extraExtraLarge
        case .xxxLarge: self = .extraExtraExtraLarge
        case .accessibility1: self = .accessibilityMedium
        case .accessibility2: self = .accessibilityLarge
        case .accessibility3: self = .accessibilityExtraLarge
        case .accessibility4: self = .accessibilityExtraExtraLarge
        case .accessibility5: self = .accessibilityExtraExtraExtraLarge
        @unknown default: self = .large
        }
    }
}
