import Foundation
import Testing
@testable import HearthKit

/// QA-94 (P1, F-104a: "Yes, all widgets"): no Home Screen widget opens Hearth by itself. Every
/// widget's content lies on a full-bleed no-op control, so a blank, text, title, placeholder, busy
/// or unavailable tap does nothing; a details page opens only from an explicit "Title ›" link
/// (F-105 Q13); "+N more" is only text.
@Suite("Every widget opens nothing by itself (QA-94 source)")
struct WidgetNoOpenSourceTests {
    static func source(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// `source` from `start` to the next top-level `}` line.
    static func block(_ source: String, from start: String) throws -> Substring {
        let begin = try #require(source.range(of: start), "\(start)")
        let end = try #require(source[begin.upperBound...].range(of: "\n}\n"))
        return source[begin.lowerBound..<end.upperBound]
    }

    @Test("Every widget's content lies on the catcher, ChargePoint's on its own")
    func cardStyledContentCatches() throws {
        let styled = try Self.block(try Self.source("HearthWidgets/CardStyledContent.swift"), from: "struct CardStyledContent")
        #expect(styled.contains("if catchesTaps { WidgetTapCatcher(kind: kind.widgetKitKind) }\n            content"), "the catcher sits under the content")
        #expect(styled.contains("self.catchesTaps = kind != .chargePoint"))
    }

    static let widgets = ["BatteryWidget", "ActivityWidget", "LightsWidget", "QuickWidget", "FavouritesWidget",
                          "CarWidget", "AlarmWidget"]

    @Test("Every widget draws through CardStyledContent", arguments: widgets)
    func widgetsGoThroughTheCatcher(_ name: String) throws {
        let widget = try Self.block(try Self.source("HearthWidgets/HearthWidgetBundle.swift"), from: "struct \(name): Widget {")
        #expect(widget.contains("CardStyledContent(beacon:"), "\(name)")
        #expect(!widget.contains(".widgetURL("), "\(name): a whole-widget tap opens Hearth")
    }

    @Test("The Thermostat's placeholders, card and small square draw through CardStyledContent; only the Lock Screen pair keeps its tap")
    func thermostat() throws {
        let bundle = try Self.source("HearthWidgets/HearthWidgetBundle.swift")
        let placeholder = try Self.block(bundle, from: "private struct ThermostatPlaceholderView")
        #expect(placeholder.components(separatedBy: "CardStyledContent(beacon: .thermostat)").count == 3)
        let card = try Self.block(bundle, from: "private struct ThermostatBeaconEntryView")
        #expect(!card.contains(".widgetURL("))
        let compact = try Self.block(bundle, from: "private struct CompactThermostatEntryView")
        // The Lock Screen slots hold no control: their whole tap opens the readings (iOS's own rule).
        #expect(compact.components(separatedBy: ".widgetURL(").count == 2)
        #expect(compact.contains("case .accessoryRectangular, .accessoryCircular:\n            content.widgetURL("))
    }

    @Test("No widget view has a whole-card tap", arguments: [
        "Shared/CarBeaconView.swift", "Shared/ThermostatBeaconView.swift", "Shared/AlarmBeaconView.swift",
        "Shared/Panels/BeaconPanelBody.swift", "Shared/Panels/BeaconPanelHeader.swift",
        "Shared/Panels/BeaconPanelMore.swift", "Shared/Panels/LightsHeader.swift",
    ])
    func noWholeCardTap(_ path: String) throws {
        #expect(!(try Self.source(path)).contains(".widgetURL("), "\(path)")
    }

    @Test("Car and Thermostat open their readings from \"Title ›\" (F-105 Q13)")
    func titleLinks() throws {
        let header = try Self.source("Shared/Panels/BeaconPanelHeader.swift")
        #expect(header.contains("Link(destination: titleLink)"))
        #expect(header.contains("Image(systemName: \"chevron.right\")"))
        #expect(try Self.source("Shared/CarBeaconView.swift").contains("titleLink: readingsLink"))
        #expect(try Self.source("Shared/ThermostatBeaconView.swift")
            .contains("titleLink: payload.flatMap { thermostatReadingsURL(for: $0.destination) }"))
    }

