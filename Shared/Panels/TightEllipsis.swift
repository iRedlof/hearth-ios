import SwiftUI
import HearthKit

/// Roboto Flex draws "…" (U+2026) as three full-width full stops, so "Locking…" reads as
/// "Locking..." beside Android's tight ellipsis. A card's text that may end in "…" is drawn
/// through this: each "…" is set as three stops kerned together to the tight ellipsis's width.
/// The strings themselves keep the single "…" character.
enum TightEllipsis {
    /// The kerning between the stops, as a share of the type size (matched to Android's "…").
    static let kerning: CGFloat = -0.07
    private static let ellipsis = "…"
    private static let stop = "."

    /// `string` as Text, its "…" drawn tight for type of `pointSize`.
    static func text(_ string: String, pointSize: CGFloat) -> Text {
        guard string.contains(ellipsis) else { return Text(verbatim: string) }
        var result = AttributedString()
        for (index, part) in string.components(separatedBy: ellipsis).enumerated() {
            if index > 0 { result += dots(pointSize) }
            result += AttributedString(part)
        }
        return Text(result).accessibilityLabel(Text(verbatim: string))
    }

    private static func dots(_ pointSize: CGFloat) -> AttributedString {
        var kerned = AttributedString(stop + stop)
        kerned.kern = pointSize * kerning
        return kerned + AttributedString(stop)
    }
}
