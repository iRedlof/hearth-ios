import SwiftUI
import UIKit
import HearthKit

/// QA-73 / F-97: the one card's layout, measured once in code with the fonts it is drawn in
/// (the #265 way: `panelWrappedLines`, `cpFitLine`, `cpKeyFit`), never offered to SwiftUI as
/// candidates (the WidgetKit memory cap). Every line is whole or dropped whole, never "…";
/// VoiceOver reads the card's full text (`CpCardModel.spoken`).
struct CpCardFit {
    // MARK: Rail
    let word: CpFittedLine
    let wordSize: CGFloat
    let heroSize: CGFloat
    /// The hero's drawn width at `heroSize` (a countdown is framed to it).
    let heroWidth: CGFloat
    let strong: [CpFittedLine]
    let note: CpFittedLine?
    let account: CpFittedLine?

    // MARK: Body
    let site: CpFittedLine
    /// The "Checked" stamp beside the site (it gives way before the site's word would break).
    let showsStamp: Bool
    let showsLabel: Bool
    let label: CpFittedLine?
    let bodyHeroSize: CGFloat
    /// The hero beside its detail on one line (charging, or a tall speed line).
    let heroBeside: Bool
    let showsDetail: Bool
    let floorRows: Int
    /// The levels drawn, in order: every level by name while all fit, else the most free first.
    let floorOrder: [Int]
    /// Levels left out ("+2 more levels"), 0: none.
    let floorsMore: Int
    let floorRowHeight: CGFloat
    let floorBar: CGFloat
    let floorFont: CGFloat
    /// The "+N more levels" line's own height (its text's line, never squeezed to a level row's).
    let floorMoreHeight: CGFloat
    /// A level row's columns: the level's name, the bar and the count, measured here once so no
    /// row needs a reader of its own.
    let floorLevelWidth: CGFloat
    let floorCountWidth: CGFloat
    let floorBarWidth: CGFloat
    let status: CpFittedLine?
    let statusLine: CpFittedLine?
    let noteLayout: CpNoteLayout?
    let warning: CpFittedLine?
    let caption: CpFittedLine?
    let keys: [CpFittedLine]
    /// A running command's key, measured with its spinner (`cpKeyFit(working: true)`), and whether
    /// the spinner fits beside it (it gives way first). Nil: no command runs.
    let workingKey: CpFittedLine?
    let workingSpinner: Bool
    let keyType: DynamicTypeSize
    let captionType: DynamicTypeSize

    // MARK: Tracker (in the main panel)
    let tracker: CpTrackerFit

    static let wordBase: CGFloat = PanelRailFit.choices[3].wordSize
    static let clockSize: CGFloat = 24
    static let heroSizes: [CGFloat] = [48, 44, 40, 36, 32, 28, 24, 22, 20]
    static let keyGap: CGFloat = 4
    static let captionGap: CGFloat = 2
    static let refreshSize: CGFloat = 26
    static let pillHeight: CGFloat = 22

    static let trackerGap: CGFloat = 2
    static let floorGap: CGFloat = 6
    /// The level rows' top padding (`CpCardView`): none, so the approved six rows keep their room
    /// (an uncounted point overran it before, F-100 item 8); and the middle's, counted.
    static let floorsTop: CGFloat = 0
    /// The least a level's bar is drawn at; narrower, the levels are dropped whole (re-review).
    static let floorBarLeast: CGFloat = 24
    static let middleTop: CGFloat = 1
    /// The rail's countdown or number: the largest of these whose drawn width fits the rail.
    static let railHeroSizes: [CGFloat] = [24, 22, 20, 18, 16, 14]

