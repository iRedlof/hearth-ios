import SwiftUI
import HearthKit

// The ChargePoint widget's text, measured once per layout with the card's own fonts (QA-65, F-88,
// F-89): each line the way it is drawn, at the size and on the lines it is drawn on
// (`panelWrappedLines`), then drawn as measured (`CpFittedText`). Never "…", never a fragment
// ending on a function word, and nothing offered to `ViewThatFits` line by line (TestFlight 80).

/// A line measured for a width: a `HearthFont` token, or the system font the rail's words use.
struct CpLineMeasure {
    let width: CGFloat
    let measurer: PanelTextMeasurer

    func wrap(_ token: HearthFont, weight: Font.Weight) -> (String, Double, Int) -> [String]? {
        let width = width, measurer = measurer
        return { text, scale, lines in
            panelWrappedLines(text, width: width, lines: lines) {
                measurer.width($0, token: token, weight: weight, scale: CGFloat(scale))
            }
        }
    }

    func wrapSystem(size: CGFloat, weight: Font.Weight, tracking: CGFloat) -> (String, Double, Int) -> [String]? {
        let width = width, measurer = measurer
        return { text, scale, lines in
            panelWrappedLines(text, width: width, lines: lines) {
                measurer.systemWidth($0, size: size * CGFloat(scale), weight: weight, tracking: tracking)
            }
        }
    }
}

/// The rail's lines fitted to its width (QA-65, F-89 items 2 and 4).
struct CpRailLines {
    private let measure: CpLineMeasure
    private let textScale: CGFloat

    /// A bold line (`names`): full size, then `promptMessageShrink`; an instruction may wrap.
    private static func nameRule(_ lines: Int) -> CpLineRule {
        CpLineRule(scales: [1, Double(PanelMetrics.promptMessageShrink)], wrapLines: lines)
    }
    /// A detail line (`BeaconRailDetailLine`): full size, then `railDetailShrink`; wrapped at full size.
    private static func detailRule(_ lines: Int) -> CpLineRule {
        CpLineRule(scales: [1, Double(PanelMetrics.railDetailShrink)], wrapLines: lines)
    }
    /// The rail's state word and its hero in words ("Done charging"): whole, never squeezed, never
    /// cut to its first word. A step or two smaller on one line, then whole on two lines at each
    /// size down to `railWordShrink`; in the compact rail (the room is short) one line first, at
    /// every size down to `railWordShrink`, before it takes two.
    private static let wordScales: [Double] = [1, 0.9, 0.8, 0.7, Double(PanelMetrics.railWordShrink)]
    private static let wordRules = [
        CpLineRule(scales: [1, 0.9, 0.8], wrapLines: 2, wrapScale: 0.8, cuts: false),
        CpLineRule(scales: [0.7], wrapLines: 2, wrapScale: 0.7, cuts: false),
    ]
    /// The hero's own floor (`railWordShrink`), not the text floor.
    private static let lastWordRule = CpLineRule(scales: [Double(PanelMetrics.railWordShrink)], wrapLines: 2,
                                                 wrapScale: Double(PanelMetrics.railWordShrink), cuts: false,
                                                 mustShow: true, least: Double(PanelMetrics.railWordShrink))
    private static let compactWordRule = CpLineRule(scales: wordScales, wrapLines: 2,
                                                    wrapScale: Double(PanelMetrics.railWordShrink), cuts: false,
                                                    mustShow: true, least: Double(PanelMetrics.railWordShrink))

