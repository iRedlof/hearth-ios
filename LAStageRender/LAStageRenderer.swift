import SwiftUI
import WidgetKit
import HearthKit

/// SCRATCH render host (QA-73 prototype): every card-unify stage drawn with the prototype's REAL
/// views through ImageRenderer: the one card (`CpCardView`) as the Lock Screen Live Activity and as
/// the medium widget, the island (expanded with the tracker, compact, minimal) and #243's Lock
/// Screen widgets with the tracker; dark and light, default text and xxxLarge, at 3x.
@MainActor
enum LAStageRenderer {
    static let scale: CGFloat = 3
    /// iPhone 17 Pro: the Lock Screen card and the expanded island are 374 pt wide, at most 160 tall.
    static let cardWidth: CGFloat = 374
    static let maxHeight: CGFloat = 160
    static let cardRadius: CGFloat = 24
    static let islandRadius: CGFloat = 44
    static let cameraWidth: CGFloat = 126
    static let islandHeight: CGFloat = 37
    /// The medium widget on this Simulator's Home Screen: 350 x 164 pt.
    static let widgetMedium = CGSize(width: 350, height: 164)
    /// #243's Lock Screen slots on a 402 pt phone.
    static let rect = CGSize(width: 160, height: 72)
    static let circle: CGFloat = 72
    static let inlineWidth: CGFloat = 234

    enum Surface: String, CaseIterable {
        case lock, expanded, compact, minimal, widgetMedium = "widget-medium"
        case lockRect = "lock-rect", lockCirc = "lock-circ", lockInline = "lock-inline"
    }

