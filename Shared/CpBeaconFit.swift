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

    /// A deadline line ("Plug in by 4:32 PM", bold): whole on one line or two (`lines`), else
    /// dropped whole; never cut, so its time never shows without its AM/PM (#265 re-review).
    func deadline(_ text: String, lines: Int = 2) -> CpFittedLine? {
        let rule = CpLineRule.deadline(scales: [1, Double(PanelMetrics.promptMessageShrink)])
        return cpFitLine(text, rule: lines > 1 ? rule : CpLineRule(scales: rule.scales, wrapLines: 1, shortens: false),
                         wrap: measure.wrap(.footnote, weight: .bold))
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

/// The body's text fitted to its width (QA-65, F-88, F-89): its detail line's lines, the elapsed
/// title, the status label, and each key's label.
struct CpBodyFit {
    let width: CGFloat
    /// Nil: the speed line can't fit even at its floor, so it is left out whole (still spoken).
    let note: CpNoteLayout?
    private let measure: CpLineMeasure
    private let measurer: PanelTextMeasurer
    private let look: BeaconLook
    private let textScale: CGFloat

    /// The key's sizes before its short form (F-88: one step down, then "Charge").
    private static let keyScales: [Double] = [1, CP_BODY_NOTE_SHRINK]
    /// The elapsed title steps as every held line does (`widgetFormScales`): two lines at a size
    /// before the next size down; or, where the body is short, one line.
    private static func titleRule(_ lines: Int) -> CpLineRule {
        CpLineRule(scales: widgetFormScales, wrapLines: lines, wrapsFirst: true, mustShow: true)
    }
    private static let lineRule = CpLineRule(scales: [1, CP_BODY_NOTE_SHRINK], wrapLines: 2, wrapsFirst: true, cuts: false)

    init(snap: CpSnapshot, width: CGFloat, textScale: CGFloat, dynamicType: DynamicTypeSize, look: BeaconLook) {
        self.width = width
        self.look = look
        self.textScale = textScale
        let measurer = PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType)
        self.measurer = measurer
        measure = CpLineMeasure(width: width, measurer: measurer)
        note = snap.portNote.flatMap { Self.noteLayout($0, width: width, measurer: measurer) }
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

    /// The detail line, whole: on its measured lines and size; or, when it can't fit even at its
    /// floor, left out (VoiceOver still reads it). VoiceOver reads it as one line.
    @ViewBuilder func noteLine(_ portNote: CpPortNote) -> some View {
        if let note {
            CpPortNoteLine(note: CpPortNote(note.text, slowed: portNote.slowed), look: look, lines: note.lines, shrink: note.shrink)
                .fixedSize(horizontal: false, vertical: note.lines > 1)
                .accessibilityLabel(portNote.text)
        } else {
            Color.clear.frame(width: 1, height: 1).accessibilityElement().accessibilityLabel(portNote.text)
        }
    }

    /// The last resort (the largest text, a short widget): the detail line on ONE line, its first
    /// whole form that fits, else its leading whole words; else nothing (F-89 item 3). VoiceOver
    /// reads it whole either way.
    func noteOneLine(_ portNote: CpPortNote) -> CpFittedLine? {
        let room = CpLineMeasure(width: width - Self.noteIcon(measurer: measurer, scale: CGFloat(CP_BODY_NOTE_SHRINK)),
                                 measurer: measurer)
        return cpFitLine(portNote.text, rule: CpLineRule(scales: [1, CP_BODY_NOTE_SHRINK], wrapLines: 1),
                         wrap: room.wrap(.footnote, weight: .semibold))
    }

    /// What ran out, in the status style (F-86): two lines at full size before it steps down.
    func elapsedTitle(_ kind: CpElapsedKind, lines: Int) -> CpFittedLine {
        cpFitShown(kind.title, rule: Self.titleRule(lines), wrap: measure.wrap(.cardHeading, weight: .heavy))
    }

    /// "Refresh to check": whole, or not shown (VoiceOver still reads it).
    func elapsedLine() -> CpFittedLine? {
        cpFitLine(cpElapsedBodyLine, rule: Self.lineRule, wrap: measure.wrap(.callout, weight: .regular))
    }

    /// The status label over the level ("Complete"): whole on its one line, or dropped whole.
    func statusLabel(_ text: String) -> CpFittedLine? {
        cpFitLine(text, rule: CpLineRule(scales: [1], wrapLines: 1, cuts: false), wrap: measure.wrap(.cardHeading, weight: .heavy))
    }

    /// The header's name (F-82, F-88), measured beside the stamp and reload button it shares the row
    /// with: whole at the header's steps, else its leading whole words at the smallest ("Harbor"),
    /// else its first word broken over two lines. Never "…".
    func headerTitle(_ snap: CpSnapshot, smallPrint: Bool) -> CpFittedLine {
        var room = width
        if snap.showsFreshness {
            var freshness = PanelMetrics.reloadButtonSize
            if let time = panelCheckedTime(snap.checkedAt), cardShowsCheckedStamp(smallPrint: smallPrint) {
                let stamp = [snap.working ? "Checking" : "Checked", time]
                    .map { measurer.naturalWidth($0, token: .caption, weight: .regular) }.max() ?? 0
                freshness += stamp + PanelMetrics.stampSpacing
            }
            room -= freshness + PanelMetrics.headerSpacing
        }
        let steps = PanelMetrics.titleShrinkSteps.map(Double.init)
        let wrap = CpLineMeasure(width: max(1, room), measurer: measurer)
            .wrapSystem(size: PanelMetrics.titleSize * textScale, weight: .bold, tracking: 0)
        return cpFitShown(snap.site, rule: CpLineRule(scales: steps, wrapLines: 1, mustShow: true), wrap: wrap)
    }

    /// The sizes of a charger name with no level (the body's hero, heavy system type) whose one
    /// line fits the body's width, largest first.
    func chargerHeroSizes(_ name: String, sizes: [CGFloat]) -> [CGFloat] {
        sizes.filter { measurer.systemWidth(name, size: $0 * textScale, weight: .heavy) <= width }
    }

    /// That name when none of those sizes fits the height: on one line, a step or two smaller,
    /// measured down to its last resort (a charger ID never wraps at its hyphen, nor is it cut).
    func chargerHero(_ name: String) -> CpFittedLine {
        cpFitShown(name, rule: CpLineRule(scales: [1, CP_BODY_NOTE_SHRINK, 0.7], wrapLines: 1, cuts: false),
                   wrap: measure.wrap(.cardHeading, weight: .bold))
    }

    /// The gap between the level and its charger on one line.
    static let levelGap: CGFloat = 8

    /// The charger beside its level on one line (`HearthFont.title3` heavy): whole, a little
    /// smaller, else nil (the level alone).
    func chargerBeside(level: String, charger: String) -> CpFittedLine? {
        let room = width - measurer.width(level, token: .title3, weight: .heavy) - Self.levelGap
        guard room > 0 else { return nil }
        return cpFitLine(charger, rule: CpLineRule(scales: [1, CP_BODY_NOTE_SHRINK], wrapLines: 1, cuts: false),
                         wrap: CpLineMeasure(width: room, measurer: measurer).wrap(.callout, weight: .bold))
    }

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
    /// The countdown to `Date`, or its fixed text.
    case clock(Date, text: String?, size: CGFloat)
    /// A number or a time under the state word ("7.4", "8:00 PM", "—").
    case number(String, size: CGFloat)
    /// The plug count or place in line, the rail's own hero.
    case count(String, size: CGFloat)
    /// A bold line (`names`): fitted.
    case name(CpFittedLine, spoken: String)
    /// A detail line: fitted; `gap` sets it apart from the hero.
    case detail(CpFittedLine, spoken: String, gap: Bool)
}
