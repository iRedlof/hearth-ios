import Foundation
import Testing
@testable import HearthKit

/// QA-474: until a widget has read anything, iOS draws its loading card (`placeholder(in:)`). Those of Lights, Quick actions and
/// Favourites drew the sample's lights and scripts as working keys, so a tap could switch a light or run a script of the home that
/// happens to have such an id. No loading card has a key that sends or a link that opens Hearth.
///
/// The views and providers only build on a Mac, so their text is read here; what the samples hold is run.
@Suite("A loading card's keys and links do nothing, on every widget in every size (QA-474 source)")
struct LoadingCardSourceTests {
    struct Card: Sendable, CustomTestStringConvertible {
        let kind: WidgetPreviewKind
        let size: String
        var testDescription: String { "\(kind.rawValue) \(size)" }
    }

    /// Every size the extension offers: `everyWidgetIsHere` fails when it offers another widget or size.
    static let cards: [Card] = WidgetPreviewKind.allCases.flatMap { kind in
        (kind.supportedFamilies.map(\.rawValue) + (kind == .thermostat ? ["accessoryRectangular", "accessoryCircular"] : []))
            .map { Card(kind: kind, size: $0) }
    }

    private static let bundlePath = "HearthWidgets/HearthWidgetBundle.swift"
    private static func source(_ path: String) throws -> String { try WidgetNoOpenSourceTests.source(path) }
    private static func block(_ path: String, from start: String) throws -> Substring {
        try WidgetNoOpenSourceTests.block(try source(path), from: start)
    }

    /// The widget's and its provider's names.
    private static func names(_ kind: WidgetPreviewKind) -> (widget: String, provider: String, path: String) {
        switch kind {
        case .car: ("CarWidget", "CarProvider", bundlePath)
        case .alarm: ("AlarmWidget", "AlarmProvider", bundlePath)
        case .thermostat: ("ThermostatWidget", "ThermostatProvider", bundlePath)
        case .chargepoint: ("ChargePointWidget", "CpProvider", "HearthWidgets/CpWidget.swift")
        case .battery: ("BatteryWidget", "BatteryProvider", bundlePath)
        case .activity: ("ActivityWidget", "ActivityProvider", bundlePath)
        case .lights: ("LightsWidget", "LightsProvider", bundlePath)
        case .quick: ("QuickWidget", "QuickProvider", bundlePath)
        case .favourites: ("FavouritesWidget", "FavouritesProvider", bundlePath)
        }
    }

    /// `placeholder(in:)` of the widget's provider.
    private static func placeholder(_ kind: WidgetPreviewKind) throws -> Substring {
        let names = names(kind), provider = try block(names.path, from: "struct \(names.provider): TimelineProvider")
        let start = try #require(provider.range(of: "func placeholder(in context: Context)"))
        let end = try #require(provider[start.upperBound...].range(of: "\n    func "))
        return provider[start.lowerBound..<end.lowerBound]
    }

