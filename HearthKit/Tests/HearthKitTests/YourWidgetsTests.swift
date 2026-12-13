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

    @Test("Nothing chosen: the widget says what to choose")
    func chooseLines() {
        #expect(homeWidgetChooseLine(.favourites, config: connected) == "Choose favourites")
        #expect(homeWidgetChooseLine(.quick, config: connected) == "Choose scripts")
        #expect(homeWidgetChooseLine(.alarm, config: connected) == "Choose alarm")
        #expect(homeWidgetChooseLine(.thermostat, config: connected) == "Choose thermostat")
        // Lights reads every light without a choice; ChargePoint and Car have their own states.
        #expect(homeWidgetChooseLine(.lights, config: connected) == nil)
        #expect(homeWidgetChooseLine(.chargePoint, config: connected) == nil)
    }

    @Test("Chosen, or not connected yet: no choose line")
    func noChooseLine() {
        var chosen = connected
        chosen.favouriteIdsJson = #"["switch.coffee"]"#
        #expect(homeWidgetChooseLine(.favourites, config: chosen) == nil)
        let notConnected = HaConfig(baseUrl: "", token: "", entityId: "")
        #expect(homeWidgetChooseLine(.favourites, config: notConnected) == nil)
    }

    @Test("A placed widget with nothing chosen is a setup item that opens its own page, placed ones first")
    func items() {
        let items = yourWidgetItems(kinds: [.lights, .favourites, .car],
            placed: [.lights, .favourites],
            readings: [.car: WidgetReading(health: .error, stateLine: "Can't read")],
            chooseLines: [.favourites: "Choose favourites"])
        #expect(items.map(\.kind) == [.favourites, .lights, .car])
        let favourites = items[0]
        #expect(favourites.stateLine == "Choose favourites")
        #expect(favourites.health == .setup)
        #expect(favourites.route == .widget(.favourites))
        // A configured widget's problem never jumps ahead of the widgets on the Home Screen.
        #expect(items.last?.kind == .car)
    }
}
