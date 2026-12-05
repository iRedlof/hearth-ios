import SwiftUI
import HearthKit

/// Text that is cut, when it must be, with the card's tight "…" (`TightEllipsis`) instead of the
/// font's wide one. It takes up to `lines` lines; a text that does not fit loses characters from
/// its end until it does. SwiftUI's own truncation draws Roboto Flex's "…" as three spaced stops.
///
/// Each shorter candidate is offered to `ViewThatFits`, which keeps the first that fits: in width
/// for one line, in the height of `lines` lines otherwise.
struct TightTruncatedText: View {
    let text: String
    let token: HearthFont
    var weight: Font.Weight = .regular
    var lines = 1
    @Environment(\.cardTextScale) private var textScale

    private var font: Font { token.font(scale: textScale).weight(weight) }
    private var pointSize: CGFloat { token.pointSize(scale: textScale) }

    var body: some View {
        if lines <= 1 {
            ViewThatFits(in: .horizontal) {
                ForEach(candidates, id: \.self) { draw($0).lineLimit(1) }
                draw(candidates.last ?? text).lineLimit(1)
            }
        } else {
            // A name that fits one line keeps one line's height.
            ViewThatFits(in: .horizontal) {
                draw(text).lineLimit(1).fixedSize()
                lineBox
            }
        }
    }

    /// `lines` lines tall: the candidates are tried against that height.
    private var lineBox: some View {
        Text(Array(repeating: "X", count: lines).joined(separator: "\n")).font(font)
            .lineLimit(lines).hidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .topLeading) {
                ViewThatFits(in: .vertical) {
                    ForEach(candidates, id: \.self) { draw($0).fixedSize(horizontal: false, vertical: true) }
                    draw(candidates.last ?? text).lineLimit(lines)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(text)
    }

    private func draw(_ string: String) -> some View {
        TightEllipsis.text(string, pointSize: pointSize).font(font).multilineTextAlignment(.leading)
            .accessibilityLabel(text)
    }

    /// The text, then ever shorter cuts of it, each ending in "…".
    private var candidates: [String] { tightTruncationCandidates(text) }
}
