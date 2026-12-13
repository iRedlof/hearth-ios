import CoreGraphics

/// The text a tile draws, fitted once in code (Android's `panelGridPlan` with its text measure).
/// Offering SwiftUI every shorter cut of every name and every state-line size (`ViewThatFits`)
/// fanned a page out into thousands of text views; with real lights the widget extension went
/// past 100 MB and iOS ended it, so the widget drew nothing (TestFlight 80).

/// `text` broken between words into at most `lines` lines of `width` (greedy, as text wraps), or
/// nil when it needs more lines or a single word is wider than a line.
public func panelWrappedLines(_ text: String, width: CGFloat, lines: Int,
                              measure: (String) -> CGFloat) -> [String]? {
    let words = text.split(separator: " ").map(String.init)
    guard !words.isEmpty, lines > 0 else { return nil }
    var result: [String] = []
    var current = ""
    for word in words {
        let candidate = current.isEmpty ? word : current + " " + word
        if measure(candidate) <= width {
            current = candidate
            continue
        }
        guard !current.isEmpty, measure(word) <= width else { return nil }
        result.append(current)
        current = word
    }
    result.append(current)
    return result.count <= lines ? result : nil
}

/// `text` as drawn in `lines` lines of `width`, the lines joined by "\n": whole when it fits,
/// else the longest tight cut that does (`tightTruncationCandidates`, ending in "…"); the
/// shortest cut when none does.
public func panelFittedText(_ text: String, width: CGFloat, lines: Int, measure: (String) -> CGFloat) -> String {
    let candidates = tightTruncationCandidates(text)
    for candidate in candidates {
        if let wrapped = panelWrappedLines(candidate, width: width, lines: lines, measure: measure) {
            return wrapped.joined(separator: "\n")
        }
    }
    return candidates.last ?? text
}

/// The state lines a page of tiles draws: the largest of `scales` at which every tile's
/// shortest line fits `slotWidth` (so the tiles read as one set; the last scale when none fits),
/// and at that scale each tile's most complete line that fits (its last line otherwise).
/// `readingLines` are each tile's lines, most complete first; an empty list draws no line.
public func panelReadingPlan(_ readingLines: [[String]], slotWidth: CGFloat, scales: [CGFloat],
                             measure: (String, CGFloat) -> CGFloat) -> (scale: CGFloat, lines: [String]) {
    let shortest = readingLines.compactMap(\.last)
    let scale = scales.first { scale in shortest.allSatisfy { measure($0, scale) <= slotWidth } } ?? scales.last ?? 1
    let lines = readingLines.map { lines in
        lines.first { measure($0, scale) <= slotWidth } ?? lines.last ?? ""
    }
    return (scale, lines)
}
