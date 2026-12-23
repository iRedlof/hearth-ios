import Foundation
import Testing
@testable import HearthKit

/// The view side of F-106 and the tap-matrix gate's source checks (QA-94): the fix key every card
/// draws, where it sits, that ↻ only reads beside it, that every provider's placeholder lies on the
/// no-op catcher, that a Thermostat ↻ with no origin is inert, and the compact square's readings "›".
@Suite("Fix keys, placeholders and inert keys (F-106, QA-94 source)")
struct WidgetFixKeySourceTests {
    private static func source(_ path: String) throws -> String { try WidgetNoOpenSourceTests.source(path) }
    private static func block(_ source: String, from start: String) throws -> Substring {
        try WidgetNoOpenSourceTests.block(source, from: start)
    }

    // MARK: F-106: the one fix key

    @Test("The fix key: Car's look (its font, arrow and height), its card's spoken words, and HaSetupIntent")
    func fixKey() throws {
        let source = try Self.source("Shared/Panels/BeaconFixKey.swift")
        let key = try Self.block(source, from: "struct BeaconFixKey")
        #expect(key.contains("Button(intent: HaSetupIntent(reconnect: action.reconnect, kind: kind)) { label(action.label) }"))
        // F-108d: its short label ("Settings") before it would shrink or be cut.
        #expect(source.contains("BeaconPanelKey(title: $0, shortTitle: action.distinctShortLabel, icon: BeaconFixKeyLook.icon, style: style)"))
        #expect(source.contains("static let icon = \"arrow.right\""))
        #expect(key.contains(".accessibilityLabel(action.spokenLabel(card: widgetCardName(kindID: kind)))"))
        // An inert sample draws the same key, not a control.
        #expect(key.contains("if interactionsEnabled {"))
    }

    @Test("Every card's Sign in / Open Settings is the fix key", arguments: [
        "Shared/Panels/BeaconPanelPrompt.swift", "Shared/CarBeaconView.swift", "Shared/AlarmBeaconView.swift",
        "Shared/ThermostatBeaconView.swift", "Shared/CompactThermostat/CompactThermostatMediumView.swift",
    ])
    func cardsDrawTheFixKey(_ path: String) throws {
        let code = try Self.source(path)
        #expect(code.contains("BeaconFixKey("), "\(path)")
        // No card words its own fix key any more.
        #expect(!code.contains("panelRecoveryAction(setup: false, needsSignIn: snap.needsSignIn).label"), "\(path)")
    }

    @Test("The prompt's key is the fix key for Sign in and Open Settings, its own key for Connect / Choose…")
    func promptKey() throws {
        let prompt = try Self.block(try Self.source("Shared/Panels/BeaconPanelPrompt.swift"), from: "struct BeaconPanelPrompt")
        #expect(prompt.contains("if action.isFix {"))
        #expect(prompt.contains("BeaconFixKey(action: action, kind: kind, style: keyStyle, interactionsEnabled: interactionsEnabled)"))
    }

    @Test("\"Title ›\" takes the touch room above it and across its column, never over what is below (F-109b)")
    func titleLinkTouchArea() throws {
        let header = try Self.source("Shared/Panels/BeaconPanelHeader.swift")
        #expect(header.contains(".padding(.top, PanelMetrics.bodyTopPadding)\n                .frame(maxWidth: .infinity, alignment: .leading)\n                .contentShape(Rectangle())\n            }\n            .padding(.top, -PanelMetrics.bodyTopPadding)"))
    }

    @Test("A partial read's fix key sits under the tiles, its notice right above it (F-106a, F-106b)")
    func partialReadFooterKey() throws {
        let tiles = try Self.block(try Self.source("Shared/Panels/BeaconTilePanelView.swift"), from: "struct BeaconTilePanelView")
        // F-106b: the notice sits directly above its fix key in the footer, measured with the grid.
        // QA-154: the panel plans its notice with the grid, with or without a key.
        #expect(tiles.contains("BeaconPanelBody(title: title, kind: kind, checked: panel.checked, notice: nil, prompt: panel.prompt,"))
        #expect(tiles.contains("sectionGap: PanelMetrics.sectionGap,"))
        #expect(tiles.contains("footer(panel.fix, step: body.notice, width: size.width, measure: measure, covered: drawing.coveredMessages)"))
        // F-108d: the key measured in the footer's width, its short label before any "…".
        #expect(tiles.contains("fit: PanelNoticeFit(step: step, lines: lines))\n                    // What a covered tile says about its last tap is said with the notice (#304).\n                    .accessibilityLabel(([notice] + covered).joined(separator: \", \"))\n            }\n            // F-108d: its label, then its short label, measured; never \"…\".\n            if let fix { BeaconFixKey(action: fix, kind: kind, width: width, measure: measure) }"))
        // Nothing fits: one key, measured like the fix key, never a blank body (F-108e).
        #expect(tiles.contains("} else if body.opensHearth {") && tiles.contains("BeaconFixKey(action: .openHearth, kind: kind, width: size.width, measure: measure)"))
        // Measured, never tried (F-100/F-111b).
        #expect(!tiles.contains("ViewThatFits("))
    }

