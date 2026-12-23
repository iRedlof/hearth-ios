import Foundation
import Testing
@testable import HearthKit

/// F-106: a card that needs a fix shows one explicit key in its key slot, "Sign in" when the cause is
/// auth, otherwise "Open Settings" (that card's own page), spoken "Sign in to <card>" / "Open <card>
/// settings". The key replaces the slot's key and never stacks; ↻ still shows and only reads.
/// Covers (iOS): Activity in repair, the Alarm card's doors signed out or with a "Set up…" error, and
/// Quick, Favourites and Lights (and Batteries) in error states outside the Setup phase.
@Suite("Fix keys: Sign in / Open Settings, ↻ only reads (F-106)")
struct WidgetFixKeyTests {
    static let signedOut = "Signed out: sign in again"
    static let setUp = "Set up the activity sensors in Settings"
    static let missing = "Not found: check the entity"

    /// The error, the key it needs.
    static let fixes: [(String, PanelAction)] = [(signedOut, .signIn), (setUp, .openSettings), (missing, .openSettings)]

    private static func expectFix(_ prompt: PanelPrompt?, _ error: String, _ action: PanelAction,
                                  _ card: String, sourceLocation: SourceLocation = #_sourceLocation) {
        #expect(prompt?.action == action, "\(card) · \(error)", sourceLocation: sourceLocation)
        #expect(prompt?.message == error, "\(card) · \(error): the reason stays on the card", sourceLocation: sourceLocation)
        // keyOnly hides the header's ↻ (`BeaconPanelBody`): a fix key never does.
        #expect(prompt?.keyOnly == false, "\(card) · \(error): ↻ still shows", sourceLocation: sourceLocation)
    }

    // MARK: The key for each card's state

    @Test("Activity in repair, with or without earlier events", arguments: fixes)
    func activity(_ error: String, _ action: PanelAction) {
        let now = Date()
        let kept = ActivitySnapshot.sample.items.map {
            ActivityItem(at: now.addingTimeInterval(-600), kind: $0.kind, text: $0.text, by: $0.by, entityId: $0.entityId,
                         name: $0.name, action: $0.action, eventKey: $0.eventKey)
        }
        for items in [kept, []] {
            let panel = activityPanel(ActivitySnapshot(items: items, checkedAt: "9:41 AM", state: .failed, error: error), now: now)
            Self.expectFix(panel.prompt, error, action, "Activity")
            #expect(panel.notice == nil, "the reason is said once, on the prompt")
        }
    }

    @Test("Quick actions outside Setup: a failed read", arguments: fixes)
    func quickFailed(_ error: String, _ action: PanelAction) {
        for keys in [QuickSnapshot.sample.keys, []] {
            Self.expectFix(quickPanel(QuickSnapshot(keys: keys, checkedAt: "", state: .failed, error: error)).prompt,
                           error, action, "Quick")
        }
    }

    @Test("Favourites outside Setup: a failed read", arguments: fixes)
    func favouritesFailed(_ error: String, _ action: PanelAction) {
        for items in [FavSnapshot.sample.items, []] {
            Self.expectFix(favouritesPanel(FavSnapshot(items: items, checkedAt: "", state: .failed, error: error)).prompt,
                           error, action, "Favourites")
        }
    }

    @Test("Lights outside Setup: a failed read, last-known lights kept or none", arguments: fixes)
    func lightsFailed(_ error: String, _ action: PanelAction) {
        for lights in [LightsSnapshot.sample.lights, []] {
            let snap = LightsSnapshot(summary: lightsSummary(lights, now: .now), checkedAt: "", state: .failed,
                                      error: error, lights: lights)
            let panel = lightsPagedPanel(snap, hidden: [], pending: [:], stored: nil, size: .medium, now: .now).panel
            Self.expectFix(panel.prompt, error, action, "Lights")
        }
    }

