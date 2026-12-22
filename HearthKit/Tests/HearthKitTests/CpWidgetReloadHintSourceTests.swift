import Foundation
import Testing

/// F-96: every reload of the ChargePoint widget the phone asks for leaves its hint just before it,
/// so the draw it causes is named by who asked, and an unhinted draw is never one of the phone's
/// own taken for the brain's push (#197's bug: `CpBrainCommands`' refresh after a command).
@Suite("Every ChargePoint reload leaves its hint")
struct CpWidgetReloadHintSourceTests {
    static var root: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
    }

    /// Every Swift file the app and the widget extension build.
    static func sources() throws -> [(path: String, lines: [String])] {
        try ["Hearth", "Shared", "HearthWidgets"].flatMap { folder -> [(String, [String])] in
            let base = root.appendingPathComponent(folder)
            let files = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
            return try files.map { url in
                let relative = folder + url.path.dropFirst(base.path.count)
                return (relative, try String(contentsOf: url, encoding: .utf8)
                    .split(separator: "\n", omittingEmptySubsequences: false).map(String.init))
            }
        }
    }

    /// Files whose `widgetKind` is the ChargePoint widget's.
    static let chargePointKindFiles: Set<String> = [
        "Hearth/CpBackgroundRefresh.swift", "Shared/CpBrainPlugRefresh.swift", "Shared/CpPendingConfirmStore.swift",
    ]

    static func reloadsChargePoint(_ line: String, in file: String) -> Bool {
        // Settings reloads a set of kinds that may hold it. (Elsewhere `kind` is the tapped card's
        // own widget, the ChargePoint one having its own refresh, `CpBrainPlugRefresh`.)
        if file == "Hearth/SettingsRuntime.swift", line.contains("WidgetReloads.changed(kind: kind)") { return true }
        guard line.contains("reloadTimelines(ofKind:") else { return false }
        if line.contains("com.rohit.hearth.chargepoint") || line.contains("chargePointWidgetKind") { return true }
        return line.contains("ofKind: widgetKind") && chargePointKindFiles.contains(file)
    }

    @Test("Each ChargePoint reloadTimelines is just after a hint")
    func everyReloadIsHinted() throws {
        var checked = 0
        for (file, lines) in try Self.sources() {
            for (index, line) in lines.enumerated() where Self.reloadsChargePoint(line, in: file) {
                checked += 1
                let before = lines[max(0, index - 3)..<index].joined(separator: "\n")
                #expect(before.contains("noteReload("), "\(file):\(index + 1) reloads ChargePoint with no hint")
            }
        }
        #expect(checked >= 6, "found \(checked) ChargePoint reloads")
    }

    @Test("Every widget at once goes through WidgetReloads, which leaves the hint")
    func reloadAllIsHinted() throws {
        for (file, lines) in try Self.sources() where file != "Shared/WidgetReloads.swift" {
            for (index, line) in lines.enumerated() where line.contains("reloadAllTimelines()") {
                Issue.record("\(file):\(index + 1) reloads every widget without the ChargePoint hint")
            }
        }
    }

    @Test("A reload always says who asked; the command's refresh is its own wait's")
    func reasonsAreGiven() throws {
        for (file, lines) in try Self.sources() {
            for (index, line) in lines.enumerated()
            where line.contains("CpWidgetOperation.reload()") || line.contains("CpPendingConfirmStore.reloadWidget()")
                || (file == "Shared/CpWidgetOperation.swift" && line.trimmingCharacters(in: .whitespaces) == "reload()") {
                Issue.record("\(file):\(index + 1) reloads with no reason")
            }
        }
        let commands = try #require(try Self.sources().first { $0.path == "Shared/CpBrainCommands.swift" })
        let source = commands.lines.joined(separator: "\n")
        let refresh = try #require(source.range(of: "private static func refreshAfterCommand()"))
        let body = source[refresh.upperBound...].prefix(400)
        #expect(body.contains("CpWidgetOperation.reload(.ownWait)"), "the refresh after a command is ownWait")
    }

    @Test("A draw spends hints by when WidgetKit asked for it, not when its reads end")
    func drawIsDatedWhenAsked() throws {
        let sources = try Self.sources()
        let bundle = try #require(sources.first { $0.path == "HearthWidgets/CpWidget.swift" })
            .lines.joined(separator: "\n")
        let entry = try #require(bundle.range(of: "func getTimeline(in context: Context, completion: @escaping (Timeline<CpEntry>) -> Void) {"))
        let body = String(bundle[entry.upperBound...].prefix(2_400))
        let task = try #require(body.range(of: "Task {"))
        // Stamped on entry, before the brain reads the Task awaits.
        #expect(body[..<task.lowerBound].contains("let askedAt = Date()"), "getTimeline stamps its ask on entry")
        let draws = body.components(separatedBy: "CpPhoneLog.drawn(").dropFirst()
        #expect(draws.count == 2, "both of getTimeline's draws logged")
        for call in draws { #expect(call.prefix(260).contains("askedAt: askedAt"), "a draw logged with its ask") }
        // And the log spends hints by that time, never by its own clock.
        let log = try #require(sources.first { $0.path == "Shared/CpPhoneLog.swift" }).lines.joined(separator: "\n")
        let drawn = try #require(log.range(of: "static func drawn("))
        let drawnBody = log[drawn.lowerBound...].prefix(700)
        #expect(drawnBody.contains("askedAt: Date"), "drawn takes the ask's time")
        #expect(drawnBody.contains("draw(now: askedAt"), "the store spends hints by the ask's time")
    }
}
