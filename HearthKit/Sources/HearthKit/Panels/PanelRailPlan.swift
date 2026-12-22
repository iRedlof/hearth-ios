import CoreGraphics

/// F-108b/c (#290, iOS's QA-144 for the panel rails): what a two-panel widget's rail draws at the
/// width and height it has, measured as drawn, never tried in `ViewThatFits`. Its lines are the
/// headline, the detail line and the tertiary detail. When they don't fit they give way WHOLE,
/// lowest priority first: the tertiary detail, then the detail line, then the headline's short form
/// ("4 unavailable" becomes "4"), then the headline smaller down to the 9 pt floor; last, the
/// headline's line drops and the glyph stays. No line overlaps another and none ends in "…".
public struct PanelRailPlan: Sendable, Equatable {
    /// The glyph's and the headline's sizes, and how many detail lines it could keep.
    public let fit: PanelRailFit
    /// The headline's lines as drawn; nil: dropped (VoiceOver still reads it).
    public let word: [String]?
    /// The headline's scale on top of its size (1 unless it had to shrink).
    public let wordScale: CGFloat
    /// The detail lines kept, in order, each as drawn.
    public let details: [PanelRailDetailPlan]

    public init(fit: PanelRailFit, word: [String]?, wordScale: CGFloat, details: [PanelRailDetailPlan]) {
        self.fit = fit; self.word = word; self.wordScale = wordScale; self.details = details
    }
}

/// One detail line as drawn: its lines as broken, at its scale.
public struct PanelRailDetailPlan: Sendable, Equatable {
    public let lines: [String]
    public let scale: CGFloat

    public init(lines: [String], scale: CGFloat) { self.lines = lines; self.scale = scale }
}

/// The rail's fonts as the view draws them.
public struct PanelRailMeasure {
    /// The glyph's drawn height at a point size.
    public let glyphHeight: (CGFloat) -> CGFloat
    /// A headline line's width at a point size.
    public let wordWidth: (String, CGFloat) -> CGFloat
    /// A headline line's height at a point size.
    public let wordLineHeight: (CGFloat) -> CGFloat
    /// A detail line's width at a scale of the detail type.
    public let detailWidth: (String, CGFloat) -> CGFloat
    /// A detail line's height at a scale of the detail type.
    public let detailLineHeight: (CGFloat) -> CGFloat

    public init(glyphHeight: @escaping (CGFloat) -> CGFloat, wordWidth: @escaping (String, CGFloat) -> CGFloat,
                wordLineHeight: @escaping (CGFloat) -> CGFloat, detailWidth: @escaping (String, CGFloat) -> CGFloat,
                detailLineHeight: @escaping (CGFloat) -> CGFloat) {
        self.glyphHeight = glyphHeight; self.wordWidth = wordWidth; self.wordLineHeight = wordLineHeight
        self.detailWidth = detailWidth; self.detailLineHeight = detailLineHeight
    }
}

/// The rail's fixed parts, in points as drawn (the view's metrics times its growth).
public struct PanelRailChrome: Sendable, Equatable {
    public var verticalPadding: CGFloat = 24
    public var glyphGap: CGFloat = 4
    public var detailGap: CGFloat = 3
    /// The two-panel widgets' small glyph: no glyph larger than this; nil: the fit's own size.
    public var glyphCap: CGFloat? = 24
    /// The scale a detail line takes to stay on one line, then (when it may) a further one.
    public var detailShrink: CGFloat = 0.88
    public var lineShrink: CGFloat? = nil
    /// The headline's floor, before the card's text scale (F-108c).
    public var wordFloor: CGFloat = 9

    public init() {}
}

/// F-108c: a headline's one-word short form, or nil when it has none ("Checking…" keeps its words
/// and may shrink). A count keeps its number ("4 unavailable" becomes "4").
public func panelRailShortWord(_ word: String) -> String? {
    if let short = panelRailShortWords[word] { return short }
    let parts = word.split(separator: " ", maxSplits: 1)
    guard parts.count == 2, let number = parts.first, number.allSatisfy(\.isNumber) else { return nil }
    return String(number)
}

private let panelRailShortWords: [String: String] = [
    "No actions": "None", "No batteries": "None", "None yet": "None", "No favourites": "None",
    "No reading": "Waiting", "Can't read": "Offline",
]