    @Test("Batteries outside Setup: a failed read", arguments: fixes)
    func batteriesFailed(_ error: String, _ action: PanelAction) {
        let snap = BatterySnapshot(summary: BatterySnapshot.sample.summary, checkedAt: "", state: .failed, error: error)
        Self.expectFix(batteryPanel(snap).prompt, error, action, "Batteries")
    }

    private static let config = HaConfig(baseUrl: "https://ha.example.com", token: "token", entityId: "",
                                         scriptIdsJson: "[\"script.movie\",\"script.gone\"]",
                                         favouriteIdsJson: "[\"switch.fan\",\"switch.gone\"]")

    /// F-106a: a chosen entity removed in Home Assistant while the others still answer. Every
    /// working tile stays, the missing one reads Unavailable (as on Android), and the notice keeps
    /// its fix key in the footer slot; the prompt stands in for the body only when the whole read fails.
    @Test("Quick: one chosen script is gone, the others answer — tiles kept, the fix key in the footer")
    func quickPartlyMissing() {
        let replies: [String: Result<String, HaError>] = [
            "script.movie": .success(#"{"entity_id":"script.movie","state":"off","attributes":{"friendly_name":"Movie"}}"#),
            "script.gone": .failure(HaError(Self.missing, code: 404)),
        ]
        let snap = mapQuickSnapshot(Self.config, replies: replies)
        #expect(snap.state == .ready && snap.error == Self.missing)
        let panel = quickPanel(snap)
        #expect(panel.prompt == nil, "the working chip is never hidden")
        #expect(panel.tiles.map(\.name) == ["Movie", "Gone"])
        #expect(panel.tiles.map(\.live) == [true, false])
        #expect(panel.tiles.last?.reading == PanelCopy.unavailable)
        #expect(panel.notice == Self.missing)
        #expect(panel.fix == .openSettings)
    }

    @Test("Favourites: one chosen favourite is gone, the others answer — tiles kept, the fix key in the footer")
    func favouritesPartlyMissing() {
        let replies: [String: Result<String, HaError>] = [
            "switch.fan": .success(#"{"entity_id":"switch.fan","state":"on","attributes":{"friendly_name":"Fan"}}"#),
            "switch.gone": .failure(HaError(Self.missing, code: 404)),
        ]
        let snap = mapFavouritesSnapshot(Self.config, replies: replies)
        #expect(snap.state == .ready && snap.error == Self.missing)
        let panel = favouritesPanel(snap)
        #expect(panel.prompt == nil)
        #expect(panel.tiles.map(\.live) == [true, false])
        #expect(panel.notice == Self.missing)
        #expect(panel.fix == .openSettings)
    }

    @Test("A whole failed read: the prompt and its key stand in for the body, no footer key beside it", arguments: fixes)
    func wholeReadFailed(_ error: String, _ action: PanelAction) {
        let panel = quickPanel(QuickSnapshot(keys: QuickSnapshot.sample.keys, checkedAt: "", state: .failed, error: error))
        #expect(panel.prompt?.action == action)
        #expect(panel.fix == nil, "never two fix keys")
    }

    @Test("A read with nothing to fix has no footer key")
    func noFooterKey() {
        #expect(quickPanel(QuickSnapshot(keys: QuickSnapshot.sample.keys, checkedAt: "9:41 AM", state: .ready)).fix == nil)
        #expect(quickPanel(QuickSnapshot(keys: QuickSnapshot.sample.keys, checkedAt: "", state: .ready,
                                         error: "Can't reach Home Assistant")).fix == nil)
    }

    @Test("A read that failed for no fix the person can make keeps its tiles and draws no key (↻ reads)")
    func unreachableHasNoFixKey() {
        let unreachable = "Can't reach Home Assistant"
        #expect(quickPanel(QuickSnapshot(keys: QuickSnapshot.sample.keys, checkedAt: "", state: .failed,
                                         error: unreachable)).prompt == nil)
        #expect(quickPanel(QuickSnapshot(keys: QuickSnapshot.sample.keys, checkedAt: "9:41 AM", state: .ready)).prompt == nil)
        #expect(panelPrompt(state: .failed, error: unreachable, hasItems: false, choice: "", empty: "")?.action == nil)
    }

    @Test("The Setup phase keeps its own key (Connect), the rail saying what is missing")
    func setupPhaseUnchanged() {
        #expect(panelPrompt(state: .setup, error: nil, hasItems: false, choice: "", empty: "")
                == PanelPrompt(message: PanelCopy.connectHome, action: .connect, keyOnly: true))
    }

    // MARK: The key's words and where it goes

    static let cards: [(String, String)] = [
        ("com.rohit.hearth.activity", "Activity"), ("com.rohit.hearth.quick", "Quick actions"),
        ("com.rohit.hearth.favourites", "Favourites"), ("com.rohit.hearth.lights", "Lights"),
        ("com.rohit.hearth.battery", "Batteries"), ("com.rohit.hearth.alarm", "Alarm"),
        ("com.rohit.hearth.car", "Car"), ("com.rohit.hearth.thermostat", "Thermostat"),
    ]

    @Test("The key reads \"Sign in\" / \"Open Settings\" and is spoken with its card's name", arguments: cards)
    func spokenLabels(_ kind: String, _ card: String) {
        #expect(widgetCardName(kindID: kind) == card)
        #expect(PanelAction.signIn.label == "Sign in")
        #expect(PanelAction.openSettings.label == "Open Settings")
        #expect(PanelAction.signIn.spokenLabel(card: widgetCardName(kindID: kind)) == "Sign in to \(card)")
        #expect(PanelAction.openSettings.spokenLabel(card: widgetCardName(kindID: kind)) == "Open \(card) settings")
    }

    @Test("Only Sign in and Open Settings are fix keys; Connect and Choose… speak their own words")
    func fixKeysOnly() {
        #expect(PanelAction.signIn.isFix && PanelAction.openSettings.isFix)
        #expect(!PanelAction.connect.isFix && !PanelAction.choose("Choose scripts").isFix)
        #expect(PanelAction.connect.spokenLabel(card: "Quick actions") == "Connect")
        #expect(PanelAction.choose("Choose scripts").spokenLabel(card: "Quick actions") == "Choose scripts")
        #expect(widgetCardName(kindID: "") == "Hearth")
    }

    @Test("Sign in opens the sign-in sheet; Open Settings opens that card's own page", arguments: cards)
    func targets(_ kind: String, _ card: String) throws {
        let expected = try #require(HomeWidgetKind(widgetKitKind: kind))
        #expect(widgetSetupDestination(kindID: kind, haConnected: true, reconnect: PanelAction.signIn.reconnect) == .signIn)
        #expect(widgetSetupDestination(kindID: kind, haConnected: true, reconnect: PanelAction.openSettings.reconnect)
                == .widgetPage(expected))
    }

    // MARK: Car at the accessibility sizes

    @Test("Car's readable summary: Connect before Home Assistant is set up, Sign in or Open Settings for a fix, else none")
    func carSummaryKey() {
        var snap = CarSnapshot.sample
        snap.needsSettings = false
        #expect(carSummaryFixAction(snap) == nil, "nothing to fix: Open Tesla")
        snap.needsSettings = true
        snap.error = nil
        #expect(carSummaryFixAction(snap) == .connect, "not set up: Connect, as the card's own prompt")
        snap.error = "Not found: check the entity"
        #expect(carSummaryFixAction(snap) == .openSettings)
        snap.error = "Signed out: sign in again"
        snap.needsSignIn = true
        #expect(carSummaryFixAction(snap) == .signIn)
    }

    // MARK: The Alarm card's doors

    @Test("The doors signed out, or with a \"Set up…\" or missing-entity error, need the person's fix")
    func alarmDoors() {
        for (error, action) in Self.fixes {
            #expect(beaconNeedsSettings(error))
            #expect(panelRecoveryAction(setup: false, needsSignIn: beaconNeedsSignIn(error)) == action, "\(error)")
        }
    }
}