    /// The lines of a file with a key or a link, but for the keys that only read (↻) or do nothing (the catcher).
    private static func keys(_ path: String) throws -> [String] {
        let key = /(Button|GrownKey|UsableKey|Toggle)\(.*intent: |Link\(destination: |\.widgetURL\(|\.onTapGesture/
        let harmless = /intent: (Cp)?Widget(Refresh|BlankTap)Intent\(/
        return try WidgetNoOpenSourceTests.code(path).components(separatedBy: "\n")
            .filter { $0.contains(key) && !$0.contains(harmless) }
    }

    @Test("No key on it sends and no link on it opens Hearth", arguments: cards)
    func nothingWorks(_ card: Card) throws {
        switch card.kind {
        case .battery, .activity: try readOnly(card.kind)
        case .alarm: try alarm()
        case .car: try car()
        case .chargepoint, .thermostat: try skeleton(card)
        case .lights, .quick, .favourites: try keysAreOnlyDrawn(card)
        }
    }

    /// Batteries and Activity: the card has no key but ↻, which only reads.
    private func readOnly(_ kind: WidgetPreviewKind) throws {
        #expect(batteryPanel(.sample).prompt == nil && activityPanel(.sample, now: Date()).prompt == nil)
        let files = kind == .battery ? ["BatteriesPanelView", "BatteryPanelRowView"] : ["ActivityPanelView", "ActivityPanelRowView"]
        for file in files {
            let path = "Shared/Panels/\(file).swift"
            #expect(try Self.keys(path).isEmpty, "\(file)")
            #expect(!(try Self.source(path)).contains("titleLink"), "\(file)")
        }
    }

    /// Alarm: a key without the home and the reading it was drawn from is only its label.
    private func alarm() throws {
        let sample = AlarmSnapshot.sample
        #expect(sample.requestScope.isEmpty && sample.alarmRevision.isEmpty)
        // What would draw one of the other keys: Connect, Sign in, Open Settings, a held step's, the garage's.
        #expect(!sample.setup && sample.error == nil && sample.doorError == nil && sample.doorSelected)
        #expect(sample.lockHeld == nil && sample.garage == nil)
        #expect(try Self.placeholder(.alarm).contains("snap: .sample)"))
        let card = try Self.source("Shared/AlarmBeaconView.swift")
        #expect(card.contains("private var hasOrigin: Bool { !snap.requestScope.isEmpty && !snap.alarmRevision.isEmpty }"))
        #expect(card.contains("if !hasOrigin {\n            doorLabel(title, size: size, tint: tint)\n        } else if action == .unlock {"))
        #expect(card.contains("if !hasOrigin || snap.commandPending || !snap.actions.contains(action) {"))
        #expect(try Self.keys("Shared/AlarmBeaconView.swift").count == 9, "a new key: is it off on the loading card?")
    }

    /// Car: the loading card's entry is inert.
    private func car() throws {
        #expect(try Self.placeholder(.car).contains("destination: .inert"))
        #expect(carReadingsURL(for: .inert) == nil && !CarSnapshot.sample.needsSettings)
        let card = try Self.source("Shared/CarBeaconView.swift")
        #expect(card.contains("interactionMode: payload.destination == .inert ? .inert : .live"))
        #expect(card.contains("private var readingsLink: URL? { interactionMode == .live ? carReadingsURL(for: readingsDestination) : nil }"))
        #expect(card.contains("} else if interactionMode == .inert {\n            actionLabel(Self.openTeslaTitle)\n        } else {"))
        #expect(card.contains("if destination != nil { keys }") && card.contains("if let destination {\n            Link(destination: destination)"))
        #expect(try Self.keys("Shared/CarBeaconView.swift").count == 3, "a new key: is it off on the loading card?")
    }

    /// ChargePoint and Thermostat: grey bars. On the Lock Screen a tap anywhere on the Thermostat opens Hearth, as on its real
    /// card: a widget there can hold no catcher.
    private func skeleton(_ card: Card) throws {
        let placeholder = try Self.placeholder(card.kind)
        #expect(placeholder.contains("isPlaceholder: true") || placeholder.contains("isPlaceholder = true"))
        #expect(try Self.keys("Shared/WidgetPlaceholderSkeleton.swift").isEmpty)
        guard card.kind == .thermostat else {
            #expect(try Self.source("HearthWidgets/CpWidget.swift")
                .contains("if entry.isPlaceholder { BeaconPlaceholderSkeleton(tone: entry.snap.tone) }"))
            return
        }
        #expect(try Self.block(Self.bundlePath, from: "private struct ThermostatWidgetEntryView")
            .contains("if entry.isPlaceholder { ThermostatPlaceholderView(tone: entry.snap.tone) }\n        else if "))
        let loading = try Self.block(Self.bundlePath, from: "private struct ThermostatPlaceholderView")
        #expect(!loading.contains("Button(") && !loading.contains("Link(") && !loading.contains(".widgetURL("))
        if card.size.hasPrefix("accessory") {
            #expect(try Self.block(Self.bundlePath, from: "private struct CompactThermostatEntryView")
                .contains("case .accessoryRectangular, .accessoryCircular:\n            content.widgetURL(thermostatReadingsURL("),
                    "the real card opens Hearth too")
        }
    }

    /// Lights, Quick actions and Favourites: the entry says it is a sample, and every key of the card asks for that first.
    private func keysAreOnlyDrawn(_ card: Card) throws {
        let entry = try card.kind == .lights ? Self.block(Self.bundlePath, from: "struct LightsProvider: TimelineProvider")
            : Self.placeholder(card.kind)
        #expect(entry.contains("isSample: true)"), "the loading card isn't marked")
        if card.kind == .lights { #expect(try Self.placeholder(.lights).contains("{ Self.sample(Self.size(context.family)) }")) }
        let widget = try Self.block(Self.bundlePath, from: "struct \(Self.names(card.kind).widget): Widget {")
        #expect(widget.contains("\n            }\n            .environment(\\.drawsKeysOnly, entry.isSample)\n"), "its keys aren't told")

        // The keys every card shares: ↻, and Open Hearth when not even one tile fits.
        #expect(try Self.source("Shared/BeaconFreshness.swift").contains("if drawsKeysOnly {\n                refreshLabel\n            } else if interactionsEnabled && kind =="))
        #expect(try Self.source("Shared/Panels/BeaconFixKey.swift").contains("if drawsKeysOnly {\n            drawn\n        } else if interactionsEnabled {"))
        #expect(try Self.keys("Shared/Panels/BeaconFixKey.swift").count == 1)
        guard card.kind == .lights else {
            #expect((card.kind == .quick ? quickPanel(.sample) : favouritesPanel(.sample)).prompt == nil)
            #expect(try Self.source("Shared/Panels/BeaconTilePanelView.swift")
                .contains("if drawsKeysOnly {\n            label\n        } else if planned.tile.live, !waits {"))
            #expect(try Self.keys("Shared/Panels/BeaconTilePanelView.swift").count == 1, "a new key: is it off on the loading card?")
            return
        }
        #expect(try Self.source("Shared/Panels/LightsPagedPanelView.swift")
            .contains("if drawsKeysOnly {\n            tile\n        } else if tile.tile.live && !tile.pending {"))
        #expect(try Self.source("Shared/Panels/LightsHeader.swift").contains("if drawsKeysOnly { title } else { Link(destination: LightsLink.url) { title } }"))
        for file in ["LightsPagedPanelView", "LightsHeader"] {
            #expect(try Self.keys("Shared/Panels/\(file).swift").count == 1, "\(file), a new key: is it off on the loading card?")
        }
        // One page: at both ends of it the pager's ▲ and ▼ are no keys (`UsableKey`).
        let panel = lightsPagedPanel(.sample, hidden: [], pending: [:], stored: nil, size: card.size == "large" ? .large : .medium, now: Date()).panel
        #expect(panel.pageCount == 1 && panel.prompt == nil && !panel.tiles.isEmpty)
    }

