import SwiftUI
import UIKit
import HearthKit

/// The scale a compact Thermostat slot draws at against the slot it was designed at (170 pt on the
/// Home Screen, 76 pt on the Lock Screen), and the type and touch rules every layout shares.
struct CtScale {
    /// The slot against the reference slot.
    let s: CGFloat
    /// The Card style's text size (1 on the Lock Screen, where no Card style reaches).
    let textScale: CGFloat

    /// Apple's minimum hit target, and every key here.
    static let touch: CGFloat = 44
    /// Type never scales under this (pt), unless a role is already smaller.
    static let typeFloor: CGFloat = 11
    /// The Home Screen slot the layouts are designed at (a Pro Max small, and medium's height).
    static let homeReference: CGFloat = 170
    /// The Lock Screen slot the accessory layouts are designed at.
    static let lockReference: CGFloat = 76

    static func home(_ size: CGSize, textScale: CGFloat) -> CtScale {
        CtScale(s: size.height / homeReference, textScale: textScale)
    }

    static func lock(_ size: CGSize) -> CtScale { CtScale(s: size.height / lockReference, textScale: 1) }

    /// A role's size in this slot: scaled with the slot, floored, then the Card style's size.
    func type(_ base: CGFloat) -> CGFloat { max(base * s, min(base, Self.typeFloor)) * textScale }

    /// A gap or glyph: scales with the slot, nothing else.
    func pt(_ base: CGFloat) -> CGFloat { base * s }
}

/// A line's size, fitted in code once per layout (never offered to SwiftUI as candidates).
struct CtFit: Equatable {
    let size: CGFloat
    /// The line is still too wide at the type floor, so it is cut with an ellipsis.
    let truncates: Bool
}

/// Roboto Flex at an exact size (the slot decides it; Dynamic Type does not apply, R4), and its
/// width as drawn. Measured with the font itself at that size, as the approved mock measured;
/// `PanelTextMeasurer`'s Dynamic Type metrics shift the result by a point.
enum CtType {
    static let family = "Roboto Flex"
    /// A whole point of slack, so a line measured to fit never wraps again when drawn.
    private static let slack: CGFloat = 1

    static func font(_ size: CGFloat, _ weight: Font.Weight) -> Font {
        Font.custom(family, fixedSize: size).weight(weight)
    }

    static func width(_ text: String, _ size: CGFloat, _ weight: Font.Weight) -> CGFloat {
        guard !text.isEmpty, size > 0 else { return 0 }
        let font = CtFontCache.shared.font(size: size, weight: weight)
        return (text as NSString).size(withAttributes: [.font: font]).width.rounded(.up) + slack
    }

    /// The largest size up to `maximum` at which `text` is at most `width` wide.
    static func fitting(_ text: String, maximum: CGFloat, width: CGFloat, _ weight: Font.Weight) -> CGFloat {
        scaled(maximum, measured: self.width(text, maximum, weight), width: width)
    }

    /// `fitting`, but never under `floor`: a line still too wide there is cut.
    static func fit(_ text: String, maximum: CGFloat, width: CGFloat, _ weight: Font.Weight,
                    floor: CGFloat = CtScale.typeFloor) -> CtFit {
        let size = fitting(text, maximum: maximum, width: width, weight)
        let least = min(floor, maximum)
        return size >= least ? CtFit(size: size, truncates: false) : CtFit(size: least, truncates: true)
    }

    /// `maximum` scaled down so a line `measured` wide at it is at most `width` wide.
    static func scaled(_ maximum: CGFloat, measured: CGFloat, width: CGFloat) -> CGFloat {
        guard measured > width else { return maximum }
        return max(0, (maximum * width / measured).rounded(.down))
    }
}

/// One UIFont per size and weight: a layout measures many lines in the same few.
private final class CtFontCache: @unchecked Sendable {
    static let shared = CtFontCache()

    private struct Key: Hashable {
        let size: CGFloat
        let weight: Font.Weight
    }

    private let lock = NSLock()
    private var fonts: [Key: UIFont] = [:]

    func font(size: CGFloat, weight: Font.Weight) -> UIFont {
        lock.lock(); defer { lock.unlock() }
        let key = Key(size: size, weight: weight)
        if let font = fonts[key] { return font }
        let descriptor = UIFontDescriptor(fontAttributes: [.family: CtType.family])
            .addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: Self.uiWeight(weight)]])
        let font = UIFont(descriptor: descriptor, size: size)
        fonts[key] = font
        return font
    }

    private static func uiWeight(_ weight: Font.Weight) -> UIFont.Weight {
        switch weight {
        case .heavy: .heavy
        case .bold: .bold
        case .semibold: .semibold
        case .medium: .medium
        default: .regular
        }
    }
}
