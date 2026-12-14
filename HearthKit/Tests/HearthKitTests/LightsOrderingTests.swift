import Foundation
import Testing
@testable import HearthKit

/// Order, pages, page reset and pager dots for the Lights widget. Test names are shared with
/// Android's `LightsOrderingTest`; expected ids are Appendix B.
@Suite("Lights order on-first by room and name, in pages that reset when the lit set changes")
struct LightsOrderingTests {
    private func light(_ id: String, _ name: String, area: String?, on: Bool = false) -> Light {
        Light(id: id, name: name, on: on, percent: nil, since: nil, area: area)
    }

    @Test func orderScenarioA() throws {
        #expect(fixtureLights.count == 41)
        #expect(orderedLights(fixtureLights, hidden: autoHiddenA).map(\.id) == expectedOrderA)   // 35 ids
    }

    @Test func orderScenarioB() throws {
        #expect(expectedOrderB.count == 36)
        #expect(orderedLights(fixtureLights, hidden: hiddenB).map(\.id) == expectedOrderB)
    }

    @Test func hiddenLitLightIsIgnored() throws {
        let shown = orderedLights(fixtureLights, hidden: autoHiddenA)
        #expect(!shown.contains { $0.id == "light.coffee_plug_led" })
        #expect(lightsOnSignature(shown) == fixtureOnSignature)
        #expect(lightsOnSignature(orderedLights(fixtureLights, hidden: hiddenB)) == fixtureOnSignature)
    }

    @Test func noAreaSortsLastAsOther() {
        let lights = [
            light("light.a", "Attic", area: nil),
            light("light.b", "Blank", area: "  "),
            light("light.p", "Porch", area: "Porch"),
            light("light.o", "Other Room", area: "Other"),   // a real area named "Other" sorts as itself
        ]
        #expect(orderedLights(lights, hidden: []).map(\.id) == ["light.o", "light.p", "light.a", "light.b"])
        #expect(lightsRoomFallback == "Other")
    }

    @Test func nameOrderIsNaturalAndCaseFolded() {
        #expect(lightsNameOrder("Lamp 2", "Lamp 10"))
        #expect(lightsNameOrder("alpha", "Beta"))
        #expect(!lightsNameOrder("Beta", "alpha"))
        #expect(!lightsNameOrder("Lamp", "lamp") && !lightsNameOrder("lamp", "Lamp"))   // case-folded: equal
        #expect(lightsNameOrder("Lamp", "Lamp 1"))                                       // prefix first
        #expect(lightsNameOrder("Lamp 01", "Lamp 1"))                                    // equal value: scalars decide
        #expect(!lightsNameOrder("Lamp 1", "Lamp 01"))
        #expect(lightsNameOrder("Lamp 9", "Lamp 99999999999999999999999"))                // beyond Int64
        #expect(lightsNameOrder("a-", "a1"))                                             // "-" (U+2D) < "1" (U+31)
        #expect(lightsNameOrder("Zebra", "Éclair"))                                      // scalar value, not locale
    }

    @Test func tiesBreakByEntityId() {
        let lights = [light("light.b", "Lamp", area: "Den"), light("light.a", "lamp", area: "Den")]
        #expect(orderedLights(lights, hidden: []).map(\.id) == ["light.a", "light.b"])
    }

