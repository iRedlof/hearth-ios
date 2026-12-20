#if DEBUG
import SwiftUI
import HearthKit

/// QA-73 PR 3: the fit audit over the one card (`-cpCardFitAudit`, `CpCardFitAuditTests`). Every
/// stage of the approved set and of the level matrix, laid out by the real `CpCardView` with the
/// audit's probes (`CpLayoutProbe`): as the Lock Screen card at Dynamic Type Large to xxxLarge, and
/// as the medium widget at three widths × every card text size × the same Dynamic Type sizes.
struct CpCardFitAuditScreen: View {
    /// The Lock Screen Live Activity's card on a 402 pt phone.
    static let cardSize = CGSize(width: 374, height: 160)
    /// Medium widgets from the smallest iPhone to the largest, at their widget height.
    static let widgetSizes = CpFitAuditScreen.sizes
    static let dynamicTypes = CpFitAuditScreen.dynamicTypes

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
    /// whether every key the row measured was drawn.
    @MainActor private static func layout(_ card: CpCardModel, size: CGSize, style: CardStyle, type: DynamicTypeSize,
                                          context: String, now: Date)
        -> (flags: [(category: String, line: String)], lines: Int, kinds: [String: Int], keys: Int) {
        let probe = CpLayoutProbe(context: context)
        let view = CpCardView(card: card, drawnFor: now)
            .cardStyle(style)
            .environment(\.panelSize, .medium)
            .environment(\.dynamicTypeSize, type)
            .environment(\.cpLayoutProbe, probe)
            .frame(width: size.width, height: size.height)
        _ = ImageRenderer(content: view).uiImage
        let seen = probe.result()
        // A working key is a spinner, not a measured label; otherwise every key is measured once.
        let keys = card.working == nil ? card.keys.count : 0
        return (seen.flags, seen.lines, probe.kindCounts(), keys)
    }

    @MainActor static func runStages() -> String {
        let now = Date()
        let stages = CpCardStageCatalog.stages(now: now), levels = CpCardStageCatalog.levelStages(now: now)
        var checked = 0, lines = 0, keysExpected = 0, structure = 0, widgetCards = 0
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
        for stage in stages + levels {
            let live = stage.liveCard(now: now)
            for type in dynamicTypes {
                let context = "\(stage.id) card \(type)"
                record(layout(live, size: cardSize, style: .default, type: type, context: context, now: now), context)
            }
            guard let widget = stage.widgetCard(now: now) else { continue }
            widgetCards += 1
            for size in widgetSizes {
                for textSize in CardTextSize.allCases {
                    for type in dynamicTypes {
                        let context = "\(stage.id) widget \(Int(size.width)) \(textSize.rawValue) \(type)"
                        let style = CardStyle(background: .status, textSize: textSize, smallPrint: true)
                        record(layout(widget, size: size, style: style, type: type, context: context, now: now), context)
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
        return "checked=\(checked) stages=\(stages.count) levels=\(levels.count) widgetCards=\(widgetCards) "
            + "keysExpected=\(keysExpected) structure=\(structure) lines=\(lines) kinds=\(perKind) "
            + "lineFlags=\(lineFlags.count) detail=\(count("detail")) rail=\(count("rail")) "
            + "first=\((lineFlags.first ?? flags.first)?.line.replacingOccurrences(of: " ", with: "_") ?? "none")"
    }

    /// The negative controls, each built to raise flags: the charging card whose site is one word
    /// far too long for any header (it must show, so only a broken word or a too-wide line can hold
    /// it: the card's own lines are probed), and a box taller than its room (the overflow check).
    @MainActor static func runControls() -> String {
        let now = Date()
        var charging = CpCardStageCatalog.stages(now: now).first { $0.id == "23-charging" }?.liveCard(now: now)
        charging?.site = "Supercalifragilisticexpialidociousgaragesupercalifragilistic"
        let box = VStack { Color.clear.frame(height: 100) }.cpProbeBox("detail")
            .frame(height: 40).cpProbeBox("detail", room: true)
        let controls: [(String, AnyView?)] = [
            ("control-site", charging.map { AnyView(CpCardView(card: $0, drawnFor: now).frame(width: 374, height: 160)) }),
            ("control-box", AnyView(box)),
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
