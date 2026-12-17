import CoreGraphics
import Foundation

// How a held or progress line fits its place (roadmap "Held lines are never dropped", "Key
// phrases never break", Android `KeptPhrases` / the rail's step sizing): the first form, longest
// first, that fits whole on one line or, on the rail, on two lines split at a word; each at the
// full size, then 85 %, then 75 %. A kept phrase never splits (its spaces are no-break),
// and nothing is cut with "…". The view offers these candidates to `ViewThatFits` in this order,
// so the tests that measure them with the card's real font check what the widget draws.

/// One way to draw a line: which form, at what scale of its size, in which lines.
public struct WidgetFormCandidate: Equatable, Sendable {
    public let form: Int
    public let scale: Double
    public let lines: [String]
}

/// The steps a line takes before a shorter form: full size, 85 %, 75 %.
public let widgetFormScales: [Double] = [1, 0.85, 0.75]

/// Every candidate for `forms` (longest first) in the order they are tried.
public func widgetFormCandidates(_ forms: [String], wrapLines: Int, scales: [Double] = widgetFormScales) -> [WidgetFormCandidate] {
    let kept = forms.map(widgetKeepPhrases)
    var result: [WidgetFormCandidate] = []
    // A longer form on the rail's two lines is worth more than a shorter one on one ("the rail
    // line may wrap to 2 lines during a step"): each form tries one line, then two, before the next.
    for scale in scales {
        for (index, form) in kept.enumerated() {
            result.append(WidgetFormCandidate(form: index, scale: scale, lines: [form]))
            if wrapLines >= 2, let split = widgetBalancedSplit(form) {
                result.append(WidgetFormCandidate(form: index, scale: scale, lines: [split.0, split.1]))
            }
        }
    }
    return result
}

/// `text` split into two lines at the ordinary space that balances them best; nil with no
/// ordinary space (a kept phrase's no-break spaces never split). The " · " separator may break.
public func widgetBalancedSplit(_ text: String) -> (String, String)? {
    let characters = Array(text)
    var best: (Int, Int)?
    for (index, character) in characters.enumerated() where character == " " {
        let left = index, right = characters.count - index - 1
        let imbalance = abs(left - right)
        if best.map({ imbalance < $0.1 }) ?? true { best = (index, imbalance) }
    }
    guard let (index, _) = best else { return nil }
    var first = String(characters[..<index]), second = String(characters[(index + 1)...])
    // A line never starts with the separator's dot: it stays at the end of the first line.
    if second.hasPrefix("· ") { first += " ·"; second = String(second.dropFirst(2)) }
    return (first, second)
}

/// The first candidate whose every line fits `width` (`measure`: a line's width at a scale).
public func widgetFirstFitting(_ candidates: [WidgetFormCandidate], width: CGFloat,
                               measure: (String, Double) -> CGFloat) -> WidgetFormCandidate? {
    candidates.first { candidate in candidate.lines.allSatisfy { measure($0, candidate.scale) <= width } }
}
