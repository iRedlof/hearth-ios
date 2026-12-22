import CoreGraphics

/// F-108d (#290): what a widget's header draws in the width it has. At large Dynamic Type things
/// give way whole, lowest priority first: the title steps down a little, then the "Checked" stamp
/// drops (↻ always stays), then the title wraps its whole words onto two lines. The title is never
/// pushed out of view. Measured as drawn (F-100), never tried in `ViewThatFits`.
public struct PanelHeaderFit: Sendable, Equatable {
    public let showsStamp: Bool
    /// The index into the header's title steps.
    public let titleStep: Int
    /// The title's lines as broken; one line unless it had to wrap.
    public let titleLines: [String]

    public init(showsStamp: Bool, titleStep: Int, titleLines: [String]) {
        self.showsStamp = showsStamp; self.titleStep = titleStep; self.titleLines = titleLines
    }
}

/// The first header that fits `width`. `stampRoom` is the freshness cluster's width with its stamp
/// (nil: no stamp to show), `reloadRoom` with ↻ alone (nil: nothing to check yet); `gap` sits
/// between the title and the cluster; `titleTrailing` is what follows the title (a link's "›").
/// `titleWidth` measures a line of the title at a step as drawn.
public func panelHeaderFit(title: String, width: CGFloat, titleSteps: Int, stampRoom: CGFloat?,
                           reloadRoom: CGFloat?, gap: CGFloat, titleTrailing: CGFloat,
                           titleWidth: (_ text: String, _ step: Int) -> CGFloat) -> PanelHeaderFit {
    let steps = Array(0..<max(titleSteps, 1))
    let bare = (reloadRoom.map { width - $0 - gap } ?? width) - titleTrailing
    let rooms: [(stamp: Bool, room: CGFloat)] =
        (stampRoom.map { [(true, width - $0 - gap - titleTrailing)] } ?? []) + [(false, bare)]
    for candidate in rooms {
        for step in steps where titleWidth(title, step) <= candidate.room {
            return PanelHeaderFit(showsStamp: candidate.stamp, titleStep: step, titleLines: [title])
        }
    }
    for step in steps {
        if let lines = panelWholeWordLines(title, width: bare, lines: PanelHeaderLimits.titleLines,
                                           measure: { titleWidth($0, step) }) {
            return PanelHeaderFit(showsStamp: false, titleStep: step, titleLines: lines)
        }
    }
    // A single word wider than the header even at its smallest step: two lines, broken by its
    // letters as text wraps, never "…".
    return PanelHeaderFit(showsStamp: false, titleStep: steps.last ?? 0, titleLines: [title])
}

public enum PanelHeaderLimits {
    /// The most lines a header's title takes.
    public static let titleLines = 2
}

/// F-108d: a fix key's label as drawn in `room` (the key's width inside its padding) and `height`
/// (the key's): each of `forms` ("Open Settings", then "Settings") with its arrow, then without
/// it; then the shortest form smaller, in steps, down to the key's readability floor. At large
/// type its line is taller than the key, so every form is first set at the largest step whose
/// line fits the key's height (the arrow only at full size). Never "…", never past the key.
public struct PanelKeyFit: Sendable, Equatable {
    public let text: String
    public let scale: Double
    public let icon: Bool

    public init(text: String, scale: Double, icon: Bool) {
        self.text = text; self.scale = scale; self.icon = icon
    }
}

public func panelFixKeyFit(forms: [String], room: CGFloat, iconRoom: CGFloat, height: CGFloat,
                           lineHeight: (_ scale: Double) -> CGFloat,
                           width: (_ text: String, _ scale: Double) -> CGFloat) -> PanelKeyFit {
    let steps = [1] + cpShrinkSteps(from: 1 - CP_SHRINK_STEP, through: CP_KEY_FLOOR)
    let top = steps.first { lineHeight($0) <= height } ?? CP_KEY_FLOOR
    for form in forms {
        let natural = width(form, top)
        if top == 1, natural + iconRoom <= room { return PanelKeyFit(text: form, scale: top, icon: true) }
        if natural <= room { return PanelKeyFit(text: form, scale: top, icon: false) }
    }
    let shortest = forms.last ?? ""
    for scale in steps where scale < top && width(shortest, scale) <= room {
        return PanelKeyFit(text: shortest, scale: scale, icon: false)
    }
    return PanelKeyFit(text: shortest, scale: CP_KEY_FLOOR, icon: false)
}

/// `text` broken between whole words into at most `lines` lines of `width`, or nil when it can't
/// be without breaking a word.
public func panelWholeWordLines(_ text: String, width: CGFloat, lines: Int,
                                measure: (String) -> CGFloat) -> [String]? {
    guard let wrapped = panelWrappedLines(text, width: width, lines: lines, measure: measure) else { return nil }
    let words = text.split(separator: " ").joined(separator: " ")
    return wrapped.joined(separator: " ") == words ? wrapped : nil
}

/// F-108d: what the Lights header draws in its width: "Lights ›", its count ("3 on" "of 35"),
/// the stamp and ↻. Things give way whole, lowest priority first: the stamp drops, then the
/// count; "Lights ›" and ↻ always stay.
public struct LightsHeaderFit: Sendable, Equatable {
    public let showsStamp: Bool
    public let showsCount: Bool

    public init(showsStamp: Bool, showsCount: Bool) { self.showsStamp = showsStamp; self.showsCount = showsCount }
}

/// `title` is "Lights ›"'s width, `count` the count's (nil: none to show), `stampRoom` and
/// `reloadRoom` the freshness cluster's with and without its stamp (nil: none); `gap` sits
/// between the title and the count, `minimumGap` before the cluster.
public func lightsHeaderFit(width: CGFloat, title: CGFloat, count: CGFloat?, stampRoom: CGFloat?, reloadRoom: CGFloat?,
                            gap: CGFloat, minimumGap: CGFloat) -> LightsHeaderFit {
    func fits(stamp: Bool, count shown: Bool) -> Bool {
        let cluster = (stamp ? stampRoom : reloadRoom).map { $0 + minimumGap } ?? 0
        let counted = shown ? (count.map { gap + $0 } ?? 0) : 0
        return title + counted + cluster <= width
    }
    let counted = count != nil
    let tries = ([(true, counted), (false, counted)] + (counted ? [(false, false)] : []))
        .filter { stamp, _ in !stamp || stampRoom != nil }
    for (stamp, shown) in tries where fits(stamp: stamp, count: shown) {
        return LightsHeaderFit(showsStamp: stamp, showsCount: shown)
    }
    return LightsHeaderFit(showsStamp: false, showsCount: false)
}
