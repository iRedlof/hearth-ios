#if DEBUG
import SwiftUI
import WidgetKit
import HearthKit

/// DEBUG checks for the ChargePoint Lock Screen widgets.
/// - `-cpLockRender export`: draws the production views for every state (fixtures) in the three
///   slots, on a dark and a light Lock Screen (simulated vibrant ink over the mock's wallpaper), and
///   once more in the smallest slots at the largest Dynamic Type, as three sheets in
///   Documents/cp-lock-render, then writes `status.txt` with every line drawn.
/// - `-cpLockRender live`: reads ChargePoint the way the widget's timeline does (the same brain
///   read; nothing new), then the Lock Screen extension's own App Group reader
///   (`CpLockScreenStore`), and writes the words it gives to `live.txt` and one sheet.
enum CpLockScreenRenderLaunch {
    enum Mode: String { case export, live }

    static func requested() -> Mode? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-cpLockRender"), arguments.indices.contains(index + 1) else { return nil }
        return Mode(rawValue: arguments[index + 1])
    }
}

struct CpLockScreenRenderScreen: View {
    let mode: CpLockScreenRenderLaunch.Mode
    @State private var status = "cp-lock-render-working"

    var body: some View {
        Text(status)
            .font(.caption.monospaced())
            .accessibilityIdentifier("cp-lock-render-status")
            .task {
                switch mode {
                case .export: status = CpLockScreenRenderer.export()
                case .live: status = await CpLockScreenRenderer.live()
                }
            }
    }
}

@MainActor
enum CpLockScreenRenderer {
    struct Row {
        let name: String
        let copy: CpLockCopy
    }

    static let zone = TimeZone(identifier: "America/Los_Angeles")!
    static let clock = CpLockClock(timeZone: zone, locale: Locale(identifier: "en_US"))

    static func at(_ hour: Int, _ minute: Int) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        return calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: hour, minute: minute))!
    }

    /// The mock's five states, then the honest ones.
    static var rows: [Row] {
        func copy(_ phase: CpLockPhase, now: Date, stale: TimeInterval? = nil) -> CpLockCopy {
            cpLockCopy(phase, staleAge: stale, now: now, clock: clock)
        }
        var charging = copy(.charging(CpLockCharging(kw: 7.2, kwh: 12.4, moveBy: at(14, 15), startedAt: at(10, 3))), now: at(12, 40))
        // The bar is the system's own timer: anchored at the real clock with the mock's 58 %.
        if let bar = charging.bar {
            let length = bar.upperBound.timeIntervalSince(bar.lowerBound), now = Date()
            charging.bar = now.addingTimeInterval(-0.58 * length)...now.addingTimeInterval(0.42 * length)
        }
        return [
            Row(name: "Not in line", copy: copy(.notInLine(free: 3, total: 22, checkedAt: at(9, 40)), now: at(9, 41))),
            Row(name: "In line", copy: copy(.inLine(place: 7, autoOn: true, chargers: 22), now: at(10, 12))),
            Row(name: "Offer", copy: copy(.offer(CpLockTimed(deadline: at(12, 6), opened: at(11, 36), charger: "Charger P3")),
                                          now: at(11, 47))),
            Row(name: "Charging", copy: charging),
            Row(name: "Done", copy: copy(.done(session: CpLockSession(kwh: 22.6, seconds: 287 * 60, endedAt: at(16, 41)),
                                               moveBy: at(17, 41), overdue: false), now: at(16, 42))),
            Row(name: "Numbers unavailable", copy: copy(.charging(CpLockCharging(kw: nil, kwh: nil, moveBy: nil, startedAt: nil,
                                                                                 numbersUnavailable: true)), now: at(12, 40))),
            Row(name: "Signed out", copy: copy(.signIn(brain: true), now: at(9, 41))),
            Row(name: "No brain", copy: copy(.unavailable(answer: "No answer", detail: CpBrainText.unreachable), now: at(9, 41))),
            Row(name: "Stale", copy: copy(.inLine(place: 7, autoOn: true, chargers: 22), now: at(10, 47), stale: 35 * 60)),
        ]
    }

    static func export() -> String {
        guard let dir = folder() else { return "cp-lock-render-failed no folder" }
        let sheets: [(String, Bool, CGSize, CGFloat, DynamicTypeSize)] = [
            ("sheet-dark", false, CGSize(width: 160, height: 72), 72, .large),
            ("sheet-light", true, CGSize(width: 160, height: 72), 72, .large),
            ("sheet-smallest-ax5-dark", false, CGSize(width: 153, height: 66), 66, .accessibility5)]
        let failures = sheets.filter { sheet in
            !write(CpLockRenderSheet(rows: rows, light: sheet.1, rect: sheet.2, circle: sheet.3)
                    .environment(\.dynamicTypeSize, sheet.4),
                   to: dir.appendingPathComponent(sheet.0 + ".png"))
        }.map(\.0)
        let lines = rows.map { describe($0.name, $0.copy) }.joined(separator: "\n")
        let status = failures.isEmpty ? "cp-lock-render-done sheets=\(sheets.count)" : "cp-lock-render-failed \(failures)"
        write(text: status + "\n" + lines, to: dir.appendingPathComponent("status.txt"))
        return status
    }

    /// The same read the widget's timeline makes (Hearth Brain in brain mode), then the words.
    static func live() async -> String {
        guard let dir = folder(create: false) ?? folder() else { return "cp-lock-live-failed no folder" }
        let started = Date()
        _ = await CpLiveSnapshot.fetchReporting()
        // What the Lock Screen extension draws: the same App Group reader, after the app's read.
        guard let read = CpLockScreenStore.shared?.read(now: Date()) else { return "cp-lock-live-failed no app group" }
        let input = read.input
        let now = Date()
        let phase = cpLockPhase(input, now: now)
        let copy = cpLockCopy(phase, staleAge: cpLockStaleAge(input, phase: phase, now: now), now: now)
        let timing = String(format: "read %.2f s", now.timeIntervalSince(started))
        let mode = input.brainMode ? "brain" : "phone"
        let status = "cp-lock-live-done mode=\(mode) \(timing) phase=\(phaseName(phase))"
        _ = write(CpLockRenderSheet(rows: [Row(name: "Live", copy: copy)], light: false,
                                    rect: CGSize(width: 160, height: 72), circle: 72),
                  to: dir.appendingPathComponent("live-dark.png"))
        write(text: status + "\n" + describe("Live", copy), to: dir.appendingPathComponent("live.txt"))
        return status
    }

    private static func phaseName(_ phase: CpLockPhase) -> String {
        String(describing: phase).components(separatedBy: "(").first ?? "?"
    }

    /// Every form each line offers, then the one the rectangle draws in the Pro's slot.
    static func describe(_ name: String, _ copy: CpLockCopy) -> String {
        let size = CGSize(width: 160, height: 72)
        let s = CpLockMetrics.rectScale(size), room = CpLockMetrics.rectTextWidth(size)
        func drawn(_ forms: [String], _ base: CGFloat, _ weight: UIFont.Weight) -> String {
            cpLockFit(forms, width: room) { CpLockLine.width($0, size: base * s * $1, weight: weight) }
                .map { "\($0.text)@\(Int($0.scale * 100))%" } ?? "NONE-FITS"
        }
        return """
            [\(name)] rect: \(copy.title) | \(drawn(copy.body, CpLockMetrics.bodySize, .bold)) | \
            \(drawn(copy.sub, CpLockMetrics.subSize, .regular))\(copy.bar == nil ? "" : " | bar") \
            · circle: \(copy.circle.value ?? copy.circle.glyph ?? "") \(copy.circle.unit) ring=\(copy.circle.ring.map { String(format: "%.2f", $0) } ?? "none") \
            · inline: \(copy.inline.joined(separator: " / "))
            """
    }

    private static func folder(create: Bool = true) -> URL? {
        let base = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = base.appendingPathComponent("cp-lock-render", isDirectory: true)
        guard create else { return FileManager.default.fileExists(atPath: dir.path) ? dir : nil }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return dir
        } catch {
            NSLog("[CpLockRender] cannot create \(dir.lastPathComponent): \(error)")
            return nil
        }
    }

    @discardableResult
    private static func write(text: String, to url: URL) -> Bool {
        do { try text.write(to: url, atomically: true, encoding: .utf8); return true } catch {
            NSLog("[CpLockRender] cannot write \(url.lastPathComponent): \(error)")
            return false
        }
    }

    private static func write<V: View>(_ view: V, to url: URL) -> Bool {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        renderer.isOpaque = true
        guard let data = renderer.uiImage?.pngData() else {
            NSLog("[CpLockRender] no image for \(url.lastPathComponent)")
            return false
        }
        do { try data.write(to: url); return true } catch {
            NSLog("[CpLockRender] cannot write \(url.lastPathComponent): \(error)")
            return false
        }
    }
}

