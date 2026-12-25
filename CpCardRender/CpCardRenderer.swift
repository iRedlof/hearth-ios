import SwiftUI
import WidgetKit
import HearthKit

/// QA-73 PR 3's proof: every card stage drawn with the REAL shared view (`CpCardView`) through
/// `ImageRenderer`, as the Lock Screen Live Activity's card and as the medium widget, dark and
/// light, default text and xxxLarge, at 2x; and the in-line stages with 1, 3, 4, 5 and 6 levels.
/// File names match the approved renders (`card-unify-real/proposed/`) one for one.
/// `ImageRenderer` draws no `ProgressView`, so a working key's spinner is blank here.
@MainActor
enum CpCardRenderer {
    /// 2x, as the approved renders are (card-unify-real/proposed/: 748 × 320 for the 374 × 160 card).
    static let scale: CGFloat = 2
    /// iPhone 17 Pro: the Lock Screen card is 374 pt wide.
    static let cardWidth: CGFloat = 374
    static let cardRadius: CGFloat = 24
    /// The medium widget on this Simulator's Home Screen: 350 x 164 pt.
    static let widgetMedium = CGSize(width: 350, height: 164)

    /// The real clock, as the approved renders were drawn: the system countdown (`Text(timerInterval:)`)
    /// counts from it, so a pinned clock would show every deadline as passed. The "Checked" time and
    /// the countdown's seconds therefore differ from the approved renders' (listed as clock-only).
    static var renderClock: Date { Date() }

    enum Surface: String, CaseIterable {
        case lock, widgetMedium = "widget-medium"
    }

