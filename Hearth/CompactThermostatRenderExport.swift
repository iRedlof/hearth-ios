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
        let name: String
        let state: String
        let family: WidgetFamily
        let light: Bool
        var snow = false

        var size: CGSize {
            switch family {
            case .systemMedium: CGSize(width: 364, height: 170)
            case .accessoryRectangular: CGSize(width: 172, height: 76)
            case .accessoryCircular: CGSize(width: 76, height: 76)
            default: CGSize(width: 170, height: 170)
            }
        }

        var file: String { ["built", name, light ? "light" : "dark"].joined(separator: "-") + (snow ? "-snow" : "") }
        var style: CardStyle { snow ? CardStyle.default.with(background: .colour(.snow)) : .default }
    }

    static var pictures: [Picture] {
        let looks = [(false, false), (true, false), (false, true), (true, true)]
        var all: [Picture] = []
        for (name, state, family) in [("D-small", "heat", WidgetFamily.systemSmall), ("D-small-auto", "auto", .systemSmall),
                                      ("D-medium", "heat", .systemMedium), ("D-medium-auto", "auto", .systemMedium)] {
            all += looks.map { Picture(name: name, state: state, family: family, light: $0.0, snow: $0.1) }
        }
        for (name, family) in [("lock-rect", WidgetFamily.accessoryRectangular), ("lock-circ", .accessoryCircular)] {
            all += [true, false].map { Picture(name: name, state: "heat", family: family, light: $0) }
            all.append(Picture(name: name + "-auto", state: "auto", family: family, light: false))
        }
        for state in ["heat-only", "off", "pending", "setup", "long-names"] {
            all.append(Picture(name: "extra-\(state)-small", state: state, family: .systemSmall, light: false))
            all.append(Picture(name: "extra-\(state)-medium", state: state, family: .systemMedium, light: false))
        }
        return all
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
        let status = failures.isEmpty ? "compact-thermostat-render-done count=\(pictures.count)"
                                      : "compact-thermostat-render-failed \(failures.joined(separator: ","))"
        do { try status.write(to: dir.appendingPathComponent("status.txt"), atomically: true, encoding: .utf8) } catch {
            NSLog("[CompactThermostatRender] cannot write status: \(error)")
        }
        return status
    }

    @ViewBuilder private static func view(_ picture: Picture) -> some View {
        let size = picture.size
        let widget = CompactThermostatWidgetView(CompactThermostatFixtures.snapshot(picture.state),
                                                 outside: CompactThermostatFixtures.outside, family: picture.family)
        ZStack {
            CompactRenderWallpaper(light: picture.light)
            switch picture.family {
            case .systemSmall, .systemMedium:
                widget.cardStyle(picture.style).widgetContainer(size: size)
            default:
                widget.frame(width: size.width, height: size.height)
            }
        }
        .frame(width: size.width + 2 * margin, height: size.height + 2 * margin)
        .environment(\.colorScheme, picture.light ? .light : .dark)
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
