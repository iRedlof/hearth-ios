import CoreGraphics

/// The text a tile draws, fitted once in code (Android's `panelGridPlan` with its text measure).
/// Offering SwiftUI every shorter cut of every name and every state-line size (`ViewThatFits`)
/// fanned a page out into thousands of text views; with real lights the widget extension went
/// past 100 MB and iOS ended it, so the widget drew nothing (TestFlight 80).

/// `text` broken between words into at most `lines` lines of `width` (greedy, as text wraps), or
/// nil when it needs more lines. A word wider than a line breaks mid-word into the lines left
/// (as SwiftUI wraps it), so a long one-word name uses both lines before it is cut.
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
        if !current.isEmpty { result.append(current) }
        current = word
        // Too wide for any line: as many characters as fit, line by line.
        while measure(current) > width {
            guard let fit = panelLongestPrefix(current, width: width, measure: measure) else { return nil }
            result.append(String(current.prefix(fit)))
            current = String(current.dropFirst(fit))
        }
        if result.count >= lines { return nil }
    }
    result.append(current)
    return result.count <= lines ? result : nil
}

/// The most characters of `word` that fit `width`, or nil when not even one does.
private func panelLongestPrefix(_ word: String, width: CGFloat, measure: (String) -> CGFloat) -> Int? {
    var count = 0
    for length in 1...word.count where measure(String(word.prefix(length))) <= width { count = length }
    return count > 0 ? count : nil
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

/// How many text views a two-panel body builds across the layouts it offers `ViewThatFits`
/// (`PanelSize.tileChoices`, `PanelSize.rowChoices`), now that each item draws a fixed handful
/// of texts. `WidgetTextBudgetTests` keeps these under budget, so the TestFlight 80 fan-out
/// (thousands of candidate texts, the extension past its memory limit) cannot come back quietly.
public enum PanelTextBudget {
    /// A tile: its fitted name and its state line.
    public static let textsPerTile = 2
    /// An Activity row: time, name (fitted line + its height), who did it (the same), the verb.
    public static let textsPerRow = 6
    /// "+N more".
    public static let moreLine = 1
    /// Activity offers each row count with and without who did it.
    public static let rowVariants = 2
    /// The paged Lights header: its title, the "3 on" pill, "of 35" (or "All off · 35"), and the
    /// "No lights to show" line.
    public static let pagedHeader = 4
}

/// Text views the paged Lights widget builds at `size`: one fixed page of tiles under its header,
/// with no layouts offered to `ViewThatFits`.
public func panelPagedTileTextCount(size: PanelSize) -> Int {
    lightsPageSize(size) * PanelTextBudget.textsPerTile + PanelTextBudget.pagedHeader
}

/// Text views a tile grid of `items` builds at `size`: the one planned layout (`panelTilePlan`, no
/// layouts offered to `ViewThatFits`), at most its largest grid's tiles and "+N more".
public func panelTileTextCount(items: Int, size: PanelSize) -> Int {
    let shown = min(items, size.tileGrids.map(\.capacity).max() ?? 0)
    return shown * PanelTextBudget.textsPerTile + (items > shown ? PanelTextBudget.moreLine : 0)
}

/// Text views a row list of `items` builds at `size`.
public func panelRowTextCount(items: Int, size: PanelSize) -> Int {
    size.rowChoices.reduce(0) { total, limit in
        let shown = min(items, limit)
        return total + PanelTextBudget.rowVariants
            * (shown * PanelTextBudget.textsPerRow + (items > shown ? PanelTextBudget.moreLine : 0))
    }
}