    static func run() -> String {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("la-stages", isDirectory: true)
        do {
            if FileManager.default.fileExists(atPath: dir.path) { try FileManager.default.removeItem(at: dir) }
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return "la-stages-failed cannot create \(dir.path): \(error)"
        }
        let now = Date()
        var failures: [String] = []
        var manifest: [[String: Any]] = []
        for stage in LAStageCatalog.stages(now: now) {
            var sizes: [String: [CGFloat]] = [:]
            for surface in Surface.allCases {
                for dark in [true, false] {
                    for xxxl in [false, true] {
                        let tag = "\(dark ? "dark" : "light")__\(xxxl ? "xxxl" : "default")"
                        let file = "\(stage.id)__\(surface.rawValue)__\(tag).png"
                        let drawn = view(surface, stage, now: now, dark: dark)
                            .environment(\.dynamicTypeSize, xxxl ? .xxxLarge : .large)
                        if let size = write(drawn, to: dir.appendingPathComponent(file)) {
                            sizes["\(surface.rawValue)-\(tag)"] = [size.width, size.height]
                        } else {
                            failures.append(file)
                        }
                    }
                }
            }
            let natural = naturalHeight(stage.content, now: now)
            let naturalXXXL = size(of: expandedContent(stage.content, now: now).fixedSize(horizontal: false, vertical: true)
                .environment(\.dynamicTypeSize, .xxxLarge)).height
            let live = CpCardModel.live(stage.content, account: LAStageCatalog.account, now: now)
            manifest.append(["id": stage.id, "title": stage.title, "caption": stage.caption,
                             "facts": LAStageFacts.facts(stage, now: now),
                             "cardSpoken": live.spoken,
                             "cardKeys": live.keys.map(\.title), "cardWorking": live.working?.title ?? "",
                             "cardCaption": live.caption?.text ?? "",
                             "widgetCardKeys": widgetCard(stage, now: now)?.keys.map(\.title) ?? [],
                             "tracker": live.tracker.spoken,
                             "phase": stage.content.phase.rawValue, "word": stage.content.word,
                             "expandedNaturalHeight": natural, "expandedNaturalHeightXXXL": naturalXXXL, "sizes": sizes])
        }
        do {
            let data = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: dir.appendingPathComponent("manifest.json"))
        } catch {
            failures.append("manifest.json: \(error)")
        }
        // The parking-level matrix: the in-line stages with 1, 3, 4, 5 and 6 levels, card and widget.
        for stage in LAStageCatalog.levelStages(now: now) {
            for surface in [Surface.lock, .widgetMedium] {
                for xxxl in [false, true] {
                    let file = "levels__\(stage.id)__\(surface.rawValue)__dark__\(xxxl ? "xxxl" : "default").png"
                    let drawn = view(surface, stage, now: now, dark: true)
                        .environment(\.dynamicTypeSize, xxxl ? .xxxLarge : .large)
                    if write(drawn, to: dir.appendingPathComponent(file)) == nil { failures.append(file) }
                }
            }
        }
        let status = failures.isEmpty ? "la-stages-done count=\(manifest.count)"
                                      : "la-stages-failed \(failures.joined(separator: ","))"
        do { try status.write(to: dir.appendingPathComponent("status.txt"), atomically: true, encoding: .utf8) } catch {
            NSLog("[LAStageRender] cannot write status: \(error)")
        }
        return status
    }

    @ViewBuilder private static func view(_ surface: Surface, _ stage: LAStage, now: Date, dark: Bool) -> some View {
        let content = stage.content
        Group {
            switch surface {
            case .lock: lock(content, now: now)
            case .expanded: expanded(content, now: now)
            case .compact: compact(content, now: now)
            case .minimal: minimal(content, now: now)
            case .widgetMedium: widget(stage, now: now)
            case .lockRect, .lockCirc, .lockInline: accessory(surface, stage, now: now, dark: dark)
            }
        }
        .environment(\.colorScheme, dark ? .dark : .light)
        .environment(\.cpCardStaticSpinner, true)
    }

    /// The Lock Screen card: the one card from the Live Activity's content, in ActivityKit's slot.
    private static func lock(_ content: CpLiveContent, now: Date) -> some View {
        CpCardView(card: CpCardModel.live(content, account: LAStageCatalog.account, now: now), drawnFor: now)
            .frame(width: cardWidth, height: CpLiveLockScreenView.height)
            .background(Color(argb: BeaconSurfaceColors.graphiteARGB))
            .clipShape(RoundedRectangle(cornerRadius: cardRadius, style: .continuous))
    }

    static func widgetCard(_ stage: LAStage, now: Date) -> CpCardModel? {
        CpCardModel.widget(stage.card, state: stage.input.state, confirm: stage.confirm?.step,
                           confirmPhase: stage.confirm?.phase, elapsed: cpElapsedKind(stage.input.state, now: now),
                           keyOrigin: "", brainMode: true, now: now)
    }

    /// The widget: the one card from the widget's snapshot (and its open step), in WidgetKit's slot.
    private static func widget(_ stage: LAStage, now: Date) -> some View {
        Group {
            if let card = widgetCard(stage, now: now) { CpCardView(card: card, drawnFor: now) }
            else { CpBeaconView(stage.card, drawnFor: now) }
        }
        .cardStyle(.default)
        .environment(\.panelSize, .medium)
        .widgetContainer(size: widgetMedium)
        .background(Color(argb: BeaconSurfaceColors.graphiteARGB))
        .clipShape(RoundedRectangle(cornerRadius: WidgetContainer.cornerRadius, style: .continuous))
    }

    /// #243's Lock Screen widgets on a wallpaper (the system's plate drawn by the harness).
    @ViewBuilder private static func accessory(_ surface: Surface, _ stage: LAStage, now: Date, dark: Bool) -> some View {
        let copy = CpLockAccessoryCopy(card: CpCardModel.live(stage.content, account: nil, now: now), now: now)
        let wallpaper = LinearGradient(colors: dark ? [Color(red: 0.23, green: 0.29, blue: 0.48), Color(red: 0.08, green: 0.10, blue: 0.16)]
                                                    : [Color(red: 0.86, green: 0.89, blue: 0.97), Color(red: 0.72, green: 0.78, blue: 0.90)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
        Group {
            switch surface {
            case .lockRect: CpLockRectView(copy: copy).frame(width: rect.width, height: rect.height)
            case .lockCirc: CpLockCircleView(copy: copy).frame(width: circle, height: circle)
            default: CpLockInlineLine(copy: copy).font(.system(size: 15, weight: .semibold))
                .frame(width: inlineWidth, height: 22)
            }
        }
        .environment(\.cpLockRenderPlate, true)
        .padding(10)
        .background(wallpaper)
    }

    private static func expandedContent(_ content: CpLiveContent, now: Date) -> some View {
        VStack(spacing: 8) {
            HStack(alignment: .top, spacing: 0) {
                CpLiveExpandedLeading(content: content, drawnFor: now)
                Spacer(minLength: 8)
                CpLiveExpandedTrailing(content: content)
            }
            CpLiveExpandedBottom(content: content, drawnFor: now)
        }
        .padding(.horizontal, 18).padding(.top, 18).padding(.bottom, 14)
        .frame(width: cardWidth)
    }

    private static func naturalHeight(_ content: CpLiveContent, now: Date) -> CGFloat {
        size(of: expandedContent(content, now: now).fixedSize(horizontal: false, vertical: true)).height
    }

    /// Offered at most ActivityKit's 160 pt; anything that does not fit is clipped, so it shows as cut.
    private static func expanded(_ content: CpLiveContent, now: Date) -> some View {
        expandedContent(content, now: now)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: cardWidth, alignment: .top)
            .frame(maxHeight: maxHeight, alignment: .top)
            .clipped()
            .background(Color.black)
            .clipShape(RoundedRectangle(cornerRadius: islandRadius, style: .continuous))
    }

    private static func compact(_ content: CpLiveContent, now: Date) -> some View {
        HStack(spacing: 0) {
            CpLiveCompactLeading(content: content)
            Spacer(minLength: cameraWidth)
            CpLiveCompactTrailing(content: content, drawnFor: now)
        }
        .padding(.horizontal, 12)
        .frame(height: islandHeight)
        .fixedSize(horizontal: true, vertical: false)
        .background(Capsule().fill(.black))
    }

    private static func minimal(_ content: CpLiveContent, now: Date) -> some View {
        CpLiveMinimal(content: content, drawnFor: now, staticRing: true)
            .padding(5)
            .frame(width: islandHeight, height: islandHeight)
            .background(Circle().fill(.black))
    }

    private static func size<V: View>(of view: V) -> CGSize {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        return renderer.uiImage?.size ?? .zero
    }

    private static func write<V: View>(_ view: V, to url: URL) -> CGSize? {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        renderer.isOpaque = false
        guard let image = renderer.uiImage, let data = image.pngData() else {
            NSLog("[LAStageRender] no image for \(url.lastPathComponent)")
            return nil
        }
        do { try data.write(to: url); return image.size } catch {
            NSLog("[LAStageRender] cannot write \(url.lastPathComponent): \(error)")
            return nil
        }
    }
}