    init(width: CGFloat, textScale: CGFloat, dynamicType: DynamicTypeSize) {
        measure = CpLineMeasure(width: width, measurer: PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType))
        self.textScale = textScale
    }

    func name(_ text: String, lines: Int = 1) -> CpFittedLine? {
        cpFitLine(text, rule: Self.nameRule(lines), wrap: measure.wrap(.footnote, weight: .bold))
    }

    func detail(_ text: String, lines: Int) -> CpFittedLine? {
        cpFitLine(text, rule: Self.detailRule(lines), wrap: measure.wrap(.footnote, weight: .regular))
    }

    /// A word in the rail's heavy system type at `size` (before the card's text scale).
    func word(_ text: String, size: CGFloat, compact: Bool) -> CpFittedLine {
        let wrap = measure.wrapSystem(size: size * textScale, weight: .heavy, tracking: PanelMetrics.railWordTracking)
        for rule in compact ? [] : Self.wordRules {
            if let fit = cpFitLine(text, rule: rule, wrap: wrap) { return fit }
        }
        return cpFitShown(text, rule: compact ? Self.compactWordRule : Self.lastWordRule, wrap: wrap)
    }

    /// The account at the rail's foot: whole, a little smaller, else not shown.
    func account(_ name: String) -> CpFittedLine? {
        cpFitLine(name, rule: CpLineRule(scales: [1, Double(PanelMetrics.promptMessageShrink)], wrapLines: 1, cuts: false),
                  wrap: CpLineMeasure(width: measure.width - accountGlyph, measurer: measure.measurer)
                    .wrap(.footnote, weight: .regular))
    }

    /// The person glyph's box (`CpRailLines.accountGlyphBox`) and its gap before the name.
    private var accountGlyph: CGFloat {
        Self.accountGlyphBox(measure.measurer, textScale: textScale) + PanelMetrics.noticeGap
    }

    /// The person glyph is drawn in a box its caption point size wide (`HearthFont.caption.font`:
    /// Dynamic Type, not the card's text scale), so the name beside it is measured exactly.
    static func accountGlyphBox(_ measurer: PanelTextMeasurer, textScale: CGFloat) -> CGFloat {
        (measurer.pointSize(.caption, scale: 1 / textScale) * accountGlyphAspect).rounded(.up)
    }
    /// The person glyph is a little wider than its point size; the bolt is narrower than its own.
    private static let accountGlyphAspect: CGFloat = 1.2
}

/// The body's text fitted to its width (QA-65, F-88, F-89): its header title and each key's label.
/// The speed line's layout (`noteLayout`) and the level gap are the one card's too.
struct CpBodyFit {
    let width: CGFloat
    private let measure: CpLineMeasure
    private let measurer: PanelTextMeasurer
    private let look: BeaconLook
    private let textScale: CGFloat

