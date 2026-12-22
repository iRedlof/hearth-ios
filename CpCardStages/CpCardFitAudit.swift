#if DEBUG
import SwiftUI
import HearthKit

/// QA-73 PR 3: the fit audit over the one card (`-cpCardFitAudit`, `CpCardFitAuditTests`). Every
/// stage of the approved set and of the level matrix, laid out by the real `CpCardView` with the
/// audit's probes (`CpLayoutProbe`): as the Lock Screen card at Dynamic Type Large to xxxLarge, and
/// as the medium widget at three widths × every card text size × the same Dynamic Type sizes.
struct CpCardFitAuditScreen: View {
    /// The Lock Screen Live Activity's card, from the smallest phone to the largest (F-101).
    static let cardSizes = [CGSize(width: 359, height: 160), CGSize(width: 374, height: 160), CGSize(width: 408, height: 160)]
    /// Medium widgets from the smallest iPhone to the largest, at their widget height.
    static let widgetSizes = CpFitAuditScreen.sizes
    static let dynamicTypes = CpFitAuditScreen.dynamicTypes
    /// The widget's card styles: the dark status look and the light (snow) one (F-100).
    static let widgetBackgrounds: [CardBackground] = [.status, .colour(.snow)]

    @State private var result = "pending"

    static func requested() -> Bool { ProcessInfo.processInfo.arguments.contains("-cpCardFitAudit") }
    /// `-cpCardFitAuditControl`: the negative controls only, each built to fail the audit.
    static var controlRun: Bool { ProcessInfo.processInfo.arguments.contains("-cpCardFitAuditControl") }

    var body: some View {
        Text(result).font(.caption.monospaced()).accessibilityIdentifier("cp-card-fit-audit")
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding()
            .task { result = Self.controlRun ? Self.runControls() : Self.runStages() }
    }

    /// One layout: the card at `size`, laid out with a probe; its flags, the lines seen by kind, and
    /// whether every key the row measured was drawn. The Lock Screen card is `CpCardView`; the
    /// widget is drawn by its own body (`CpWidgetEntryBody`, QA-73 PR 5), as its timeline draws it.
    @MainActor private static func layout(_ card: CpCardModel, size: CGSize, style: CardStyle, type: DynamicTypeSize,
                                          context: String, now: Date, widget: CpWidgetEntryBody? = nil)
        -> (flags: [(category: String, line: String)], lines: Int, kinds: [String: Int], keys: Int) {
        let probe = CpLayoutProbe(context: context)
        let drawn: AnyView = widget.map { AnyView($0) } ?? AnyView(CpCardView(card: card, drawnFor: now))
        let view = drawn
            .cardStyle(style)
            .environment(\.panelSize, .medium)
            .environment(\.dynamicTypeSize, type)
            .environment(\.cpLayoutProbe, probe)
            .frame(width: size.width, height: size.height)
        _ = ImageRenderer(content: view).uiImage
        let seen = probe.result()
        // Every key is measured once, a working one too (with its spinner, F-100).
        let keys = card.working == nil ? card.keys.count : 1
        return (seen.flags, seen.lines, probe.kindCounts(), keys)
    }

