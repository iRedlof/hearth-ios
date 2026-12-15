#if DEBUG
import SwiftUI
import WidgetKit
import HearthKit

/// DEBUG identity check for the medium Thermostat widget: `-thermostatMediumRender export` draws
/// the medium Beacon the way the widget's medium entry draws it (`ThermostatBeaconView` with the
/// inline picker, in the default Card style at `panelSize` medium on the graphite container, 364 ×
/// 170 pt), over the `thermostat-<state>` parity inputs, plus the placeholder sample, the large
/// Dynamic Type card and the Card style preview. Writes Documents/thermostat-medium-render/
/// `<picture>-<light|dark>.png` at 3×, then `status.txt`. The file depends only on API that predates
/// the compact Thermostat (6da7d7e), so the same file renders the pre-compact medium for
/// `scripts/render/thermostat_medium_identity.sh`. Fixtures only: nothing reads Home Assistant.
enum ThermostatMediumRenderLaunch {
    static func requested() -> Bool {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-thermostatMediumRender"), arguments.indices.contains(index + 1)
        else { return false }
        return arguments[index + 1] == "export"
    }
}

struct ThermostatMediumRenderScreen: View {
    @State private var status = "thermostat-medium-render-working"

    var body: some View {
        Text(status)
            .font(.caption.monospaced())
            .accessibilityIdentifier("thermostat-medium-render-status")
            .task { status = ThermostatMediumRenderer.run() }
    }
}

@MainActor
enum ThermostatMediumRenderer {
    static let scale: CGFloat = 3
    static let size = CGSize(width: 364, height: 170)
    /// The live states the brief pins (heating, auto, a pending target, offline, setup).
    static let payloadStates = ["heating", "auto", "pending_target", "offline", "setup"]

    enum Content {
        /// A live entry: the medium widget's payload branch.
        case payload(String)
        /// The opened Mode/Fan row over the picker's base entry, as the inline-picker timeline draws it.
        case picker(String)
        /// The placeholder / gallery entry: the snapshot branch with `ThermostatSnapshot.sample`.
        case sample
        /// The large Dynamic Type card (`ThermostatFocusedCard`).
        case focused(String)
        /// The Card style page / Widget page preview (`CardStylePreviewCard`), live entry and sample.
        case preview(String?)
    }

    static var pictures: [(name: String, content: Content)] {
        payloadStates.map { ("payload-\($0)", .payload($0)) }
            + ThermostatParityInputs.pickerStates.map { ("inline-\($0)", .picker($0)) }
            + [("placeholder-sample", .sample), ("focused-heating-ax3", .focused("heating")),
               ("preview-heating", .preview("heating")), ("preview-sample", .preview(nil))]
    }

    static func run() -> String {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("thermostat-medium-render", isDirectory: true)
        do {
            if FileManager.default.fileExists(atPath: dir.path) { try FileManager.default.removeItem(at: dir) }
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            return "thermostat-medium-render-failed cannot create \(dir.path): \(error)"
        }
        var failures: [String] = []
        var count = 0
        for picture in pictures {
            for light in [true, false] {
                let file = "\(picture.name)-\(light ? "light" : "dark").png"
                count += 1
                if !write(view(picture.content, light: light), to: dir.appendingPathComponent(file)) {
                    failures.append(file)
                }
            }
        }
        let status = failures.isEmpty ? "thermostat-medium-render-done count=\(count)"
                                      : "thermostat-medium-render-failed \(failures.joined(separator: ","))"
        do { try status.write(to: dir.appendingPathComponent("status.txt"), atomically: true, encoding: .utf8) } catch {
            NSLog("[ThermostatMediumRender] cannot write status: \(error)")
        }
        return status
    }

    private static func view(_ content: Content, light: Bool) -> some View {
        picture(content)
            .environment(\.colorScheme, light ? .light : .dark)
    }

    @ViewBuilder private static func picture(_ content: Content) -> some View {
        switch content {
        case .payload(let state):
            widget(ThermostatBeaconView(ThermostatParityInputs.payload(state), inlinePicker: true))
        case .picker(let state):
            widget(ThermostatBeaconView(ThermostatParityInputs.payload(ThermostatParityInputs.pickerBaseState),
                                        inlineChoices: ThermostatParityInputs.inlineChoices(state), inlinePicker: true))
        case .sample:
            widget(ThermostatBeaconView(.sample, inlinePicker: true))
        case .focused(let state):
            widget(ThermostatBeaconView(ThermostatParityInputs.payload(state), inlinePicker: true))
                .environment(\.dynamicTypeSize, .accessibility3)
        case .preview(let state):
            CardStylePreviewCard(kind: .thermostat, data: nil,
                                 thermostat: state.map(ThermostatParityInputs.payload), style: .default)
                .frame(width: size.width, height: size.height)
        }
    }

    /// What `CardStyledContent` gives the medium widget: the default style, `panelSize` medium, the
    /// graphite container background and the widget's rounded slot.
    private static func widget<V: View>(_ content: V) -> some View {
        content
            .cardStyle(.default)
            .environment(\.panelSize, .medium)
            .widgetContainer(size: size)
            .background(Color(argb: BeaconSurfaceColors.graphiteARGB))
    }

    private static func write<V: View>(_ view: V, to url: URL) -> Bool {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        renderer.isOpaque = true
        guard let data = renderer.uiImage?.pngData() else {
            NSLog("[ThermostatMediumRender] no image for \(url.lastPathComponent)")
            return false
        }
        do { try data.write(to: url); return true } catch {
            NSLog("[ThermostatMediumRender] cannot write \(url.lastPathComponent): \(error)")
            return false
        }
    }
}
#endif