    @Test("\"+N more\" is only text")
    func moreIsText() throws {
        let more = try Self.block(try Self.source("Shared/Panels/BeaconPanelMore.swift"), from: "struct BeaconPanelMore")
        #expect(!more.contains("Button(") && !more.contains("Link("))
    }

    /// iOS's waiting look takes the touch from the catcher under the card, and iOS then gives the tap to a key close by:
    /// a tap on the Alarm card's stamp unlocked the front door (2026-12-23). So it is used only through `waitingLook`,
    /// which lays the catcher over it (coverage.py checks which catcher at every use).
    @Test("iOS's waiting look always comes with the catcher over it")
    func waitingLookHasItsCatcher() throws {
        let look = try Self.source("Shared/WaitingLook.swift")
        #expect(look.contains("if isOn { invalidatableContent().overlay { catcher() } } else { self }"))
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        var users: Set<String> = []
        for folder in ["Shared", "HearthWidgets", "Hearth", "HearthKit/Sources"] {
            let files = try #require(FileManager.default.enumerator(atPath: root.appendingPathComponent(folder).path))
            for case let file as String in files where file.hasSuffix(".swift") {
                let code = try Self.source("\(folder)/\(file)").components(separatedBy: "\n")
                    .map { $0.components(separatedBy: "//")[0] }
                if code.contains(where: { $0.contains("invalidatableContent") }) { users.insert("\(folder)/\(file)") }
            }
        }
        #expect(users == ["Shared/WaitingLook.swift"])
        for (path, catcher) in [("Shared/CpCard/CpCardView.swift", ".waitingLook(card.surface == .widget) { CpWidgetTapCatcher() }"),
                                ("Shared/Panels/LightsTile.swift", ".waitingLook(pending) { WidgetTapCatcher(kind: LightsPageStore.widgetKind) }"),
                                ("Shared/CpConfirmStepView.swift", ".waitingLook(!waitsAboveTitle) { CpWidgetTapCatcher() }"),
                                ("Shared/CpConfirmStepView.swift", ".waitingLook(waitsAboveTitle) { CpWidgetTapCatcher() }")] {
            #expect(try Self.source(path).contains(catcher), "\(path)")
        }
        // A waiting tile is no key (a catcher over a key's label would take its tap), so the timeline ends its wait.
        #expect(try Self.source("Shared/Panels/LightsPagedPanelView.swift").contains("if tile.tile.live && !tile.pending {"))
        #expect(try Self.source("HearthWidgets/HearthWidgetBundle.swift").contains("result.drawings.map { LightsEntry(date: $0.date, panel: $0.panel) }"))
        let drawings = try Self.source("HearthKit/Sources/HearthKit/LightsOrderHold.swift")
        #expect(drawings.contains("lightsDrawDates(page: result.page, remaining: result.remaining, after: now)"))
        #expect(drawings.contains("Set(lightsRedrawDates(remaining: remaining, after: now)"))
        #expect(drawings.contains("size: size, readAt: now, now: date).panel"),
                "the entry drawn ahead knows when its lights were read")
    }

    /// iOS gives a tap on its own timers and waiting look to a key close by: on the garage's moving bar three taps out of three
    /// disarmed the home, with a catcher laid over it (QA-370, 2026-12-23). So no card whose keys arm, disarm, lock, unlock, open or
    /// close draws one outside a key: only the ring in Stop, a real key, moves. Every widget file is read, so a new one anywhere fails
    /// here until it stands inside a key, or is listed with no such key on its card and its own taps on the Simulator.
    @Test("No card with a key that arms, locks or opens draws a system timer or waiting look outside a key (QA-370)")
    func nothingMovesBesideACommandKey() throws {
        let moving = /ProgressView\(|style: ?\.(timer|relative|offset)|Text\(timerInterval:|TimelineView|invalidatableContent|\.waitingLook/
        let commandKey = /\b(Alarm|Arm|Disarm|Lock|Unlock|Door|Garage)\w*Intent\(/
        // How many lines of each file draw one. ChargePoint's and the Lights card's keys do none of the six.
        let listed = ["Shared/WidgetProgressViews.swift": 1,      // Stop's ring, checked below
                      "Shared/WaitingLook.swift": 1,              // the look itself
                      "Shared/Panels/LightsTile.swift": 1,        // a waiting light
                      "Shared/Panels/BeaconPanelKey.swift": 2,    // inside a key: its ring
                      "Shared/CpCard/CpCardView.swift": 2, "Shared/CpLiveIslandViews.swift": 3,
                      // Its timer, and one waiting look in either of two places, by text size (QA-401).
                      "Shared/CpConfirmStepView.swift": 3]
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        var found: [String: Int] = [:], rings: [String: Int] = [:], withKeys: Set<String> = []
        for folder in ["Shared", "HearthWidgets"] {
            let files = try #require(FileManager.default.enumerator(atPath: root.appendingPathComponent(folder).path))
            for case let file as String in files where file.hasSuffix(".swift") {
                let path = "\(folder)/\(file)", lines = try Self.code(path).components(separatedBy: "\n")
                let count = lines.filter { $0.contains(moving) }.count
                if count > 0 { found[path] = count }
                let ring = lines.filter { $0.contains("WidgetProgressRing(") }.count
                if ring > 0 { rings[path] = ring }
                if lines.contains(where: { $0.contains(commandKey) }) { withKeys.insert(path) }
            }
        }
        #expect(found == listed)
        #expect(withKeys.isSuperset(of: ["Shared/AlarmBeaconView.swift", "Shared/AlarmGarageRowView.swift"]))
        #expect(withKeys.isDisjoint(with: listed.keys), "a timer or waiting look in a file with such a key")
        // The ring stands in the compact row's key label, and only a real key asks for it: Stop. "Locking…" and a garage that can't
        // stop are labels, no controls, so they say it in words only.
        #expect(try Self.block(Self.code("Shared/WidgetProgressViews.swift"), from: "struct WidgetProgressRing").contains("ProgressView(timerInterval: range"))
        #expect(rings == ["Shared/AlarmCompactDoorRow.swift": 1])
        #expect(try Self.block(Self.code("Shared/AlarmCompactDoorRow.swift"), from: "struct AlarmCompactDoorLabel").contains("WidgetProgressRing("))
        let garage = try Self.code("Shared/AlarmGarageRowView.swift")
        let asks = garage.components(separatedBy: "\n").filter { $0.contains("progress") && $0.contains("ring") }
        #expect(asks.count == 1 && asks[0].contains("label(keyWord(action), ring: action == .stop ? garage.progress?.ring : nil)"))
        let key = try #require(garage.range(of: "GrownKey(intent: DoorActionIntent(")), ring = try #require(garage.range(of: "ring: action == .stop"))
        #expect(key.upperBound < ring.lowerBound && !garage[key.upperBound..<ring.lowerBound].contains("} else"))
        #expect(!(try Self.code("Shared/AlarmBeaconView.swift")).contains("ring:"))
    }

    /// A file's code without its line comments.
    static func code(_ path: String) throws -> String {
        try source(path).components(separatedBy: "\n").map { $0.components(separatedBy: "//")[0] }.joined(separator: "\n")
    }

    /// ChargePoint's countdown and working key still move outside a control: its catcher lies on them.
    @Test("What still moves outside a control lies under the widget's catcher")
    func movingTimersAreCaught() throws {
        for (path, moving) in [("Shared/CpCard/CpCardView.swift", ".overlay { if isCountdown, card.surface == .widget { CpWidgetTapCatcher() } }"),
                               ("Shared/CpCard/CpCardView.swift", ".overlay { if card.surface == .widget { CpWidgetTapCatcher() } }")] {
            #expect(try Self.source(path).contains(moving), "\(path)")
        }
    }

    @Test("The ↻ ring holds no invalidatable content (it would lose its tap to the catcher, #284)")
    func refreshRingIsAControl() throws {
        let freshness = try Self.source("Shared/BeaconFreshness.swift")
        let label = try #require(freshness.range(of: "private var refreshLabel: some View {"))
        let end = try #require(freshness[label.upperBound...].range(of: "\n    }\n"))
        #expect(!freshness[label.upperBound..<end.lowerBound].contains(".invalidatableContent(") && !freshness[label.upperBound..<end.lowerBound].contains(".waitingLook"))
        #expect(!(try Self.code("Shared/BeaconFreshness.swift")).contains(".waitingLook"), "nor does the stamp (QA-370)")
        // For every widget, never only ChargePoint's (#284 made it ChargePoint-only; restored here).
        #expect(!freshness.contains(".invalidatableContent(isChargePoint)") && !freshness.contains("isChargePoint"))
        // And the ↻ is a real Button target on every widget: the ring is its label.
        #expect(freshness.contains("Button(intent: CpWidgetRefreshIntent()) { refreshLabel }.buttonStyle(.plain)"))
        #expect(freshness.contains("Button(intent: WidgetRefreshIntent(kind, thermostatOrigin: thermostatOriginBinding(thermostatSelection))) { refreshLabel }"))
        // Every widget header draws this one stamp and ↻.
        for path in ["Shared/Panels/BeaconPanelHeader.swift", "Shared/Panels/LightsHeader.swift", "Shared/ThermostatBeaconView.swift"] {
            #expect(try Self.source(path).contains("BeaconFreshness("), "\(path)")
        }
    }

    @Test("The catcher's intent is a plain AppIntent that opens nothing")
    func catcherIntent() throws {
        let intent = try Self.block(try Self.source("Shared/WidgetTapCatcher.swift"), from: "struct WidgetBlankTapIntent")
        #expect(intent.contains(": AppIntent") && !intent.contains("LiveActivityIntent"))
        #expect(intent.contains("openAppWhenRun: Bool { false }"))
        let catcher = try Self.block(try Self.source("Shared/WidgetTapCatcher.swift"), from: "struct WidgetTapCatcher")
        #expect(catcher.contains("Button(intent: WidgetBlankTapIntent(widget:") && catcher.contains(".accessibilityHidden(true)"))
    }

    @Test("No widget word promises a tap: only an explicit key opens anything (QA-95, F-104)", arguments: [
        "HearthKit/Sources/HearthKit/Panels/PanelRail.swift", "HearthKit/Sources/HearthKit/Panels/QuickPanel.swift",
        "HearthKit/Sources/HearthKit/ClimateFetch.swift", "HearthKit/Sources/HearthKit/AlarmView.swift",
    ])
    func noTapToCopy(_ path: String) throws {
        let code = try Self.source(path).split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        #expect(!code.contains { $0.contains("\"Tap to") }, "\(path)")
    }

    @Test("\"Sign in\" signs in: a widget's or Home's Sign in opens the reconnect sheet, not the settings page (QA-96)")
    func signInSignsIn() throws {
        let app = try Self.source("Hearth/HearthApp.swift")
        #expect(app.contains("case .signIn:\n                // \"Sign in\" signs in: the reconnect sheet, never the settings page (QA-96).\n                presentedSheet = .reconnect(UUID(), returningTo: nil)"))
        #expect(app.contains("case .signIn:\n            retireThermostat()\n            presentedSheet = .reconnect(UUID(), returningTo: nil)"))
        #expect(try Self.source("Hearth/Home/HomeView.swift").contains("onRoute(.signIn)"))
        #expect(widgetSetupDestination(kindID: nil, haConnected: true, reconnect: true) == .signIn)
    }

    @Test("At the largest text sizes the Car card keeps ↻, Open Tesla and its setup key (QA-97, F-105 Q15)")
    func carReadableSummaryKeepsItsKeys() throws {
        let summary = try Self.block(try Self.source("Shared/CarBeaconView.swift"), from: "private struct CarReadableSummary")
        #expect(summary.contains("if destination != nil { keys }"))
        #expect(summary.contains("Button(intent: WidgetRefreshIntent(Self.kind))"))
        #expect(summary.contains("Link(destination: URL(string: \"tesla://\")!)"))
        #expect(summary.contains("if let fix = carSummaryFixAction(payload.snapshot) {"))
        #expect(summary.contains("BeaconFixKey(action: fix, kind: Self.kind) { keyLabel($0) }"))
        // F-109e: short of height the state word moves into the Readings link ("Open · Readings ›"),
        // measured as drawn (no ViewThatFits); never a key lost, never the state.
        #expect(summary.contains("content(showIdentity: false, showsTitle: fits, width: geometry.size.width)"))
        #expect(summary.contains("let fits = titleRowFits(height: geometry.size.height)"))
        #expect(summary.contains("Text(linkWord.map { \"\\($0) · \\(readingsWord)\" } ?? readingsWord)"))
    }

    /// QA-97 on the Simulator at AX5 (2026-12-21): the three rows needed a few points more than the
    /// 164 pt card, and the overflow fell on the keys (↻ and Open Tesla cut at the bottom edge). At the
    /// accessibility sizes the summary is tight, and the word and the labels give way before a key does.
    @Test("At the accessibility sizes the Car summary's keys fit the card, never cut (QA-97)")
    func carReadableSummaryFitsAtAX5() throws {
        let summary = try Self.block(try Self.source("Shared/CarBeaconView.swift"), from: "private struct CarReadableSummary")
        #expect(summary.contains("private var tight: Bool { dynamicType.isAccessibilitySize }"))
        #expect(summary.contains(".padding(.vertical, tight ? CarSummaryMetrics.tightPadding : 8)"))
        #expect(summary.contains("spacing: tight ? CarSummaryMetrics.tightGap : 8"))
        // The state word shrinks on one line instead of wrapping onto the keys.
        #expect(summary.contains(".lineLimit(tight ? 1 : nil).minimumScaleFactor(tight ? CarSummaryMetrics.wordShrink : 1)"))
        // The keys' labels: one line, shrinking first, inside a 44 pt key.
        #expect(summary.components(separatedBy: ".padding(.vertical, tight ? CarSummaryMetrics.tightKeyPadding : 6)").count == 3)
        #expect(summary.components(separatedBy: ".lineLimit(tight ? 1 : nil).minimumScaleFactor(tight ? CarSummaryMetrics.labelShrink : 1)").count == 3)
    }

    @Test("The compact Thermostat's message card has a real key when it needs the person (QA-95, F-106)")
    func compactThermostatKey() throws {
        var snap = ThermostatSnapshot.sample
        snap.setup = true
        #expect(compactThermostatSetupAction(snap) == .connect)
        snap.setup = false
        snap.needsSettings = true
        snap.needsSignIn = true
        #expect(compactThermostatSetupAction(snap) == .signIn)
        snap.needsSignIn = false
        #expect(compactThermostatSetupAction(snap) == .openSettings)
        snap.needsSettings = false
        #expect(compactThermostatSetupAction(snap) == nil)
        let view = try Self.source("Shared/CompactThermostat/CompactThermostatMediumView.swift")
        // Sign in / Open Settings are the fix key (F-106); Connect its own arrow key.
        #expect(view.contains("BeaconFixKey(action: action, kind: Self.kind)"))
        #expect(view.contains("Button(intent: HaSetupIntent(reconnect: action.reconnect, kind: Self.kind))"))
        #expect(view.contains("private static let kind = \"com.rohit.hearth.thermostat\""))
    }
}