    /// The key's sizes before its short form (F-88: one step down, then "Charge").
    private static let keyScales: [Double] = [1, CP_BODY_NOTE_SHRINK]
    init(snap: CpSnapshot, width: CGFloat, textScale: CGFloat, dynamicType: DynamicTypeSize, look: BeaconLook) {
        self.width = width
        self.look = look
        self.textScale = textScale
        let measurer = PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType)
        self.measurer = measurer
        measure = CpLineMeasure(width: width, measurer: measurer)
    }

    /// `CpPortNoteLine`'s bolt (caption, bold, at the card's text scale × `scale` and the Dynamic
    /// Type size) and its gap, measured as drawn.
    static func noteIcon(measurer: PanelTextMeasurer, scale: CGFloat) -> CGFloat {
        CpPortNoteLine.iconBox(measurer, shrink: scale) + CpPortNoteLine.iconGap
    }

    /// The detail line's lines and size, measured on the lines it is drawn on, and its text broken
    /// where it was measured (F-89 items 2, 8): drawn with those breaks, SwiftUI's own line
    /// breaking (which moves words down to avoid a short last line) can't differ from the fit.
    static func noteLayout(_ note: CpPortNote, width: CGFloat, measurer: PanelTextMeasurer) -> CpNoteLayout? {
        let text = cpKeepTimes(note.text)
        let broken = { (scale: Double, lines: Int) -> [String]? in
            panelWrappedLines(text, width: width - noteIcon(measurer: measurer, scale: CGFloat(scale)), lines: lines) {
                measurer.width($0, token: .footnote, weight: .semibold, scale: CGFloat(scale))
            }.flatMap { cpBreaksBetweenWords($0, of: text) ? $0 : nil }
        }
        guard let layout = cpBodyNoteLayout(fits: { broken($0, $1) != nil }) else { return nil }
        let drawn = broken(layout.shrink, layout.lines)?.joined(separator: "\n") ?? text
        return CpNoteLayout(lines: layout.lines, shrink: CGFloat(layout.shrink), text: drawn)
    }

    /// The header's name (F-82, F-88), measured beside the stamp and reload button it shares the row
    /// with: whole at the header's steps, else its leading whole words at the smallest ("Harbor"),
    /// else its first word broken over two lines. Never "…".
    func headerTitle(_ snap: CpSnapshot, form: CpHeaderForm = .full, smallPrint: Bool) -> CpFittedLine {
        let steps = PanelMetrics.titleShrinkSteps.map(Double.init)
        return cpFitShown(snap.site, rule: CpLineRule(scales: steps, wrapLines: 1, mustShow: true),
                          wrap: titleWrap(snap, form: form, smallPrint: smallPrint))
    }

    /// Breaks the header's name in the room that `form` leaves it.
    private func titleWrap(_ snap: CpSnapshot, form: CpHeaderForm, smallPrint: Bool) -> (String, Double, Int) -> [String]? {
        var room = width
        if snap.showsFreshness, form != .bare {
            var freshness = PanelMetrics.reloadButtonSize
            if form == .full, let time = panelCheckedTime(snap.checkedAt), cardShowsCheckedStamp(smallPrint: smallPrint) {
                let stamp = [snap.working ? "Checking" : "Checked", time]
                    .map { measurer.naturalWidth($0, token: .caption, weight: .regular) }.max() ?? 0
                freshness += stamp + PanelMetrics.stampSpacing
            }
            room -= freshness + PanelMetrics.headerSpacing
        }
        return CpLineMeasure(width: max(1, room), measurer: measurer)
            .wrapSystem(size: PanelMetrics.titleSize * textScale, weight: .bold, tracking: 0)
    }

    /// The header forms this width takes: the time, then ↻, is given up before the title breaks or shortens, as in every
    /// header (F-108d). The last form stays whatever its title does.
    func headerForms(_ snap: CpSnapshot, smallPrint: Bool) -> [CpHeaderForm] {
        let forms = snap.headerForms
        return forms.filter { form in
            form == forms.last || cpShowsWhole(headerTitle(snap, form: form, smallPrint: smallPrint), of: snap.site,
                                               wrap: titleWrap(snap, form: form, smallPrint: smallPrint))
        }
    }

    /// The gap between the level and its charger on one line.
    static let levelGap: CGFloat = 8

    /// The keys the row draws: all of them, or while a command runs (`running`, from the state
    /// that draws it) only its own key, the Live Activity's way (QA-73). All of them when the
    /// running command has no key on the card.
    static func rowKeys(_ snap: CpSnapshot, running: String?) -> [CpKey] {
        guard let running else { return snap.keys }
        let own = snap.keys.filter { $0.command == running }
        return own.isEmpty ? snap.keys : own
    }

    /// A label's room in a row of `count` keys that fill the row equally.
    func keyShare(of count: Int) -> CGFloat {
        (width - PanelMetrics.keySpacing * CGFloat(max(0, count - 1))) / CGFloat(max(1, count))
            - 2 * PanelMetrics.keyHorizontalPadding
    }

    /// A label's room beside the narrow "Open app" key, which is as wide as its word.
    var keyShareBesideOpen: CGFloat {
        let open = measurer.width(cpOpenAppKeyLabel, token: .groupLabel, weight: PanelMetrics.keyLabelWeight)
            + 2 * PanelMetrics.keyNarrowPadding
        return width - open - PanelMetrics.keySpacing - 2 * PanelMetrics.keyHorizontalPadding
    }

    /// Whether a key's label fits `share` at or above its floor (its fit's lines measured again).
    func keyFits(command: String, label: String, working: Bool, share: CGFloat) -> Bool {
        let fit = key(command: command, label: label, working: working, share: share)
        return fit.text.split(separator: "\n").allSatisfy {
            measurer.width(String($0), token: .groupLabel, weight: PanelMetrics.keyLabelWeight, scale: CGFloat(fit.scale)) <= share
        }
    }

    /// A key's label in a row of `count` (F-88, F-89 items 1 and 6): a long label beside another
    /// key may take two lines, when two fit the key's height.
    func key(command: String, label: String, working: Bool, of count: Int) -> CpFittedLine {
        key(command: command, label: label, working: working, share: keyShare(of: count))
    }

    /// A key's label in `share` of the row, never below the key's floor (`CP_KEY_FLOOR`).
    func key(command: String, label: String, working: Bool, share: CGFloat) -> CpFittedLine {
        let wrapLines = label.count > cpSharedRowKeyLabelLimit ? PanelMetrics.keyWrapLines : 1
        let measurer = measurer
        return cpKeyFit(command: command, label: label, working: working, scales: Self.keyScales,
                        wrapLines: wrapLines) { text, scale, lines in
            guard let broken = panelWrappedLines(text, width: share, lines: lines, measure: {
                measurer.width($0, token: .groupLabel, weight: PanelMetrics.keyLabelWeight, scale: CGFloat(scale))
            }) else { return nil }
            // Two lines only when both fit the key's height.
            let height = measurer.lineHeight(token: .groupLabel, weight: PanelMetrics.keyLabelWeight, scale: CGFloat(scale))
            return broken.count == 1 || CGFloat(broken.count) * height <= PanelMetrics.keyHeight ? broken : nil
        }
    }
}

