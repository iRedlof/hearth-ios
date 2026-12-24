#if DEBUG
import SwiftUI
import WidgetKit
import HearthKit

/// DEBUG render check for the compact Thermostat widget: `-compactThermostatRender export` draws
/// the production views over the render fixtures (`CompactThermostatFixtures`) with
/// `ImageRenderer`, the way the approved mock was drawn (same slots, wallpapers, 14 pt margin and
/// 3× scale), into Documents/compact-thermostat-render as
/// `built-<picture>-<light|dark>[-snow].png`, then writes `status.txt`. Fixtures only: nothing
/// here reads or calls Home Assistant.
enum CompactThermostatRenderLaunch {
    static func requested() -> Bool {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-compactThermostatRender"), arguments.indices.contains(index + 1)
        else { return false }
        return arguments[index + 1] == "export"
    }
}

struct CompactThermostatRenderScreen: View {
    @State private var status = "compact-thermostat-render-working"

    var body: some View {
        Text(status)
            .font(.caption.monospaced())
            .accessibilityIdentifier("compact-thermostat-render-status")
            .task { status = CompactThermostatRenderer.run() }
    }
}

@MainActor
enum CompactThermostatRenderer {
    static let scale: CGFloat = 3
    static let margin: CGFloat = 14

    struct Picture {
        enum Content { case widget(WidgetFamily), settingsPreview, galleryThumbnail }
        let name: String
        let state: String
        let content: Content
        let light: Bool
        var snow = false
        /// A Home Screen slot other than the Pro Max's (the 148 pt and 158 pt squares).
        var side: CGFloat?
        /// The square's reading row draws its readings "›" (F-105 Q13), as on a live widget.
        var linked = false

        var family: WidgetFamily {
            if case .widget(let family) = content { return family }
            return .systemMedium
        }

        var size: CGSize {
            switch content {
            case .settingsPreview: return CGSize(width: 362, height: 169)
            case .galleryThumbnail:
                return CGSize(width: WidgetThumbnail.natural.width * WidgetThumbnail.scale,
                              height: WidgetThumbnail.natural.height * WidgetThumbnail.scale)
            case .widget(let family):
                switch family {
                case .systemMedium: return CGSize(width: 364, height: 170)
                case .accessoryRectangular: return CGSize(width: 172, height: 76)
                case .accessoryCircular: return CGSize(width: 76, height: 76)
                default: return CGSize(width: side ?? 170, height: side ?? 170)
                }
            }
        }

        var file: String {
            ["built", name, light ? "light" : "dark"].joined(separator: "-") + (snow ? "-snow" : "") + (linked ? "-linked" : "")
        }
        var style: CardStyle { snow ? CardStyle.default.with(background: .colour(.snow)) : .default }
    }

    static var pictures: [Picture] {
        let looks = [(false, false), (true, false), (false, true), (true, true)]
        var all: [Picture] = []
        // The compact design is the small's only: the medium widget is the Beacon (owner, 2026-12-15).
        for (name, state, family) in [("D-small", "heat", WidgetFamily.systemSmall), ("D-small-auto", "auto", .systemSmall)] {
            all += looks.map { Picture(name: name, state: state, content: .widget(family), light: $0.0, snow: $0.1) }
        }
        for (name, family) in [("lock-rect", WidgetFamily.accessoryRectangular), ("lock-circ", .accessoryCircular)] {
            all += [true, false].map { Picture(name: name, state: "heat", content: .widget(family), light: $0) }
            all += [false, true].map { Picture(name: name + "-auto", state: "auto", content: .widget(family), light: $0) }
        }
        for state in ["heat-only", "off", "pending", "setup", "long-names", "failed-off", "auto-metric"] {
            all.append(Picture(name: "extra-\(state)-small", state: state, content: .widget(.systemSmall), light: false))
        }
        for side: CGFloat in [148, 158] {
            for state in ["heat", "auto-metric", "pending"] {
                all.append(Picture(name: "small\(Int(side))-\(state)", state: state, content: .widget(.systemSmall),
                                   light: false, side: side))
            }
        }
        // The readings "›" on every Home Screen square, the widest readings included (QA-94).
        for side: CGFloat in linkedSides {
            for state in ["heat", "auto-metric", "long-names", "pending"] {
                all.append(Picture(name: "small\(Int(side))-\(state)", state: state, content: .widget(.systemSmall),
                                   light: false, side: side, linked: true))
            }
        }
        all += [false, true].map { Picture(name: "D-small", state: "heat", content: .widget(.systemSmall), light: $0,
                                           snow: $0, linked: true) }
        for light in [false, true] {
            all.append(Picture(name: "settings-preview", state: "heat", content: .settingsPreview, light: light))
            all.append(Picture(name: "gallery-thumbnail", state: "heat", content: .galleryThumbnail, light: light))
        }
        // A real home's offline snapshot, when one was copied in (names boxed out).
        if CompactThermostatSnapshotFixture.load() != nil {
            for (name, family) in [("small", WidgetFamily.systemSmall),
                                   ("lock-rect", .accessoryRectangular), ("lock-circ", .accessoryCircular)] {
                all += [false, true].map { Picture(name: "real-" + name, state: snapshotState, content: .widget(family),
                                                   light: $0) }
            }
        }
        return all
    }

    /// The iPhones' small widget sides, smallest to the Pro Max's.
    static let linkedSides: [CGFloat] = [141, 148, 155, 158, 164, 170]

    /// Every Home Screen picture's narrowest mode key, from the same geometry the views lay out with.
    /// The state name of the real-home snapshot pictures.
    static let snapshotState = "snapshot"