/// One sheet: a row per state, the rectangle, the circle and the inline line on the mock's Lock
/// Screen wallpaper. Lock Screen ink is simulated: white on the dark wallpaper, dark on the light.
private struct CpLockRenderSheet: View {
    let rows: [CpLockScreenRenderer.Row]
    let light: Bool
    let rect: CGSize
    let circle: CGFloat

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("ChargePoint Lock Screen · built views · \(light ? "light" : "dark") · \(Int(rect.width))×\(Int(rect.height)) / \(Int(circle)) pt")
                .font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary)
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .center, spacing: 14) {
                    Text(row.name).font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                        .frame(width: 92, alignment: .leading)
                    CpLockRectangularView(copy: row.copy).frame(width: rect.width, height: rect.height)
                    CpLockCircularView(copy: row.copy).frame(width: circle, height: circle)
                    CpLockInlineView(copy: row.copy)
                        .font(.system(size: CpLockMetrics.inlineSize, weight: .semibold))
                        .frame(width: CpLockMetrics.inlineWidths[3], height: 26, alignment: .leading)
                }
            }
        }
        .padding(18)
        .background(wallpaper)
        .environment(\.colorScheme, light ? .light : .dark)
    }

    private var wallpaper: some View {
        ZStack {
            (light ? Color(red: 0.86, green: 0.88, blue: 0.93) : Color(red: 0.08, green: 0.10, blue: 0.16))
            RadialGradient(colors: [light ? Color(red: 0.72, green: 0.78, blue: 0.95) : Color(red: 0.23, green: 0.29, blue: 0.48), .clear],
                           center: UnitPoint(x: 0.3, y: 0.2), startRadius: 0, endRadius: 420)
            RadialGradient(colors: [light ? Color(red: 0.93, green: 0.78, blue: 0.86) : Color(red: 0.42, green: 0.23, blue: 0.35), .clear],
                           center: UnitPoint(x: 0.8, y: 0.85), startRadius: 0, endRadius: 420)
        }
    }
}
#endif