    /// iOS's widget gallery draws the same sample.
    @Test("Nor do they in the picture iOS's widget gallery shows", arguments: [WidgetPreviewKind.lights, .quick, .favourites])
    func galleryPicture(_ kind: WidgetPreviewKind) throws {
        let provider = try Self.block(Self.bundlePath, from: "struct \(Self.names(kind).provider): TimelineProvider")
        let preview = try #require(provider.components(separatedBy: "\n").first { $0.contains("if context.isPreview {") })
        #expect(preview.contains(kind == .lights ? "completion(Self.sample(size)); return" : "snap: .sample, isSample: true)); return"))
        #expect(provider.contains("isSample: true)"))
    }

    /// The second barrier, should a sample ever be drawn with working keys again.
    @Test("No sample holds an id a home could have", arguments: WidgetPreviewKind.allCases)
    func sampleIDs(_ kind: WidgetPreviewKind) {
        let ids: [String] = switch kind {
        case .car, .chargepoint: []   // none in them
        case .alarm: [AlarmSnapshot.sample.entityID, AlarmSnapshot.sample.lockID]
        case .thermostat: [ThermostatSnapshot.sample.entityID, ThermostatSnapshot.compactSample.entityID]
        case .battery: batteryPanel(.sample).rows.map(\.id)
        case .activity: []
        case .lights: LightsSnapshot.sample.lights.map(\.id)
        case .quick: QuickSnapshot.sample.keys.map(\.id)
        case .favourites: FavSnapshot.sample.items.map(\.id)
        }
        // Home Assistant's own rule: small letters, digits and "_" on both sides of one ".".
        for id in ids { #expect(id.wholeMatch(of: /[a-z0-9_]+\.[a-z0-9_]+/) == nil, "\(id)") }
    }

    @Test("A real card is never taken for a sample")
    func realCardsKeepTheirKeys() throws {
        let bundle = try Self.source(Self.bundlePath)
        for provider in ["LightsProvider", "QuickProvider", "FavouritesProvider"] {
            let block = try Self.block(Self.bundlePath, from: "struct \(provider): TimelineProvider")
            let start = try #require(block.range(of: "func getTimeline(in context: Context"))
            let end = try #require(block[start.upperBound...].range(of: "\n    }\n"))
            #expect(!block[start.upperBound..<end.lowerBound].contains("ample"), "\(provider)")
        }
        #expect(!bundle.contains("isSample = true") && !bundle.contains("drawsKeysOnly, true"))
    }

    @Test("Every widget and size the extension offers is among them")
    func everyWidgetIsHere() throws {
        let bundle = try Self.block(Self.bundlePath, from: "struct HearthWidgetBundle: WidgetBundle")
        let body = try #require(bundle.range(of: "var body: some Widget {\n"))
        let debug = try #require(bundle[body.upperBound...].range(of: "#if DEBUG"))
        let offered = bundle[body.upperBound..<debug.lowerBound].split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        let here = WidgetPreviewKind.allCases.map { "\(Self.names($0).widget)()" }
        // The Live Activity has no loading card.
        #expect(Set(offered.filter { !$0.isEmpty }) == Set(here + ["CpLiveActivityWidget()"]))
        for kind in WidgetPreviewKind.allCases {
            let names = Self.names(kind)
            #expect(try Self.block(names.path, from: "struct \(names.widget): Widget {")
                .contains(".supportedFamilies(WidgetPreviewKind.\(kind.rawValue).widgetKitFamilies)"), "\(kind.rawValue)")
        }
        let families = try Self.source("Shared/WidgetGalleryView.swift")
        #expect(families.contains("supportedFamilies.map(\\.widgetKitFamily) + (self == .thermostat ? Self.lockScreenFamilies : [])"))
        #expect(families.contains("static let lockScreenFamilies: [WidgetFamily] = [.accessoryRectangular, .accessoryCircular]\n"))
        #expect(Self.cards.count == 15)
    }
}