    @Test("Headers and rails are measured as drawn and give way whole (F-108b/c/d)")
    func givesWayMeasured() throws {
        let rail = try Self.block(try Self.source("Shared/Panels/BeaconStatusRail.swift"), from: "struct BeaconStatusRail")
        #expect(rail.contains("panelRailPlan("))
        #expect(!rail.contains("ViewThatFits("))
        #expect(try Self.source("Shared/Panels/BeaconPanelBody.swift").contains(".within(width: headerWidth)"))
        // QA-154: every notice is measured as drawn (the body's, the tile panels', Lights').
        #expect(try Self.source("Shared/Panels/BeaconPanelBody.swift").contains("let fit = noticeFit(notice, width: headerWidth, height: height)"))
        #expect(try Self.source("Shared/Panels/LightsPagedPanelView.swift").contains("if let fit = BeaconPanelNotice.fit(notice, width: width, measure: measure, fits: fits) { return (fit, true) }"))
        let header = try Self.source("Shared/Panels/BeaconPanelHeader.swift")
        #expect(header.contains("} else if let width {\n            let fit = headerFit(width: width)"))
    }

    /// QA-94 review: a blank tap's reload draws the kept timeline and reads nothing.
    @Test("Every provider's timeline goes through the kept-timeline serve", arguments: [
        "BatteryProvider", "ActivityProvider", "LightsProvider", "QuickProvider", "FavouritesProvider",
        "CarProvider", "AlarmProvider", "ThermostatProvider",
    ])
    func providersSpareTheBlankTapRead(_ provider: String) throws {
        let block = try Self.block(try Self.source("HearthWidgets/HearthWidgetBundle.swift"), from: "struct \(provider)")
        let timeline = try #require(block.range(of: "func getTimeline(in context: Context"))
        let body = block[timeline.lowerBound...].prefix(600)
        #expect(body.contains("WidgetTimelineServe.serve(kind:"), "\(provider)")
        #expect(body.contains("family: context.family, completion: completion)"), "\(provider)")
    }

    @Test("The catcher stamps its widget's kind; each size spends it once")
    func catcherStampsItsWidget() throws {
        let catcher = try Self.block(try Self.source("Shared/WidgetTapCatcher.swift"), from: "struct WidgetTapCatcher")
        #expect(catcher.contains("Button(intent: WidgetBlankTapIntent(widget: kind))"))
        let intent = try Self.block(try Self.source("Shared/WidgetTapCatcher.swift"), from: "struct WidgetBlankTapIntent")
        #expect(intent.contains("WidgetBlankTapStore.stamps.stamp(kind: widget, at: Date())"))
        let serve = try Self.source("HearthWidgets/WidgetTimelineServe.swift")
        #expect(serve.contains("if WidgetBlankTapStore.stamps.spend(kind: kind, family: size, now: askedAt),\n           let hit = kept.kept(key, unchangedAt: change, as: Entry.self)"))
    }

    @Test("The fix key replaces the slot's key, never stacks with it")
    func replacesTheSlot() throws {
        // The two-panel widgets: the prompt (and its key) stands in for the items.
        let body = try Self.block(try Self.source("Shared/Panels/BeaconPanelBody.swift"), from: "struct BeaconPanelBody")
        #expect(body.contains("if let prompt {\n                BeaconPanelPrompt("))
        #expect(try Self.source("Shared/ThermostatBeaconView.swift").contains("if snap.needsSettings { recoveryKey } else { controlRow }"))
        #expect(try Self.source("Shared/AlarmBeaconView.swift").contains("if needsRecovery { recoveryKey } else { actionsRow.environment("))
        #expect(try Self.source("Shared/Panels/LightsPagedPanelView.swift").contains("if let prompt = shownPrompt {"))
    }

