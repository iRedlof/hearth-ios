import Foundation
import Testing
@testable import HearthKit

/// QA-223: a key that can't be used now (− / + at the limit, the pager's ▲ on the first page) takes no tap at all. A
/// `.disabled` Button on a widget keeps the tap from the catcher under it and has no action of its own, so iOS
/// opened Hearth. Such a key is drawn by `UsableKey` instead: no Button, so the catcher takes the tap.
@Suite("A widget key that can't be used is no disabled button (QA-223 source)")
struct WidgetUnusableKeySourceTests {
    /// Views that never stand on a Home Screen widget of the shipped app, or cover no key.
    static let inert = [
        "Shared/WidgetGalleryView.swift",              // the app's own picture of a widget
        "Shared/ParityCatalog.swift",                  // DEBUG pictures in the app
        "HearthWidgets/ReadableConceptWidget.swift",   // a DEBUG-only widget without keys
        "Shared/AlarmCompactDoorRow.swift",            // the travel bar's own layer, over the row: the key under it takes the tap
    ]

    static func code() throws -> [(path: String, lines: [(number: Int, text: String)])] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try ["Shared", "HearthWidgets"].flatMap { folder in
            let files = try #require(FileManager.default.enumerator(atPath: root.appendingPathComponent(folder).path))
            return try files.compactMap { $0 as? String }.filter { $0.hasSuffix(".swift") }.sorted().map { file in
                let source = try String(contentsOf: root.appendingPathComponent("\(folder)/\(file)"), encoding: .utf8)
                let lines = source.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
                    .map { ($0.offset + 1, $0.element.trimmingCharacters(in: .whitespaces)) }.filter { !$0.1.hasPrefix("//") }
                return ("\(folder)/\(file)", lines)
            }
        }
    }

    @Test("No widget view disables a control, or a group with one inside")
    func nothingIsDisabled() throws {
        let files = try Self.code()
        #expect(files.count > 50, "the widgets' views weren't read")
        for file in files { for line in file.lines where line.text.contains(".disabled(") {
            Issue.record("\(file.path):\(line.number) disables a control: draw it with UsableKey")
        } }
    }

    @Test("Hit testing is only turned off where no widget key is")
    func hitTesting() throws {
        for file in try Self.code() where !Self.inert.contains(file.path) {
            for line in file.lines where line.text.contains(".allowsHitTesting(") {
                Issue.record("\(file.path):\(line.number) turns off hit testing on a widget")
            }
        }
    }

    @Test("The helper draws an unusable key as the same label without a control, spoken but not as a button")
    func helper() throws {
        let key = try WidgetNoOpenSourceTests.block(try WidgetNoOpenSourceTests.source("Shared/Panels/UsableKey.swift"), from: "struct UsableKey")
        let off = try #require(key.range(of: "} else {"))
        #expect(!key[off.upperBound...].contains("Button(") && !key[off.upperBound...].contains(".isButton"))
        #expect(key[off.upperBound...].contains(".accessibilityElement(children: .ignore).accessibilityAddTraits(.isStaticText)"))
    }

    @Test("The setpoints' − / + and the pager's ▲ / ▼ are drawn by it, and say so when they can't be used")
    func keys() throws {
        let thermostat = try WidgetNoOpenSourceTests.source("Shared/ThermostatBeaconView.swift")
        #expect(thermostat.components(separatedBy: "UsableKey(").count == 3)
        #expect(thermostat.contains("guard !stale else { return false }"), "an old reading's − / + can't be used")
        let pager = try WidgetNoOpenSourceTests.source("Shared/Panels/LightsPager.swift")
        #expect(pager.contains("UsableKey("))
        #expect(pager.contains(#".accessibilityLabel(enabled ? label : "\(label), unavailable")"#))
    }

    /// A disabled plain Button drew its label at half strength on top of the view's own opacity. `UsableKey` has no
    /// Button, so its number is the whole shade: 0.4 and 0.35 would draw these keys twice as bright as they were.
    @Test("An unusable key keeps the shade the disabled Button had")
    func shade() throws {
        let thermostat = try WidgetNoOpenSourceTests.source("Shared/ThermostatBeaconView.swift")
        #expect(thermostat.contains("static let unusableKeyOpacity = 0.2\n"))
        #expect(thermostat.components(separatedBy: "dimmed: Self.unusableKeyOpacity").count == 3)
        #expect(try WidgetNoOpenSourceTests.source("Shared/Panels/LightsSlot.swift").contains("static let pagerEndOpacity: Double = 0.175\n"))
    }
}
