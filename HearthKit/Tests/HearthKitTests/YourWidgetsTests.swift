import Testing
import Foundation
@testable import HearthKit

/// "Your widgets" lists what is on the Home Screen, not only what is configured: a placed
/// Favourites with nothing chosen shows "Choose favourites" and opens its page (TestFlight 80).
@Suite("Your widgets: placed and configured")
struct YourWidgetsTests {
    private let connected = HaConfig(baseUrl: "https://ha.example.com", token: "t", entityId: "")

    @Test("Placed kinds come first, then configured ones not placed, each once")
    func placedThenConfigured() {
        let kinds = yourWidgetKinds(placed: [.favourites, .lights, .favourites],
                                    configured: [.car, .lights, .chargePoint])
        #expect(kinds == [.lights, .favourites, .car, .chargePoint])
    }

    @Test("Each group keeps the dashboard's stable order, whatever order iOS reports")
    func stableOrder() {
        #expect(yourWidgetKinds(placed: [.chargePoint, .car, .lights], configured: [])
                == [.car, .lights, .chargePoint])
        #expect(yourWidgetKinds(placed: [], configured: [.chargePoint, .car]) == [.car, .chargePoint])
    }

    @Test("A placed widget iOS names by its WidgetKit kind maps back, and unknown kinds are dropped")
    func kindsFromWidgetKit() {
        #expect(HomeWidgetKind(widgetKitKind: "com.rohit.hearth.favourites") == .favourites)
        #expect(HomeWidgetKind(widgetKitKind: "com.rohit.hearth.chargepoint") == .chargePoint)
        #expect(HomeWidgetKind(widgetKitKind: "com.rohit.hearth.readable") == nil)
        #expect(placedWidgetKinds(["com.rohit.hearth.lights", "com.rohit.hearth.car-readings-probe-a",
                                   "com.rohit.hearth.lights"]) == [.lights])
    }

    @Test("Nothing chosen: the widget says what to choose and opens its page")
    func chooseLines() {
        #expect(homeWidgetSetup(.favourites, config: connected, ha: .connected, chargePointSignedIn: true)
                == HomeWidgetSetup(line: "Choose favourites", route: .widget(.favourites)))
        #expect(homeWidgetSetup(.quick, config: connected, ha: .connected, chargePointSignedIn: true)?.line == "Choose scripts")
        #expect(homeWidgetSetup(.alarm, config: connected, ha: .connected, chargePointSignedIn: true)?.line == "Choose alarm")
        #expect(homeWidgetSetup(.thermostat, config: connected, ha: .connected, chargePointSignedIn: true)?.line == "Choose thermostat")
        // Lights reads every light without a choice; Car needs nothing more once connected.
        #expect(homeWidgetSetup(.lights, config: connected, ha: .connected, chargePointSignedIn: true) == nil)
        #expect(homeWidgetSetup(.car, config: connected, ha: .connected, chargePointSignedIn: true) == nil)
    }

    @Test("Home Assistant not connected: every Home Assistant widget says Connect and opens the Home Assistant page")
    func notConnected() {
        let none = HaConfig(baseUrl: "", token: "", entityId: "")
        for kind in [HomeWidgetKind.favourites, .car, .lights, .alarm, .activity] {
            #expect(homeWidgetSetup(kind, config: none, ha: .notSetUp, chargePointSignedIn: true)
                    == HomeWidgetSetup(line: "Connect", route: .homeAssistant))
        }
    }

    @Test("ChargePoint signed out says Sign in and opens the ChargePoint page")
    func chargePointSignedOut() {
        #expect(homeWidgetSetup(.chargePoint, config: connected, ha: .connected, chargePointSignedIn: false)
                == HomeWidgetSetup(line: "Sign in", route: .chargePoint))
        #expect(homeWidgetSetup(.chargePoint, config: connected, ha: .connected, chargePointSignedIn: true) == nil)
    }

    @Test("Home Assistant signed out: Paused · sign in (Android's word), and the tap signs in")
    func signedOut() {
        for kind in [HomeWidgetKind.favourites, .car, .lights] {
            #expect(homeWidgetSetup(kind, config: connected, ha: .needsSignIn, chargePointSignedIn: true)
                    == HomeWidgetSetup(line: "Paused · sign in", route: .homeAssistant))
        }
        // ChargePoint does not read Home Assistant.
        #expect(homeWidgetSetup(.chargePoint, config: connected, ha: .needsSignIn, chargePointSignedIn: true) == nil)
    }

    @Test("Chosen: no setup word")
    func chosen() {
        var chosen = connected
        chosen.favouriteIdsJson = #"["switch.coffee"]"#
        #expect(homeWidgetSetup(.favourites, config: chosen, ha: .connected, chargePointSignedIn: true) == nil)
    }

    @Test("A placed widget that is not set up is a setup item with its word and route, placed ones first")
    func items() {
        let items = yourWidgetItems(kinds: [.lights, .favourites, .chargePoint, .car],
            placed: [.lights, .favourites, .chargePoint],
            readings: [.car: WidgetReading(health: .error, stateLine: "Can't read"),
                       .chargePoint: WidgetReading(health: .ok, stateLine: "75 plugs free")],
            setups: [.favourites: HomeWidgetSetup(line: "Choose favourites", route: .widget(.favourites)),
                     .chargePoint: HomeWidgetSetup(line: "Sign in", route: .chargePoint)])
        #expect(items.map(\.kind) == [.favourites, .chargePoint, .lights, .car])
        #expect(items[0].stateLine == "Choose favourites")
        #expect(items[0].health == .setup)
        #expect(items[0].route == .widget(.favourites))
        // A setup word beats a healthy reading: the card never says it is fine while the widget asks.
        #expect(items[1].stateLine == "Sign in")
        #expect(items[1].health == .setup)
        #expect(items[1].route == .chargePoint)
        // A configured widget's problem never jumps ahead of the widgets on the Home Screen.
        #expect(items.last?.kind == .car)
    }
}
