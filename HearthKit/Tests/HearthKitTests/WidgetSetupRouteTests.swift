import Testing
@testable import HearthKit

/// A widget's setup key ("Choose favourites", "Connect", "Choose a door in Settings") opens the
/// page that fixes it: the widget's own page once Home Assistant is connected (Android opens the
/// widget's Settings scope the same way), else the Home Assistant page.
@Suite("Widget setup keys open the page that fixes them")
struct WidgetSetupRouteTests {
    @Test("Connected: the widget's own page", arguments: [
        ("com.rohit.hearth.favourites", HomeWidgetKind.favourites), ("com.rohit.hearth.quick", .quick),
        ("com.rohit.hearth.alarm", .alarm), ("com.rohit.hearth.thermostat", .thermostat),
        ("com.rohit.hearth.lights", .lights),
    ])
    func connectedOpensWidgetPage(kindID: String, kind: HomeWidgetKind) {
        #expect(widgetSetupDestination(kindID: kindID, haConnected: true, reconnect: false) == .widgetPage(kind))
    }

    @Test("Not connected yet: the Home Assistant page")
    func notConnected() {
        #expect(widgetSetupDestination(kindID: "com.rohit.hearth.favourites", haConnected: false, reconnect: false)
                == .homeAssistant)
    }

    @Test("Signed out: sign in again first")
    func signIn() {
        #expect(widgetSetupDestination(kindID: "com.rohit.hearth.alarm", haConnected: true, reconnect: true) == .signIn)
    }

    @Test("No kind (an older widget's key): the Home Assistant page, as before")
    func noKind() {
        #expect(widgetSetupDestination(kindID: nil, haConnected: true, reconnect: false) == .homeAssistant)
        #expect(widgetSetupDestination(kindID: "", haConnected: true, reconnect: false) == .homeAssistant)
    }

    @Test("A choose prompt's key says what to choose")
    func chooseKeyLabel() {
        #expect(PanelAction.choose("Choose favourites").label == "Choose favourites")
        #expect(PanelAction.choose("Choose favourites").reconnect == false)
    }
}

@Suite("Choose prompts name what to choose")
struct ChoosePromptTests {
    @Test("Favourites with nothing chosen offers Choose favourites")
    func favourites() {
        let config = HaConfig(baseUrl: "https://ha.example.com", token: "t", entityId: "")
        let panel = favouritesPanel(mapFavouritesSnapshot(config, replies: [:]))
        #expect(panel.prompt?.action == .choose("Choose favourites"))
    }

    @Test("Quick actions with nothing chosen offers Choose scripts")
    func quick() {
        let panel = quickPanel(QuickSnapshot(keys: [], checkedAt: "", state: .choose))
        #expect(panel.prompt?.action == .choose("Choose scripts"))
    }
}

/// Alarm and Thermostat set up: "Connect" only while Home Assistant is not connected; once it
/// is, the key says what to choose (Android has no separate copy for this case).
@Suite("Alarm and Thermostat setup keys")
struct SetupKeyLabelTests {
    private let connected = HaConfig(baseUrl: "https://ha.example.com", token: "t", entityId: "")

    @Test("Connected but nothing chosen: Choose …; not connected: Connect; signed out: Sign in")
    func labels() {
        #expect(widgetSetupAction(needsSignIn: false, haConnected: true, choose: "Choose alarm") == .choose("Choose alarm"))
        #expect(widgetSetupAction(needsSignIn: false, haConnected: false, choose: "Choose alarm") == .connect)
        #expect(widgetSetupAction(needsSignIn: true, haConnected: true, choose: "Choose alarm") == .signIn)
    }

    @Test("The Alarm snapshot knows Home Assistant is connected while the alarm is not chosen")
    func alarmSnapshot() {
        let chosenless = alarmStoredSnapshot(HaStoreSnapshot(config: connected, scope: "s"))
        #expect(chosenless.setup)
        #expect(chosenless.haConnected == true)
        let none = alarmStoredSnapshot(HaStoreSnapshot(config: nil, scope: "s"))
        #expect(none.haConnected != true)
    }

    @Test("The Thermostat snapshot knows Home Assistant is connected while no thermostat is chosen")
    func thermostatSnapshot() {
        let chosenless = thermostatEnvelope(HaStoreSnapshot(config: connected, scope: "s")).snapshot
        #expect(chosenless.setup)
        #expect(chosenless.haConnected)
        #expect(!thermostatEnvelope(HaStoreSnapshot(config: nil, scope: "s")).snapshot.haConnected)
    }
}

@Suite("Setup rail copy")
struct SetupRailTests {
    @Test("The setup rail asks to connect, or to choose once Home Assistant is connected")
    func detail() {
        #expect(panelSetupRail(icon: "shield.fill").detail == "Tap to connect")
        #expect(panelSetupRail(icon: "shield.fill", haConnected: true).detail == "Tap to choose")
    }
}