    static func run() -> String {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("card-stages", isDirectory: true)
        do {
            if FileManager.default.fileExists(atPath: dir.path) { try FileManager.default.removeItem(at: dir) }
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return "card-stages-failed cannot create \(dir.path): \(error)"
        }
        let now = renderClock
        var failures: [String] = []
        var manifest: [[String: Any]] = []
        for stage in CpCardStageCatalog.stages(now: now) {
            for surface in Surface.allCases {
                for dark in [true, false] {
                    for xxxl in [false, true] {
                        let file = "\(stage.id)__\(surface.rawValue)__\(dark ? "dark" : "light")__\(xxxl ? "xxxl" : "default").png"
                        let drawn = view(surface, stage, now: now, dark: dark)
                            .environment(\.dynamicTypeSize, xxxl ? .xxxLarge : .large)
                        if write(drawn, to: dir.appendingPathComponent(file)) == nil { failures.append(file) }
                    }
                }
            }
            let live = stage.liveCard(now: now)
            let widget = stage.widgetCard(now: now)
            manifest.append(["id": stage.id, "title": stage.title, "caption": stage.caption,
                             "cardSpoken": live.spoken, "cardKeys": live.keys.map(\.title),
                             "widgetKeys": widget?.keys.map(\.title) ?? [], "widgetIsCard": widget != nil,
                             "tracker": live.tracker?.spoken ?? "none",
                             "widgetXXXLSite": widget.map { siteProbe($0) } ?? ""])
        }
        do {
            let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: dir.appendingPathComponent("manifest.json"))
        } catch {
            failures.append("manifest.json: \(error)")
        }
        // The parking-level matrix: the in-line stages with 1, 3, 4, 5 and 6 levels, card and widget.
        for stage in CpCardStageCatalog.levelStages(now: now) {
            for surface in Surface.allCases {
                for xxxl in [false, true] {
                    let file = "levels__\(stage.id)__\(surface.rawValue)__dark__\(xxxl ? "xxxl" : "default").png"
                    let drawn = view(surface, stage, now: now, dark: true)
                        .environment(\.dynamicTypeSize, xxxl ? .xxxLarge : .large)
                    if write(drawn, to: dir.appendingPathComponent(file)) == nil { failures.append(file) }
                }
            }
        }
        // QA-73 PR 5: the audit-only stages on the widget (no approved render): the header's
        // failed-check dot, long level names, the in-line Leave ask.
        for stage in CpCardStageCatalog.extraStages(now: now) {
            for dark in [true, false] {
                for xxxl in [false, true] {
                    let file = "extra__\(stage.id)__widget-medium__\(dark ? "dark" : "light")__\(xxxl ? "xxxl" : "default").png"
                    let drawn = view(.widgetMedium, stage, now: now, dark: dark)
                        .environment(\.dynamicTypeSize, xxxl ? .xxxLarge : .large)
                    if write(drawn, to: dir.appendingPathComponent(file)) == nil { failures.append(file) }
                }
            }
        }
        for (name, stage) in snoozeStages(now: now) {
            manifest.append(["id": name, "widgetKeys": stage.widgetCard(now: now)?.keys.map(\.title) ?? []])
            for (w, h) in [(292, 141), (350, 164)] {
                for dark in [true, false] {
                    for (word, type) in [("normal", DynamicTypeSize.large), ("xxxl", .xxxLarge), ("largest", .accessibility5)] {
                        let file = "qa464__\(name)__\(w)x\(h)__\(dark ? "dark" : "light")__\(word).png"
                        let drawn = widget(stage, now: now, dark: dark, size: CGSize(width: w, height: h))
                            .environment(\.colorScheme, dark ? .dark : .light).environment(\.dynamicTypeSize, type)
                        if write(drawn, to: dir.appendingPathComponent(file)) == nil { failures.append(file) }
                    }
                }
            }
        }
        if let data = try? JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: dir.appendingPathComponent("manifest.json"))
        }
        let status = failures.isEmpty ? "card-stages-done count=\(manifest.count)"
                                      : "card-stages-failed \(failures.joined(separator: ","))"
        do { try status.write(to: dir.appendingPathComponent("status.txt"), atomically: true, encoding: .utf8) } catch {
            NSLog("[CpCardRender] cannot write status: \(error)")
        }
        return status
    }

    /// QA-464, trial only: the offer's Snooze step asking, failed and unanswered, and an Accept that failed.
    private static func snoozeStages(now: Date) -> [(String, CpCardStage)] {
        guard let offer = CpCardStageCatalog.stages(now: now).first(where: { $0.id == "04-offer" }) else { return [] }
        func stage(_ kind: CpConfirmKind, _ phase: CpConfirmSendPhase?) -> CpCardStage? {
            guard let request = CpConfirmRequest(kind: kind, origin: "o", autoMode: nil) else { return nil }
            let context = CpConfirmContext(site: offer.card.site, address: "", chargers: 43, snoozesLeft: offer.input.state.snoozesLeft,
                                           autoArmed: offer.input.state.autoOn, charger: offer.card.goTo, siteChargers: 43)
            var step = cpOpenPendingConfirm(request, surface: .widget, context: context, token: "t", now: now.addingTimeInterval(-3))
            if phase != nil, let choice = step.content.choices.first?.step {
                step = step.sending(choice, runId: "r", requestIds: ["q"], now: now.addingTimeInterval(-2))
            }
            var next = offer
            next.confirm = (step, phase)
            return next
        }
        let made: [(String, CpCardStage?)] = [("snooze-asks", stage(.snooze, nil)), ("snooze-failed", stage(.snooze, .failed(CpBrainCommandText.notDone))),
                                              ("snooze-no-answer", stage(.snooze, .noAnswer)), ("snooze-being-read", stage(.snooze, .finding)),
                                              ("accept-being-read", stage(.accept, .finding)), ("accept-failed", stage(.accept, .failed(CpBrainCommandText.notDone)))]
        return made.compactMap { name, stage in stage.map { (name, $0) } }
    }

    @ViewBuilder private static func view(_ surface: Surface, _ stage: CpCardStage, now: Date, dark: Bool) -> some View {
        Group {
            switch surface {
            case .lock: lock(stage, now: now)
            case .widgetMedium: widget(stage, now: now, dark: dark)
            }
        }
        .environment(\.colorScheme, dark ? .dark : .light)
    }

    /// The Lock Screen card: the one card from the Live Activity's content, in ActivityKit's slot.
    private static func lock(_ stage: CpCardStage, now: Date) -> some View {
        CpCardView(card: stage.liveCard(now: now), drawnFor: now)
            .frame(width: cardWidth, height: CpCardView.lockScreenHeight)
            .background(Color(argb: BeaconSurfaceColors.graphiteARGB))
            .clipShape(RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
    }

    /// The widget: its own body for the stage's timeline entry (`CpWidgetEntryBody`, QA-73 PR 5:
    /// the one card from the snapshot, the stage and its open step), in WidgetKit's slot.
    /// The widget in the light renders draws the light (snow) card style, in the dark ones the
    /// status style (F-100); the Lock Screen card is the Live Activity's own look in both.
    private static func widget(_ stage: CpCardStage, now: Date, dark: Bool, size: CGSize = widgetMedium) -> some View {
        stage.widgetBody(now: now)
        .cardStyle(dark ? .default : CardStyle(background: .colour(.snow), textSize: .normal, smallPrint: true))
        .environment(\.panelSize, .medium)
        .widgetContainer(size: size)
        .background(Color(argb: BeaconSurfaceColors.graphiteARGB))
        .clipShape(RoundedRectangle(cornerRadius: WidgetContainer.cornerRadius, style: .continuous))
    }

    /// The widget's header at xxxLarge, as its fit measures it: the site's lines and the stamp.
    private static func siteProbe(_ card: CpCardModel) -> String {
        let fit = CpCardFit(card: card, size: widgetMedium, railWidth: beaconSplit(width: widgetMedium.width).rail,
                            dynamicType: .xxxLarge, textScale: 1, keyTextScale: 1)
        return "\(fit.site.text.replacingOccurrences(of: "\n", with: "|")) scale=\(fit.site.scale) stamp=\(fit.showsStamp)"
    }

    private static func write<V: View>(_ view: V, to url: URL) -> CGSize? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        renderer.isOpaque = false
        guard let image = renderer.uiImage, let data = image.pngData() else {
            NSLog("[CpCardRender] no image for \(url.lastPathComponent)")
            return nil
        }
        do { try data.write(to: url); return image.size } catch {
            NSLog("[CpCardRender] cannot write \(url.lastPathComponent): \(error)")
            return nil
        }
    }
}
