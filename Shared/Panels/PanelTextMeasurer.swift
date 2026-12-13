import SwiftUI
import UIKit
import HearthKit

/// Widths of a tile's two texts as drawn: the name (footnote, bold) and the state line (caption),
/// in Roboto Flex at the card's text scale and the current Dynamic Type size. The tile grid fits
/// its text with these once per layout (`panelFittedText`, `panelReadingPlan`).
struct PanelTextMeasurer {
    let textScale: CGFloat
    let dynamicType: DynamicTypeSize

    /// A whole point of slack, so a line measured to fit never wraps again when drawn.
    private static let slack: CGFloat = 1

    func name(_ text: String) -> CGFloat { width(text, font: font(.footnote, style: .footnote, weight: .bold, scale: 1)) }
    func reading(_ text: String, scale: CGFloat) -> CGFloat {
        width(text, font: font(.caption, style: .caption1, weight: .regular, scale: scale))
    }

    private func width(_ text: String, font: UIFont) -> CGFloat {
        guard !text.isEmpty else { return 0 }
        return (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + Self.slack
    }

    private func font(_ token: HearthFont, style: UIFont.TextStyle, weight: UIFont.Weight, scale: CGFloat) -> UIFont {
        let size = token.pointSize(scale: textScale * scale)
        let descriptor = UIFontDescriptor(fontAttributes: [.family: "Roboto Flex"])
            .addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
        let base = UIFont(descriptor: descriptor, size: size)
        let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(dynamicType))
        return UIFontMetrics(forTextStyle: style).scaledFont(for: base, compatibleWith: traits)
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