    @MainActor static func runStages() -> String {
        let now = Date()
        let stages = CpCardStageCatalog.stages(now: now), levels = CpCardStageCatalog.levelStages(now: now)
        let extras = CpCardStageCatalog.extraStages(now: now)
        var checked = 0, lines = 0, keysExpected = 0, structure = 0, widgetCards = 0
        // The widget header's freshness states laid out (QA-73 PR 5): "Checking", and the dot.
        var checkingCards = 0, checkFailedCards = 0
        // A command's outcome is drawn on every layout, whole or in its short form, never cut or dropped.
        var outcomeLines = 0, outcomeWhole = 0, outcomeLost = 0
        var cardOutcomes = 0, cardOutcomesWhole = 0, cardOutcomesLost = 0   // the same, on the Live Activity's card
        // F-102: the least clear gap between two tracker circles, per surface, over every layout.
        var cardGap = CGFloat.infinity, widgetGap = CGFloat.infinity
        var flags: [(category: String, line: String)] = []
        var kinds: [String: Int] = [:]
        func record(_ seen: (flags: [(category: String, line: String)], lines: Int, kinds: [String: Int], keys: Int),
                    _ context: String) {
            checked += 1; lines += seen.lines; flags += seen.flags; keysExpected += seen.keys
            kinds.merge(seen.kinds, uniquingKeysWith: +)
            if (seen.kinds["key"] ?? 0) != seen.keys {
                structure += 1
                flags.append(("structure", "\(context) [structure] keys \(seen.kinds["key"] ?? 0) of \(seen.keys)"))
            }
        }
        for stage in stages + levels + extras {
            let live = stage.liveCard(now: now)
            for size in cardSizes {
                for type in dynamicTypes {
                    let context = "\(stage.id) card \(Int(size.width)) \(type)"
                    record(layout(live, size: size, style: .default, type: type, context: context, now: now), context)
                    if let caption = live.caption, let short = caption.short {
                        let look = beaconLook(.default)
                        let drawn = CpCardFit(card: live, size: size, railWidth: beaconSplit(width: size.width).rail,
                                              dynamicType: type, textScale: look.textScale, keyTextScale: look.textScale).caption?.text
                        cardOutcomes += 1
                        if drawn == caption.text { cardOutcomesWhole += 1 } else if drawn != short { cardOutcomesLost += 1 }
                    }
                    if let gap = CpTrackerPixelAudit.trackerGap(live, size: size, style: .default, type: type) {
                        cardGap = min(cardGap, gap)
                    }
                }
            }
            let body = stage.widgetBody(now: now)
            guard let widget = body.card else { continue }
            widgetCards += 1
            if widget.freshness.checking { checkingCards += 1 }
            if widget.freshness.showsCheckFailed { checkFailedCards += 1 }
            for size in widgetSizes {
                for textSize in CardTextSize.allCases {
                    for background in widgetBackgrounds {
                        for type in dynamicTypes {
                            let context = "\(stage.id) widget \(Int(size.width)) \(textSize.rawValue) \(background.label) \(type)"
                            let style = CardStyle(background: background, textSize: textSize, smallPrint: true)
                            record(layout(widget, size: size, style: style, type: type, context: context, now: now,
                                          widget: body), context)
                            if let caption = widget.caption, let short = caption.short {
                                let look = beaconLook(style)
                                let drawn = CpCardFit(card: widget, size: size, railWidth: beaconSplit(width: size.width).rail,
                                                      dynamicType: type, textScale: look.textScale,
                                                      keyTextScale: look.textScale).caption?.text
                                outcomeLines += 1
                                if drawn == caption.text { outcomeWhole += 1 } else if drawn != short { outcomeLost += 1 }
                            }
                            if let gap = CpTrackerPixelAudit.trackerGap(widget, size: size, style: style, type: type) {
                                widgetGap = min(widgetGap, gap)
                            }
                        }
                    }
                }
            }
        }
        // Every flag, for a reader (`Documents/cp-card-fit-audit.txt`).
        let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("cp-card-fit-audit.txt")
        do { try flags.map(\.line).joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8) }
        catch { NSLog("[CpCardFitAudit] cannot write %@: %@", file.path, error.localizedDescription) }
        let count = { (box: String) in flags.filter { $0.category == "overflow-\(box)" }.count }
        let lineFlags = flags.filter { !$0.category.hasPrefix("overflow-") && $0.category != "structure" }
        let perKind = kinds.sorted { $0.key < $1.key }.map { "\($0.key):\($0.value)" }.joined(separator: ",")
        // F-100 item 1: in line with the Leave ask on the smallest widget, Larger text, xxxLarge: no
        // level row fits, so none is drawn and nothing is cut.
        let tightStage = extras.first { $0.id == "02-in-line-6levels-leave-asks" }
        let tight = tightStage.flatMap { stage in stage.widgetCard(now: now).map {
            layout($0, size: widgetSizes[0], style: CardStyle(background: .status, textSize: .larger, smallPrint: true),
                   type: .xxxLarge, context: "tight", now: now, widget: stage.widgetBody(now: now))
        } }
        let tightReport = tight.map { "floors:\($0.kinds["floor"] ?? 0),flags:\($0.flags.count)" } ?? "missing"
        // #276 re-review: every badge, on every card style, stands off its circle and its glyph off
        // its fill (≥ 3:1 each); the least of each is reported.
        let orange = BeaconTone.orange.fillARGB
        let badges = widgetBackgrounds.map { beaconLook(CardStyle(background: $0, textSize: .normal, smallPrint: true)) }
            .flatMap { look in [CpTrackerMarker.snoozed, .expired, .attention, .overdue, .warning].map {
                CpTrackerBadgeColours.of($0, look: look, accentARGB: orange) } }
        let glyphLeast = badges.map { WcagContrast.ratio($0.glyph, $0.fill) }.min() ?? 0
        let circleLeast = badges.map { WcagContrast.ratio($0.fill, $0.circle) }.min() ?? 0
        // #276 re-review: on every milestone, the badge's rect never touches the main glyph's ink,
        // and it rises above the tracker no more than the gap under the header row.
        let tracker = CpTrackerFit(width: 200)
        let placed = CpTrackerMilestone.allCases.map { milestone in
            (centre: CpTrackerBadgePlacement.centre(milestone, current: tracker.current, scale: 1),
             glyph: CpTrackerBadgePlacement.glyph(milestone, current: tracker.current))
        }
        let half = CpTrackerBadgePlacement.disk(scale: 1) / 2
        // The badge's disk against the glyph's ink bounds (the test), and its bounding rect (shown).
        let clashes = placed.filter { CpTrackerBadgePlacement.diskTouches($0.centre, half, $0.glyph) }.count
        let rectOverlaps = placed.filter { CpTrackerBadgePlacement.rect($0.centre, half).intersects($0.glyph) }.count
        let rise = CpTrackerMilestone.allCases.map { CpTrackerBadgePlacement.rise($0, fit: tracker, scale: 1) }.max() ?? 0
        return "checked=\(checked) stages=\(stages.count) levels=\(levels.count) extras=\(extras.count) "
            + "widgetCards=\(widgetCards) checkingCards=\(checkingCards) checkFailedCards=\(checkFailedCards) "
            + "tightLeave=\(tightReport) outcomeLines=\(outcomeLines) outcomeWhole=\(outcomeWhole) outcomeLost=\(outcomeLost) "
            + "cardOutcomes=\(cardOutcomes) cardOutcomesWhole=\(cardOutcomesWhole) cardOutcomesLost=\(cardOutcomesLost) "
            + "badgeGlyph=\(String(format: "%.2f", glyphLeast)) badgeCircle=\(String(format: "%.2f", circleLeast)) "
            + "badgeClashes=\(clashes) badgeRectOverlaps=\(rectOverlaps) badgeRise=\(String(format: "%.2f", rise)) headerGap=\(String(format: "%.2f", CpCardFit.trackerGap)) "
            + "badgeRises=\(CpTrackerMilestone.allCases.map { String(format: "%.1f", CpTrackerBadgePlacement.rise($0, fit: tracker, scale: 1)) }.joined(separator: "/")) "
            + CpTrackerPixelAudit.report() + " "
            + CpTrackerPixelAudit.gapReport(card: cardGap, widget: widgetGap) + " "
            + CpTrackerPixelAudit.writeNarrowest(stages, now: now) + " "
            + "keysExpected=\(keysExpected) structure=\(structure) lines=\(lines) kinds=\(perKind) "
            + "lineFlags=\(lineFlags.count) detail=\(count("detail")) rail=\(count("rail")) "
            + "first=\((lineFlags.first ?? flags.first)?.line.replacingOccurrences(of: " ", with: "_") ?? "none")"
    }

    /// The negative controls, one per rule, each built to raise exactly its own flag: a site that
    /// is one word far too long for any header (`wide`), a box taller than its room
    /// (`overflow-detail`), a line drawn far wider than its fit measured (`measure`), a charger
    /// line in a frame too narrow (`element-wrap`), and a level name in a column too narrow
    /// (`element-wrap`, the levels' columns).
    @MainActor static func runControls() -> String {
        let now = Date()
        var charging = CpCardStageCatalog.stages(now: now).first { $0.id == "23-charging" }?.liveCard(now: now)
        charging?.site = "Supercalifragilisticexpialidociousgaragesupercalifragilistic"
        let box = VStack { Color.clear.frame(height: 100) }.cpProbeBox("detail")
            .frame(height: 40).cpProbeBox("detail", room: true)
        let wide = "A line drawn far wider than measured"
        let measure = Text(wide).font(.footnote).fixedSize()
            .cpProbeLine("text", wide, spoken: wide, scale: 1, floor: 0.5) { 20 }
        let charger = "HBR7-14 · a charger line far too long"
        let element = Text(charger).font(.callout.bold()).lineLimit(1).fixedSize()
            .frame(width: 60, alignment: .leading)
            .cpProbeElement("charger", charger) { Text(charger).font(.callout.bold()) }
        let level = Text("Level 10").font(.system(size: 11, weight: .bold)).lineLimit(1).fixedSize()
            .frame(width: 14, alignment: .leading)
            .cpProbeElement("floor", "Level 10") { Text("Level 10").font(.system(size: 11, weight: .bold)) }
        let controls: [(String, AnyView?)] = [
            ("control-site", charging.map { AnyView(CpCardView(card: $0, drawnFor: now).frame(width: 374, height: 160)) }),
            ("control-box", AnyView(box)),
            ("control-measure", AnyView(measure)),
            ("control-element", AnyView(element)),
            ("control-levels", AnyView(level)),
        ]
        var flagged: [String] = []
        for (name, view) in controls {
            guard let view else { flagged.append("\(name):missing"); continue }
            let probe = CpLayoutProbe(context: name)
            _ = ImageRenderer(content: view.environment(\.cpLayoutProbe, probe)).uiImage
            flagged.append("\(name):" + Set(probe.result().flags.map(\.category)).sorted().joined(separator: "+"))
        }
        return "checked=\(controls.count) controls=\(flagged.joined(separator: ","))"
    }
}
#endif