    @Test("The Alarm card's door and garage rows: \"Sign in\" / \"Open Settings\" in the row's key slot, spoken with the card")
    func alarmRows() throws {
        let alarm = try Self.source("Shared/AlarmBeaconView.swift")
        #expect(alarm.contains("doorLabel(doorFixWord(size), size: size)"))
        #expect(alarm.contains(".accessibilityLabel(doorFix.spokenLabel(card: widgetCardName(kindID: Self.kind)))"))
        let garage = try Self.source("Shared/AlarmGarageRowView.swift")
        #expect(garage.contains("label(fixWord(fix))"))
        #expect(garage.contains(".accessibilityLabel(fix.spokenLabel(card: widgetCardName(kindID: Self.kind)))"))
        #expect(!garage.contains("label(needsSignIn ? \"Sign in\" : \"Settings\")"))
        // "Open Settings" where the row has room for it beside its status, "Settings" where it hasn't.
        let words = try Self.source("Shared/WidgetProgressViews.swift")
        #expect(words.contains("func alarmFixWord("))
    }

    // MARK: ↻ only reads

    @Test("Beside a fix key the header keeps its ↻, and the ↻ only reads (never Settings, never the app)")
    func refreshOnlyReads() throws {
        let body = try Self.source("Shared/Panels/BeaconPanelBody.swift")
        #expect(body.contains(".freshness(inFlight: false, shown: prompt?.keyOnly != true)"))
        let lights = try Self.source("Shared/Panels/LightsPagedPanelView.swift")
        #expect(lights.contains("showsFreshness: panel.prompt?.keyOnly != true"))
        let freshness = try Self.source("Shared/BeaconFreshness.swift")
        #expect(!freshness.contains("HaSetupIntent") && !freshness.contains("Link("))
        let refresh = try Self.block(try Self.source("Shared/WidgetRefreshIntent.swift"), from: "struct WidgetRefreshIntent")
        #expect(!refresh.contains("openAppWhenRun") && !refresh.contains("HaSetupGate") && !refresh.contains("openURL"))
        // Every size of the kind reloads on a ↻; the tapped size's two reloads share one read (serve).
        #expect(refresh.contains("} else {\n            WidgetReloads.changed(kind: kind)"))
        let serve = try Self.source("HearthWidgets/WidgetTimelineServe.swift")
        #expect(serve.contains("switch kept.admit(key, now: askedAt, stamp: change, as: Entry.self, waiter:"))
    }

    // MARK: The tap-matrix gate's two checks

    /// W-ALL-PLACEHOLDER: WidgetKit draws `placeholder(in:)` through the widget's own configuration,
    /// so each provider's placeholder lies on the same catcher as its card.
    @Test("Each provider's placeholder body sits on the no-op catcher", arguments: [
        ("BatteryWidget", "BatteryProvider", "BatteryEntry", "battery"),
        ("ActivityWidget", "ActivityProvider", "ActivityEntry", "activity"),
        ("LightsWidget", "LightsProvider", "LightsEntry", "lights"),
        ("QuickWidget", "QuickProvider", "QuickEntry", "quick"),
        ("FavouritesWidget", "FavouritesProvider", "FavouritesEntry", "favourites"),
        ("CarWidget", "CarProvider", "CarEntry", "car"),
        ("AlarmWidget", "AlarmProvider", "AlarmEntry", "alarm"),
    ])
    func placeholderOnTheCatcher(_ widget: String, _ provider: String, _ entry: String, _ kind: String) throws {
        let bundle = try Self.source("HearthWidgets/HearthWidgetBundle.swift")
        let configuration = try Self.block(bundle, from: "struct \(widget): Widget {")
        #expect(configuration.contains("provider: \(provider)()"), "\(widget)")
        // The closure draws every entry it is given, the placeholder too, inside the catcher.
        #expect(configuration.contains("in\n            CardStyledContent(beacon: .\(kind)) {"), "\(widget)")
        let providerBlock = try Self.block(bundle, from: "struct \(provider)")
        #expect(providerBlock.contains("func placeholder(in context: Context) -> \(entry)"), "\(provider)")
        // The catcher is never switched off for a placeholder: only ChargePoint brings its own.
        let styled = try Self.block(try Self.source("HearthWidgets/CardStyledContent.swift"), from: "struct CardStyledContent")
        #expect(styled.components(separatedBy: "catchesTaps =").count == 2)
    }