/// The body's detail line as measured: its lines, its size, and its text broken into those lines.
struct CpNoteLayout {
    let lines: Int
    let shrink: CGFloat
    let text: String
}

/// A fitted line drawn as measured: its lines as broken, at its scale. VoiceOver reads `spoken`
/// (the whole line, never its shortened form: F-89 item 5).
struct CpFittedText: View {
    let fit: CpFittedLine
    let token: HearthFont
    var weight: Font.Weight = .regular
    let textScale: CGFloat
    let spoken: String
    @Environment(\.dynamicTypeSize) private var dynamicType

    var body: some View {
        TightEllipsis.text(fit.text, pointSize: token.pointSize(scale: textScale * CGFloat(fit.scale)))
            .font(token.font(scale: textScale * CGFloat(fit.scale)).weight(weight))
            .lineLimit(fit.lines)
            // A last guard only (the line was measured to fit, with a point of slack), never under
            // the readability floor.
            .minimumScaleFactor(CpFittedText.guard(fit.scale, floor: CP_TEXT_FLOOR))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(spoken)
            .cpProbeLine("text", fit.text, spoken: spoken, scale: fit.scale, floor: CP_TEXT_FLOOR) { [fit, token, weight, textScale, dynamicType] in
                let measurer = PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType)
                return fit.text.split(separator: "\n").map {
                    measurer.width(String($0), token: token, weight: weight, scale: CGFloat(fit.scale))
                }.max() ?? 0
            }
    }

    static let guardShrink: CGFloat = 0.9

    /// The guard's shrink for a line drawn at `scale`: a little, never below `floor` of its size.
    static func `guard`(_ scale: Double, floor: Double) -> CGFloat {
        min(1, max(guardShrink, CGFloat(floor / max(scale, 0.01))))
    }
}

/// A fitted word in the rail's heavy system type at `size` (before the card's text scale).
struct CpFittedWord: View {
    let fit: CpFittedLine
    let size: CGFloat
    let ink: Color
    let textScale: CGFloat
    let spoken: String

    var body: some View {
        Text(verbatim: fit.text)
            .font(.system(size: size * textScale * CGFloat(fit.scale), weight: .heavy))
            .tracking(PanelMetrics.railWordTracking)
            .foregroundStyle(ink)
            .lineLimit(fit.lines)
            // The hero's own floor.
            .minimumScaleFactor(CpFittedText.guard(fit.scale, floor: Double(PanelMetrics.railWordShrink)))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(spoken)
            .cpProbeLine("text", fit.text, spoken: spoken, scale: fit.scale, floor: Double(PanelMetrics.railWordShrink)) { [fit, size, textScale] in
                let measurer = PanelTextMeasurer(textScale: textScale, dynamicType: .large)
                return fit.text.split(separator: "\n").map {
                    measurer.systemWidth(String($0), size: size * textScale * CGFloat(fit.scale), weight: .heavy,
                                         tracking: PanelMetrics.railWordTracking)
                }.max() ?? 0
            }
    }
}

/// One rail line, as `CpBeaconView` draws it, in order under the logo.
enum CpRailItem {
    /// A word in the rail's heavy type (the state word, a hero in words): fitted.
    case word(CpFittedLine, size: CGFloat, spoken: String)
    /// A number under the state word (the count under "Join").
    case number(String, size: CGFloat)
    /// The plug count or place in line, the rail's own hero.
    case count(String, size: CGFloat)
    /// A bold line (`names`): fitted.
    case name(CpFittedLine, spoken: String)
    /// A detail line: fitted; `gap` sets it apart from the hero.
    case detail(CpFittedLine, spoken: String, gap: Bool)
}