/// The first rail, in the order its lines give way, whose lines each fit `width` and whose column
/// fits `height`.
public func panelRailPlan(word: String, wordLines: Int, longWord: Bool, details: [String], width: CGFloat,
                          height: CGFloat, textScale: CGFloat, chrome: PanelRailChrome = PanelRailChrome(),
                          measure: PanelRailMeasure) -> PanelRailPlan {
    let short = panelRailShortWord(word)
    let forms: [PanelRailWordForm] = [.whole(word, wordLines)] + (short.map { [.whole($0, 1)] } ?? [])
        + [.shrunk(word, wordLines)] + (short.map { [.shrunk($0, 1)] } ?? []) + [.dropped]
    let choices = PanelRailFit.choices
    for form in forms {
        for fit in choices {
            let size = (longWord ? fit.longWordSize : fit.wordSize) * textScale
            guard let drawn = panelRailWord(form, size: size, width: width, floor: chrome.wordFloor * textScale,
                                            measure: measure) else { continue }
            let kept = panelRailDetails(details, most: fit.detailLines, width: width, chrome: chrome, measure: measure)
            let glyph = measure.glyphHeight(chrome.glyphCap.map { min(fit.iconSize, $0) } ?? fit.iconSize)
            let wordHeight = CGFloat(drawn.lines?.count ?? 0) * measure.wordLineHeight(size * drawn.scale)
            let detailHeight = kept.isEmpty ? 0 : chrome.detailGap + kept.reduce(0) {
                $0 + CGFloat($1.lines.count) * measure.detailLineHeight($1.scale)
            }
            if chrome.verticalPadding + glyph + chrome.glyphGap + wordHeight + detailHeight <= height + 0.5 {
                return PanelRailPlan(fit: fit, word: drawn.lines, wordScale: drawn.scale, details: kept)
            }
        }
    }
    return PanelRailPlan(fit: choices.last ?? choices[0], word: nil, wordScale: 1, details: [])
}

private enum PanelRailWordForm {
    case whole(String, Int)
    case shrunk(String, Int)
    case dropped
}

/// The headline as `form` draws it in `width`, or nil when that form can't.
private func panelRailWord(_ form: PanelRailWordForm, size: CGFloat, width: CGFloat, floor: CGFloat,
                           measure: PanelRailMeasure) -> (lines: [String]?, scale: CGFloat)? {
    switch form {
    case .dropped:
        return (nil, 1)
    case .whole(let text, let lines):
        return panelWholeWordLines(text, width: width, lines: lines) { measure.wordWidth($0, size) }.map { ($0, 1) }
    case .shrunk(let text, let lines):
        guard size > 0 else { return nil }
        for scale in cpShrinkSteps(from: 1 - CP_SHRINK_STEP, through: Double(floor / size)) {
            let scaled = size * CGFloat(scale)
            if let drawn = panelWholeWordLines(text, width: width, lines: lines, measure: { measure.wordWidth($0, scaled) }) {
                return (drawn, CGFloat(scale))
            }
        }
        return nil
    }
}

/// The most of `lines` (the first `most`) that can each be drawn whole: on one line, a little
/// smaller on one line, or wrapped into the lines the others leave. A line that can't be drawn
/// whole gives way, with the lines after it.
private func panelRailDetails(_ lines: [String], most: Int, width: CGFloat, chrome: PanelRailChrome,
                              measure: PanelRailMeasure) -> [PanelRailDetailPlan] {
    var count = min(most, lines.count)
    while count > 0 {
        let wraps = most - count + 1
        let drawn = lines.prefix(count).compactMap {
            panelRailDetail($0, wraps: wraps, width: width, chrome: chrome, measure: measure)
        }
        if drawn.count == count { return drawn }
        count -= 1
    }
    return []
}

private func panelRailDetail(_ line: String, wraps: Int, width: CGFloat, chrome: PanelRailChrome,
                             measure: PanelRailMeasure) -> PanelRailDetailPlan? {
    let oneLine = [1, chrome.detailShrink] + (chrome.lineShrink.map { [$0] } ?? [])
    for scale in oneLine where measure.detailWidth(line, scale) <= width {
        return PanelRailDetailPlan(lines: [line], scale: scale)
    }
    let scale: CGFloat = wraps > 1 ? 1 : chrome.detailShrink
    return panelWholeWordLines(line, width: width, lines: wraps) { measure.detailWidth($0, scale) }
        .map { PanelRailDetailPlan(lines: $0, scale: scale) }
}