    /// `keyTextScale`: the keys' card text size (four or more keys stay at the normal size, F-99b).
    init(card: CpCardModel, size: CGSize, railWidth: CGFloat, dynamicType: DynamicTypeSize, textScale: CGFloat,
         keyTextScale: CGFloat) {
        let measurer = PanelTextMeasurer(textScale: textScale, dynamicType: dynamicType)
        let height = size.height

        // Rail: the word, the hero, its bold lines, the note; the account then the note give way.
        let rail = CpRailLines(width: railWidth - 2 * PanelMetrics.railHorizontalPadding, textScale: textScale,
                               dynamicType: dynamicType)
        word = rail.word(card.rail.word, size: Self.wordBase, compact: false)
        wordSize = Self.wordBase
        let railWidthInside = railWidth - 2 * PanelMetrics.railHorizontalPadding
        heroSize = Self.railHeroSize(Self.railHeroText(card), width: railWidthInside)
        heroWidth = Self.railHeroWidth(Self.railHeroText(card), size: heroSize).rounded(.up)
        let railRoom = height - 2 * PanelMetrics.railVerticalPadding
        var used = Self.pillHeight + PanelMetrics.railGlyphGap * 2
            + Self.systemLineHeight(Self.wordBase * CGFloat(word.scale), heavy: true) * CGFloat(word.lines)
        if card.rail.hero != .none { used += Self.systemLineHeight(heroSize, heavy: true) }
        let strongHeight = measurer.lineHeight(token: .footnote, weight: .bold)
        let railNoteHeight = measurer.lineHeight(token: .footnote, weight: .regular)
        var strong: [CpFittedLine] = []
        for line in card.rail.strong {
            guard let fit = rail.name(line), used + strongHeight * CGFloat(fit.lines) <= railRoom else { break }
            strong.append(fit); used += strongHeight * CGFloat(fit.lines)
        }
        self.strong = strong
        var note: CpFittedLine?
        if let line = card.rail.note, let fit = rail.detail(line, lines: 2), used + railNoteHeight * CGFloat(fit.lines) <= railRoom {
            note = fit; used += railNoteHeight * CGFloat(fit.lines)
        }
        self.note = note
        if let name = card.rail.account, let fit = rail.account(name), used + railNoteHeight + PanelMetrics.railDetailGap <= railRoom {
            account = fit
        } else {
            account = nil
        }

        // Body.
        let width = size.width - railWidth - 2 * PanelMetrics.bodyHorizontalPadding
        tracker = CpTrackerFit(width: width)
        // The "Checked" stamp is drawn at the system caption size, without the card's text size.
        let stampMeasurer = PanelTextMeasurer(textScale: 1, dynamicType: dynamicType)
        let refresh = card.surface == .widget ? Self.refreshSize + PanelMetrics.headerSpacing : 0
        // The header's name, always shown (as approved): whole at its steps on one line, else over
        // two lines between its words; a single word too long for the line breaks only as F-82a
        // allows. Before a word would break, the "Checked" stamp gives way (small print; VoiceOver
        // still reads it). Never "…".
        func siteFit(stamp: Bool) -> CpFittedLine {
            let room = width - refresh - (stamp ? Self.stampWidth(card, stampMeasurer) + PanelMetrics.headerSpacing : 0)
            return cpFitLine(card.site, rule: CpLineRule(scales: [1, 0.9, 0.8], wrapLines: 2, wrapScale: 0.8, cuts: false,
                                                         mustShow: true),
                             wrap: CpLineMeasure(width: room, measurer: measurer).wrap(.cardHeading, weight: .semibold))
                ?? CpFittedLine(lines: [card.site], scale: 0.8)
        }
        let withStamp = siteFit(stamp: card.checked != nil)
        let wholeWords = cpBreaksBetweenWords(withStamp.text.components(separatedBy: "\n"), of: card.site)
        let stampShown = card.checked != nil && wholeWords
        showsStamp = stampShown
        site = stampShown || card.checked == nil ? withStamp : siteFit(stamp: false)
        let header = max(measurer.lineHeight(token: .cardHeading, weight: .semibold, scale: CGFloat(site.scale)) * CGFloat(site.lines),
                         stampShown ? 2 * stampMeasurer.lineHeight(token: .caption, weight: .regular) - 2 : 0)
        // Keys: their labels grow to xxLarge, then stop (four stay at their default size).
        let keyCount = card.working == nil ? card.keys.count : 1
        keyType = min(dynamicType, keyCount >= 4 ? .large : .xxLarge)
        let keyMeasurer = PanelTextMeasurer(textScale: keyTextScale, dynamicType: keyType)
        let share = (width - PanelMetrics.keySpacing * CGFloat(max(0, keyCount - 1))) / CGFloat(max(1, keyCount))
            - 2 * PanelMetrics.keyHorizontalPadding
        keys = card.keys.map { key in
            cpKeyFit(command: key.command, label: key.title, working: false, scales: [1, CP_BODY_NOTE_SHRINK],
                     wrapLines: 1) { text, scale, lines in
                panelWrappedLines(text, width: share, lines: lines) {
                    keyMeasurer.width($0, token: .groupLabel, weight: PanelMetrics.keyLabelWeight, scale: CGFloat(scale))
                }
            }
        }
        if let working = card.working {
            // One key the row's width; its spinner beside the label while both fit.
            let whole = width - 2 * PanelMetrics.keyHorizontalPadding
            let fit = { (room: CGFloat) in
                cpKeyFit(command: "", label: working.title, working: true, scales: [1, CP_BODY_NOTE_SHRINK],
                         wrapLines: 1) { text, scale, lines in
                    panelWrappedLines(text, width: room, lines: lines) {
                        keyMeasurer.width($0, token: .groupLabel, weight: PanelMetrics.keyLabelWeight, scale: CGFloat(scale))
                    }
                }
            }
            let beside = fit(whole - BeaconPanelKey.spinnerRoom)
            let besideFits = beside.text.split(separator: "\n").allSatisfy {
                keyMeasurer.width(String($0), token: .groupLabel, weight: PanelMetrics.keyLabelWeight,
                                  scale: CGFloat(beside.scale)) <= whole - BeaconPanelKey.spinnerRoom
            }
            workingKey = besideFits ? beside : fit(whole)
            workingSpinner = besideFits
        } else {
            workingKey = nil
            workingSpinner = false
        }
        let bodyLine = CpLineMeasure(width: width, measurer: measurer)
        // The question over the keys grows with the text to xxLarge, as the keys do.
        captionType = min(dynamicType, .xxLarge)
        let captionMeasurer = PanelTextMeasurer(textScale: textScale, dynamicType: captionType)
        caption = card.caption.flatMap {
            cpFitLine($0.text, rule: CpLineRule(scales: [1, 0.9, 0.8], wrapLines: 1, cuts: false),
                      wrap: CpLineMeasure(width: width, measurer: captionMeasurer).wrap(.caption, weight: .semibold))
        }
        let captionHeight = caption.map { _ in captionMeasurer.lineHeight(token: .caption, weight: .semibold) + Self.captionGap } ?? 0
        let keysHeight = keyCount == 0 ? 0 : PanelMetrics.keyHeight + Self.keyGap
        var room = height - PanelMetrics.bodyTopPadding - header - captionHeight - keysHeight - 4 - Self.middleTop
            - (card.tracker == nil ? 0 : tracker.height + Self.trackerGap)
        // What the body's middle itself takes (the level rows, a status title), before a speed line.
        var bodyUsed: CGFloat = 0

        // The middle: label, hero, detail, the speed line, a warning; the largest hero that fits.
        let labelLine: CpFittedLine? = card.body.label.flatMap { label in
            card.body.labelIsStatus
                ? cpFitLine(label, rule: CpLineRule(scales: [1, 0.9, 0.8], wrapLines: 1, cuts: false),
                            wrap: bodyLine.wrap(.title3, weight: .heavy))
                : cpFitLine(label, rule: CpLineRule(scales: [1, 0.9], wrapLines: 1, cuts: false),
                            wrap: bodyLine.wrap(.groupLabel, weight: .regular))
        }
        let labelHeight = labelLine.map {
            measurer.lineHeight(token: card.body.labelIsStatus ? .title3 : .groupLabel, weight: .regular, scale: CGFloat($0.scale))
        } ?? 0
        warning = card.body.warning.flatMap {
            cpFitLine($0, rule: CpLineRule(scales: [1, 0.9], wrapLines: 2, cuts: false), wrap: bodyLine.wrap(.footnote, weight: .semibold))
        }
        if let warning { room -= measurer.lineHeight(token: .footnote, weight: .semibold) * CGFloat(warning.lines) }
        var noteLayout: CpNoteLayout?
        var noteHeight: CGFloat = 0
        if let note = card.body.note, let layout = CpBodyFit.noteLayout(note, width: width, measurer: measurer) {
            noteLayout = layout
            noteHeight = Self.noteHeight(layout, measurer)
        }
        let detailHeight = measurer.lineHeight(token: .callout, weight: .bold)
        // The milestone headline takes the "Go to level" label's place where that makes room
        // (owner's pick B); the label stays while it fits.
        var showsLabel = labelLine != nil
        var bodyHero: CGFloat = 0
        var beside = false
        var showsDetail = false
        var floorRows = 0
        var floorOrder: [Int] = []
        var floorsMore = 0
        // The level rows' type grows with the text to xxLarge; a row is that line, or a point
        // more with the roomier bar.
        let floorFont = UIFontMetrics(forTextStyle: .caption2).scaledValue(for: 10.5,
            compatibleWith: UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(min(dynamicType, .xxLarge))))
        let floorLine = UIFont.systemFont(ofSize: floorFont, weight: .bold).lineHeight.rounded(.up)
        var floorRowHeight = floorLine + 1
        var floorBar: CGFloat = 4
        var floorFontUsed = floorFont
        var moreHeight: CGFloat = 0
        var floorColumns: (name: CGFloat, count: CGFloat) = (0, 0)
        var status: CpFittedLine?
        var statusLine: CpFittedLine?
        switch card.body.kind {
        case .floors(let floors):
            // Every level by name while they fit (roomy rows, tight, compact; the label while it
            // fits), else the most free that fit with "+N more levels", else none: a level row is
            // never cut (`cpCardFloorPlan`; VoiceOver still reads every level). The header, the
            // tracker and the keys never give way.
            let compactFont = (floorFont * 0.86).rounded(.down)
            let compactLine = UIFont.systemFont(ofSize: compactFont, weight: .bold).lineHeight.rounded(.up)
            let tiers: [(row: CGFloat, bar: CGFloat, font: CGFloat)] = [
                (floorLine + 1, 4, floorFont), (floorLine - 1, 3, floorFont), (compactLine - 1.5, 2.5, compactFont)]
            // The "+N more levels" line at the compact tier's size, on its text's own line.
            moreHeight = UIFont.systemFont(ofSize: compactFont, weight: .semibold).lineHeight.rounded(.up)
            let plan = cpCardFloorPlan(free: floors.map(\.free), tiers: tiers.map { Double($0.row) },
                                       moreHeight: Double(moreHeight), room: Double(room - Self.floorsTop),
                                       labelHeight: labelLine == nil ? nil : Double(labelHeight))
            let tier = tiers[plan.tier]
            floorRowHeight = tier.row; floorBar = tier.bar; floorFontUsed = tier.font
            floorOrder = plan.order; floorsMore = plan.more; showsLabel = plan.showsLabel
            floorRows = floorOrder.count
            if !plan.order.isEmpty {
                bodyUsed = Self.floorsTop + CGFloat(plan.height(tiers: tiers.map { Double($0.row) },
                                                                moreHeight: Double(moreHeight)))
                    + (plan.showsLabel ? labelHeight : 0)
            }
            // The columns, measured once: the widest level name and the widest count. A bar narrower
            // than its least: the levels are dropped whole (VoiceOver still reads them).
            let drawn = plan.order.map { floors[$0] }
            floorColumns = (Self.floorNameWidth(drawn, font: floorFontUsed), Self.floorCountWidth(drawn, font: floorFontUsed))
            if !plan.order.isEmpty, width - floorColumns.name - floorColumns.count - 2 * Self.floorGap < Self.floorBarLeast {
                floorOrder = []; floorsMore = 0; floorRows = 0; bodyUsed = 0
            }
            // No level rows: "Waiting for a charger" stays while it fits on its own.
            if floorOrder.isEmpty {
                showsLabel = labelLine != nil && labelHeight <= room
                bodyUsed = showsLabel ? labelHeight : 0
            }
        case .status(let title, let line):
            // Two lines while the room holds them, else one (at the largest text).
            let titleLine = measurer.lineHeight(token: .cardHeading, weight: .heavy)
            let lines = room >= titleLine * 2 ? 2 : 1
            let one = cpFitLine(title, rule: CpLineRule(scales: widgetFormScales, wrapLines: lines, wrapsFirst: true, mustShow: true),
                                wrap: bodyLine.wrap(.cardHeading, weight: .heavy))
            status = one
            let titleHeight = measurer.lineHeight(token: .cardHeading, weight: .heavy, scale: CGFloat(one?.scale ?? 1))
                * CGFloat(one?.lines ?? 1)
            bodyUsed = titleHeight
            if let line, let fit = cpFitLine(line, rule: CpLineRule(scales: [1, CP_BODY_NOTE_SHRINK], wrapLines: 1, cuts: false),
                                              wrap: bodyLine.wrap(.callout, weight: .regular)),
               titleHeight + measurer.lineHeight(token: .callout, weight: .regular) <= room {
                statusLine = fit
                bodyUsed += measurer.lineHeight(token: .callout, weight: .regular)
            }
            showsLabel = false
        case .hero(let hero, let detail):
            let fits = { (size: CGFloat) in CpLiveMiddleFit.heroWidth(hero, size: size) <= width }
            // Charging: the charger beside the level, so the speed line keeps two rows.
            let besideFirst = card.phase == .charging && detail != nil
            func try_(_ labelOn: Bool, _ detailOn: Bool, _ noteOn: Bool, _ besideOn: Bool) -> CGFloat? {
                let fixed = (labelOn ? labelHeight : 0) + (detailOn && !besideOn ? detailHeight : 0) + (noteOn ? noteHeight : 0)
                return Self.heroSizes.first { size in
                    fits(size) && fixed + Self.systemLineHeight(size, heavy: true) <= room
                        && (!besideOn || !detailOn || Self.besideFits(hero, detail ?? "", size: size, width: width, measurer))
                }
            }
            // Nothing is dropped while a tighter arrangement holds it: the charger beside the
            // level first, then the label, then the speed line (VoiceOver reads all of them).
            let plans: [(Bool, Bool, Bool, Bool)] = [
                (true, true, true, false), (true, true, true, true), (false, true, true, false), (false, true, true, true),
                (true, true, false, true), (false, true, false, true), (false, true, false, false), (false, false, false, false)]
            var chosen: (Bool, Bool, Bool, Bool, CGFloat)?
            for plan in plans {
                let labelOn = plan.0 && showsLabel, detailOn = plan.1 && detail != nil, noteOn = plan.2 && card.body.note != nil
                let besideOn = detailOn && (besideFirst || plan.3)
                if let size = try_(labelOn, detailOn, noteOn, besideOn) { chosen = (labelOn, detailOn, noteOn, besideOn, size); break }
            }
            // Nothing fits the room (the largest text with a question over the keys): the hero alone,
            // beside its charger if that fits, as large as the room allows, else not drawn (spoken).
            let fallback: (Bool, Bool, Bool, Bool, CGFloat) = {
                let size = ([18, 16, 14] as [CGFloat]).first { Self.systemLineHeight($0, heavy: true) <= room && fits($0) } ?? 0
                let besideOn = detail != nil && size > 0 && Self.besideFits(hero, detail ?? "", size: size, width: width, measurer)
                return (false, besideOn, false, besideOn, size)
            }()
            let pick = chosen ?? fallback
            showsLabel = pick.0; showsDetail = pick.1; bodyHero = pick.4
            beside = pick.3
            if !pick.2 { noteLayout = nil }
        case .none:
            break
        }
        self.showsLabel = showsLabel
        label = showsLabel ? labelLine : nil
        bodyHeroSize = bodyHero
        heroBeside = beside
        self.showsDetail = showsDetail
        self.floorRows = floorRows
        self.floorOrder = floorOrder
        self.floorsMore = floorsMore
        self.floorRowHeight = floorRowHeight
        self.floorBar = floorBar
        self.floorFont = floorFontUsed
        floorMoreHeight = moreHeight
        floorLevelWidth = floorColumns.name
        floorCountWidth = floorColumns.count
        floorBarWidth = max(0, width - floorLevelWidth - floorCountWidth - 2 * Self.floorGap)
        self.status = status
        self.statusLine = statusLine
        // A speed line only in the room the middle leaves (the level rows and a status title first).
        if case .hero = card.body.kind {} else if noteLayout != nil,
            room - bodyUsed - (showsLabel && bodyUsed == 0 ? labelHeight : 0) < noteHeight { noteLayout = nil }
        self.noteLayout = noteLayout
    }

    /// The speed line's height on its measured lines and size (`CpBodyFit.noteLayout`: footnote,
    /// semibold), and the point above it.
    static func noteHeight(_ layout: CpNoteLayout, _ m: PanelTextMeasurer) -> CGFloat {
        m.lineHeight(token: .footnote, weight: .semibold, scale: layout.shrink) * CGFloat(layout.lines) + 1
    }

    /// The level names' column: the widest drawn name, bold at the rows' size.
    static func floorNameWidth(_ floors: [CpFloor], font: CGFloat) -> CGFloat {
        let face = UIFont.systemFont(ofSize: font, weight: .bold)
        return (floors.map { ($0.level as NSString).size(withAttributes: [.font: face]).width }.max() ?? 0).rounded(.up)
    }

    /// The counts' column: the widest drawn "free/total", in monospaced digits.
    static func floorCountWidth(_ floors: [CpFloor], font: CGFloat) -> CGFloat {
        let face = UIFont.monospacedDigitSystemFont(ofSize: font, weight: .regular)
        return (floors.map { ("\($0.free)/\($0.total)" as NSString).size(withAttributes: [.font: face]).width }.max() ?? 0)
            .rounded(.up)
    }

    /// What the rail's hero draws, at its widest: a countdown as its widest digits (the system
    /// timer draws m:ss, or h:mm:ss past an hour), else its words, the dash, or nothing.
    static func railHeroText(_ card: CpCardModel) -> String {
        if case .countdown(let deadline) = card.rail.hero {
            return deadline.timeIntervalSinceNow >= 3600 ? "88:88:88" : "88:88"
        }
        if case .text(let words) = card.rail.hero { return words }
        return card.rail.hero == .noNumber ? "—" : ""
    }

    /// The largest rail hero size whose drawn width (heavy, monospaced digits, its tracking) fits.
    static func railHeroSize(_ text: String, width: CGFloat) -> CGFloat {
        railHeroSizes.first { railHeroWidth(text, size: $0) <= width } ?? railHeroSizes[railHeroSizes.count - 1]
    }

    static func railHeroWidth(_ text: String, size: CGFloat) -> CGFloat {
        let face = UIFont.monospacedDigitSystemFont(ofSize: size, weight: .heavy)
        return (text as NSString).size(withAttributes: [.font: face]).width
            + PanelMetrics.heroTracking * CGFloat(max(0, text.count - 1))
    }

    /// The heavy system type's line, as `CpBeaconView.clockLine` sets it.
    static func systemLineHeight(_ size: CGFloat, heavy: Bool) -> CGFloat {
        UIFont.systemFont(ofSize: size, weight: heavy ? .heavy : .regular).lineHeight.rounded(.up)
    }

    static func besideFits(_ hero: String, _ detail: String, size: CGFloat, width: CGFloat, _ m: PanelTextMeasurer) -> Bool {
        CpLiveMiddleFit.heroWidth(hero, size: size) + CpBodyFit.levelGap + m.width(detail, token: .callout, weight: .bold) <= width
    }

    /// The "Checked" stamp's width (two short lines, the time the wider).
    static func stampWidth(_ card: CpCardModel, _ m: PanelTextMeasurer) -> CGFloat {
        guard let checked = card.checked else { return 0 }
        // The word drawn ("Checking" while a command runs), never a guess at it.
        return max(m.width(card.stampWord, token: .caption, weight: .regular), m.width(checked, token: .caption, weight: .regular))
    }
}