    /// A picture's thermostat and outside weather: a render fixture, or the real-home snapshot.
    static func fixture(_ state: String) -> (snapshot: ThermostatSnapshot, outside: CompactOutside?) {
        if state == snapshotState, let loaded = CompactThermostatSnapshotFixture.load() { return loaded }
        return (CompactThermostatFixtures.snapshot(state), CompactThermostatFixtures.outside(state))
    }

    static func keyAudit() -> String {
        pictures.compactMap { picture -> String? in
            guard case .widget(let family) = picture.content, family == .systemSmall || family == .systemMedium
            else { return nil }
            let keys = compactThermostatModel(fixture(picture.state).snapshot, outside: nil,
                                              family: CompactFamily(family)).modes.count
            guard keys > 0 else { return "\(picture.file) keys=0" }
            let slot = picture.size
            let row = family == .systemMedium ? CompactLayout.mediumControlsWidth(slot, keys: keys)
                : slot.width - 2 * CompactLayout.smallPad(slot, keys: keys)
            let key = CompactLayout.modeSegment(rowWidth: row, keys: keys, scale: slot.height / 170)
            return String(format: "%@ keys=%d narrowest=%.2f %@", picture.file, keys, key,
                          key >= CompactLayout.touch ? "ok" : "UNDER-44")
        }.joined(separator: "\n")
    }

    static func run() -> String {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("compact-thermostat-render", isDirectory: true)
        do {
            if FileManager.default.fileExists(atPath: dir.path) { try FileManager.default.removeItem(at: dir) }
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return "compact-thermostat-render-failed cannot create \(dir.path): \(error)"
        }
        let failures = pictures.filter { !write(view($0), to: dir.appendingPathComponent($0.file + ".png")) }.map(\.file)
        do { try keyAudit().write(to: dir.appendingPathComponent("key-audit.txt"), atomically: true, encoding: .utf8) } catch {
            NSLog("[CompactThermostatRender] cannot write the key audit: \(error)")
        }
        let status = failures.isEmpty ? "compact-thermostat-render-done count=\(pictures.count)"
                                      : "compact-thermostat-render-failed \(failures.joined(separator: ","))"
        do { try status.write(to: dir.appendingPathComponent("status.txt"), atomically: true, encoding: .utf8) } catch {
            NSLog("[CompactThermostatRender] cannot write status: \(error)")
        }
        return status
    }

    @ViewBuilder private static func view(_ picture: Picture) -> some View {
        let size = picture.size
        ZStack {
            CompactRenderWallpaper(light: picture.light)
            content(picture)
        }
        .frame(width: size.width + 2 * margin, height: size.height + 2 * margin)
        .environment(\.colorScheme, picture.light ? .light : .dark)
        .environment(\.ctNameMask, picture.state == snapshotState)
    }

    @ViewBuilder private static func content(_ picture: Picture) -> some View {
        let size = picture.size
        let (snapshot, outside) = fixture(picture.state)
        switch picture.content {
        case .settingsPreview:
            // The Card style page and Widget page preview (the medium Beacon), drawing a live (inert) entry.
            CardStylePreviewCard(kind: .thermostat, data: nil,
                                 thermostat: ThermostatParityInputs.payload("heating"), style: picture.style)
                .frame(width: size.width, height: size.height)
        case .galleryThumbnail:
            // Add a widget's thumbnail: the medium Beacon, drawn at full size then shrunk.
            ThermostatBeaconView(ThermostatParityInputs.payload("auto"))
                .cardStyle(picture.style)
                .widgetContainer(size: WidgetThumbnail.natural)
                .scaleEffect(WidgetThumbnail.scale)
                .frame(width: size.width, height: size.height)
        case .widget(let family) where family == .systemSmall || family == .systemMedium:
            CompactThermostatWidgetView(snapshot, outside: outside, family: family,
                                        readingsLink: picture.linked ? thermostatReadingsURL(for: .unavailable) : nil)
                .cardStyle(picture.style).widgetContainer(size: size)
        case .widget(let family):
            CompactThermostatWidgetView(snapshot, outside: outside, family: family)
                .frame(width: size.width, height: size.height)
        }
    }

    private static func write<V: View>(_ view: V, to url: URL) -> Bool {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        renderer.isOpaque = true
        guard let data = renderer.uiImage?.pngData() else {
            NSLog("[CompactThermostatRender] no image for \(url.lastPathComponent)")
            return false
        }
        do { try data.write(to: url); return true } catch {
            NSLog("[CompactThermostatRender] cannot write \(url.lastPathComponent): \(error)")
            return false
        }
    }
}

/// The mock's Home Screen behind the widgets (pale dawn in light, dusk in dark), so built and mock
/// pictures are compared on the same ground. Not shipped.
private struct CompactRenderWallpaper: View {
    let light: Bool

    var body: some View {
        GeometryReader { geometry in
            let longer = max(geometry.size.width, geometry.size.height) * 3
            ZStack {
                LinearGradient(colors: light ? [Color(argb: 0xFFB9CBD8), Color(argb: 0xFF8FA6B8), Color(argb: 0xFF6E8598)]
                                             : [Color(argb: 0xFF3A4A5A), Color(argb: 0xFF232B35), Color(argb: 0xFF14181E)],
                               startPoint: .top, endPoint: .bottom)
                RadialGradient(colors: [Color(argb: light ? 0x99F6E2C0 : 0x66F2DDB8), .clear],
                               center: UnitPoint(x: 0.85, y: 0.12), startRadius: 0, endRadius: longer * 0.3)
                RadialGradient(colors: [Color(argb: light ? 0x667FC4C9 : 0x447FC4C9), .clear],
                               center: UnitPoint(x: 0.1, y: 0.9), startRadius: 0, endRadius: longer * 0.3)
            }
        }
    }
}
#endif
