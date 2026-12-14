import SwiftUI
import UIKit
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

    /// One line of a tile's name as drawn (Roboto Flex's ascender + descender + leading).
    var nameLineHeight: CGFloat { uiFont(.footnote, weight: .bold, scale: 1).lineHeight.rounded(.up) }

    func width(_ text: String, token: HearthFont, weight: Font.Weight, scale: CGFloat = 1) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        let font = uiFont(token, weight: weight, scale: scale)
        return (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + Self.slack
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

private extension UIFont.Weight {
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

private extension UIFont.TextStyle {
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