    @Test func litGroupIsOrderedByRoomThenName() {
        let lights = [
            light("light.z", "Zed", area: "Attic"),
            light("light.y", "Yard", area: nil, on: true),
            light("light.k2", "Lamp 10", area: "Kitchen", on: true),
            light("light.k1", "Lamp 2", area: "Kitchen", on: true),
            light("light.b", "Bed", area: "Bedroom", on: true),
            Light(id: "light.u", name: "Unavailable", on: true, percent: nil, since: nil, available: false, area: "Attic"),
        ]
        #expect(orderedLights(lights, hidden: []).map(\.id)
            == ["light.b", "light.k1", "light.k2", "light.y", "light.u", "light.z"])
        #expect(lightsOnSignature(orderedLights(lights, hidden: [])) == "light.b,light.k1,light.k2,light.y")
    }

    @Test func pageSizes() throws {
        let a = orderedLights(fixtureLights, hidden: autoHiddenA)
        let b = orderedLights(fixtureLights, hidden: hiddenB)
        #expect(lightsPageSize(.large) == 10)
        #expect(lightsPageSize(.medium) == 6)
        #expect((0..<4).map { lightsPage(a, page: $0, pageSize: 10).count } == [10, 10, 10, 5])
        #expect((0..<6).map { lightsPage(a, page: $0, pageSize: 6).count } == [6, 6, 6, 6, 6, 5])
        #expect((0..<4).map { lightsPage(b, page: $0, pageSize: 10).count } == [10, 10, 10, 6])
        #expect((0..<6).map { lightsPage(b, page: $0, pageSize: 6).count } == [6, 6, 6, 6, 6, 6])
        #expect(lightsPageCount(items: 35, pageSize: 10) == 4)
        #expect(lightsPageCount(items: 36, pageSize: 6) == 6)
        #expect(lightsPageCount(items: 0, pageSize: 6) == 1)
    }

    @Test func pageContents() throws {
        let a = orderedLights(fixtureLights, hidden: autoHiddenA)
        #expect(lightsPage(a, page: 0, pageSize: 10).map(\.id) == Array(expectedOrderA[0..<10]))
        #expect(lightsPage(a, page: 0, pageSize: 10).last?.id == "light.dining_chandelier")
        #expect(lightsPage(a, page: 3, pageSize: 10).map(\.id)
            == lightIds(["reading_lamp", "front_door_sconces", "path_lights", "porch_light", "string_lights"]))
        #expect(lightsPage(a, page: 1, pageSize: 6).map(\.id) == Array(expectedOrderA[6..<12]))
        #expect(lightsPage(a, page: 1, pageSize: 6).first?.id == "light.primary_bedroom_reading_nook_lamp")
        #expect(lightsPage(a, page: 1, pageSize: 6).last?.id == "light.window_candles")
        #expect(lightsPage(a, page: 4, pageSize: 10).isEmpty)
        #expect(lightsPage(a, page: -1, pageSize: 10).isEmpty)
        #expect(lightsPage([], page: 0, pageSize: 10).isEmpty)
    }

    @Test func resolveKeepsPageForSameOnSet() {
        #expect(resolveLightsPage(.init(page: 2, onSignature: "s"), onSignature: "s", pageCount: 4).page == 2)
    }

    @Test func resolveResetsWhenOnSetChanges() {
        #expect(resolveLightsPage(.init(page: 2, onSignature: "s"), onSignature: "t", pageCount: 4)
            == .init(page: 0, onSignature: "t"))
    }

    @Test func resolveClampsToLastPage() {
        #expect(resolveLightsPage(.init(page: 3, onSignature: "s"), onSignature: "s", pageCount: 2).page == 1)
        #expect(resolveLightsPage(.init(page: -2, onSignature: "s"), onSignature: "s", pageCount: 2).page == 0)
        #expect(resolveLightsPage(.init(page: 3, onSignature: "s"), onSignature: "s", pageCount: 0).page == 0)
    }

    @Test func resolveStartsAtFirstPage() {
        #expect(resolveLightsPage(nil, onSignature: "s", pageCount: 4) == .init(page: 0, onSignature: "s"))
    }

    @Test func pageStateRoundTripsThroughJSON() throws {
        let state = LightsPageState(page: 2, onSignature: fixtureOnSignature)
        let data = try JSONEncoder().encode(state)
        #expect(try JSONDecoder().decode(LightsPageState.self, from: data) == state)
    }

    @Test func pageKeyIsPerKindAndFamily() {
        #expect(lightsPageKey(kind: "com.rohit.hearth.lights", size: .large) == "lightsPage.com.rohit.hearth.lights.large")
        #expect(lightsPageKey(kind: "com.rohit.hearth.lights", size: .medium) == "lightsPage.com.rohit.hearth.lights.medium")
    }

    @Test func pageFamilyNamesRoundTrip() {
        #expect(lightsPageFamily(.medium) == "medium")
        #expect(lightsPageFamily(.large) == "large")
        #expect(lightsPageFamilySize("medium") == .medium)
        #expect(lightsPageFamilySize("large") == .large)
        #expect(lightsPageFamilySize("small") == nil)
        #expect(lightsPageFamilySize("Large") == nil)
        #expect(lightsPageFamilySize("") == nil)
    }

    @Test func pagerDotsWindow() {
        #expect(pagerDots(page: 2, pages: 7, maxDots: 7) == [false, false, true, false, false, false, false])
        #expect(pagerDots(page: 0, pages: 19, maxDots: 7).count == 7)
        #expect(pagerDots(page: 0, pages: 19, maxDots: 7).first == true)
        #expect(pagerDots(page: 18, pages: 19, maxDots: 7).last == true)
        #expect(pagerDots(page: 9, pages: 19, maxDots: 7)[3] == true)
        #expect(pagerDots(page: 1, pages: 4, maxDots: 9) == [false, true, false, false])
        #expect(pagerDots(page: 0, pages: 1, maxDots: 7) == [true])
        #expect(pagerDots(page: 4, pages: 8, maxDots: 4) == [false, false, true, false])   // even window: centre-left
        #expect(pagerDots(page: 16, pages: 19, maxDots: 7) == [false, false, false, false, true, false, false])
        #expect(lightsPagerMaxDots(.medium) == 7)
        #expect(lightsPagerMaxDots(.large) == 9)
    }
}
