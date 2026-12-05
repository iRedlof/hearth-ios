import SwiftUI
import HearthKit

/// Draws a card's text with a tight "…" (`tightEllipsisParts`): every widget's keys, rail detail
/// lines and the Alarm card's door lines, so the ellipsis is one style everywhere.
enum TightEllipsis {
    /// `string` as Text, its "…" drawn tight for type of `pointSize`. VoiceOver reads the string.
    static func text(_ string: String, pointSize: CGFloat) -> Text {
        let parts = tightEllipsisParts(string)
        guard parts.contains(where: \.kerned) else { return Text(verbatim: string) }
        let drawn = parts.reduce(into: AttributedString()) { result, part in
            var run = AttributedString(part.text)
            if part.kerned { run.kern = pointSize * CGFloat(tightEllipsisKerning) }
            result += run
        }
        return Text(drawn).accessibilityLabel(Text(verbatim: string))
    }
}