    @Test("The Thermostat's placeholder sits on the catcher in every Home Screen slot")
    func thermostatPlaceholderOnTheCatcher() throws {
        let bundle = try Self.source("HearthWidgets/HearthWidgetBundle.swift")
        let provider = try Self.block(bundle, from: "struct ThermostatProvider")
        #expect(provider.contains("entry.isPlaceholder = true"))
        #expect(try Self.block(bundle, from: "private struct ThermostatWidgetEntryView")
            .contains("if entry.isPlaceholder { ThermostatPlaceholderView(tone: entry.snap.tone) }"))
        let placeholder = try Self.block(bundle, from: "private struct ThermostatPlaceholderView")
        #expect(placeholder.contains("case .systemSmall:\n            CardStyledContent(beacon: .thermostat) { CompactPlaceholderSkeleton() }"))
        #expect(placeholder.contains("default:\n            CardStyledContent(beacon: .thermostat) { BeaconPlaceholderSkeleton(tone: tone) }"))
    }

    /// W-THERMO-REFRESH-NOORIGIN (F-105 Q11): a key with no origin is drawn inert and must not fall
    /// through. The ↻ with no thermostat selection is no control (its intent would read nothing), and
    /// the card has no widgetURL, so its tap lands on the catcher and does nothing.
    @Test("Thermostat ↻ with no origin is inert and does not fall through")
    func thermostatRefreshWithoutOrigin() throws {
        #expect(thermostatOrigin(from: "") == nil)
        let freshness = try Self.source("Shared/BeaconFreshness.swift")
        #expect(freshness.contains("} else if interactionsEnabled && (kind != \"com.rohit.hearth.thermostat\" || thermostatSelection != nil) {"))
        #expect(freshness.contains("} else {\n                refreshLabel\n            }"), "no origin: the ring is drawn, not a control")
        let bundle = try Self.source("HearthWidgets/HearthWidgetBundle.swift")
        let card = try Self.block(bundle, from: "private struct ThermostatBeaconEntryView")
        #expect(card.contains("CardStyledContent(beacon: .thermostat)") && !card.contains(".widgetURL("))
        // And its intent reads nothing without an origin it can match.
        let refresh = try Self.source("Shared/WidgetRefreshIntent.swift")
        #expect(refresh.contains("guard let origin = HearthKit.thermostatOrigin(from: thermostatOrigin),\n                  let context = HaConfigStore.context(), origin.matches(context) else { return .result() }"))
    }

    // MARK: F-104a's Climate and Glance

    /// F-104a names Climate and Glance among the cards that get "Title ›" where a details page exists.
    /// On iOS, Glance (6ced2760) and Doors (28b035ba) are no widgets any more, and Climate is the
    /// Thermostat card (Home Assistant's climate entity), which already links "Thermostat ›" and,
    /// on the small square, its reading row "›".
    @Test("Climate and Glance on iOS: Glance is gone, Climate is the Thermostat card and is linked")
    func climateAndGlance() throws {
        #expect(HomeWidgetKind(rawValue: "glance") == nil && HomeWidgetKind(rawValue: "climate") == nil)
        let bundle = try Self.block(try Self.source("HearthWidgets/HearthWidgetBundle.swift"),
                                    from: "struct HearthWidgetBundle: WidgetBundle")
        for gone in ["GlanceWidget()", "ClimateWidget()", "DoorsWidget()"] { #expect(!bundle.contains(gone), "\(gone)") }
        #expect(bundle.contains("ThermostatWidget()"))
        #expect(try Self.source("Shared/ThermostatBeaconView.swift").contains("titleLink: payload.flatMap"))
    }

    // MARK: The compact Thermostat square's readings "›"

    @Test("The compact square's reading row is its \"›\" link to the readings; the Lock Screen keeps its widgetURL")
    func compactSquareReadingsLink() throws {
        let small = try Self.source("Shared/CompactThermostat/CompactThermostatSmallView.swift")
        #expect(small.contains("if let readingsLink {\n            Link(destination: readingsLink) {"))
        #expect(small.contains("Image(systemName: \"chevron.right\")"))
        #expect(small.contains(".accessibilityHint(\"Opens the thermostat's readings\")"))
        // The "›" takes its room from the hero, which scales; never from the rooms, whose names
        // would then be cut ("Downst…" at 170 pt, the render check of 2026-12-21).
        #expect(small.contains("let available = m.inner - k.pt(4) - k.pt(6) - glyphW\n"))
        #expect(small.contains("width: available - rooms.width - chevron)"))
        let widget = try Self.source("Shared/CompactThermostat/CompactThermostatWidgetView.swift")
        #expect(widget.contains("readingsLink: readingsLink"))
        let bundle = try Self.source("HearthWidgets/HearthWidgetBundle.swift")
        let entry = try Self.block(bundle, from: "private struct CompactThermostatEntryView")
        #expect(entry.contains("readingsLink: family == .systemSmall ? thermostatReadingsURL(for: entry.payload?.destination ?? .inert) : nil)"))
    }
}
