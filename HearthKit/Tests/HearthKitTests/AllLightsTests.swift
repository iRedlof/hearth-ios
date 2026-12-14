import Foundation
import Testing
@testable import HearthKit

/// The All lights screen's model: rooms A–Z, the "3 on" summary, Hidden, and the All off targets.
@Suite("All lights groups the visible lights by room, with a summary, Hidden and All off")
struct AllLightsTests {
    private func light(_ id: String, _ name: String, area: String? = nil, on: Bool = false,
                       available: Bool = true, dimmable: Bool = false, percent: Int? = nil) -> Light {
        Light(id: id, name: name, on: on, percent: percent, since: nil, available: available,
              area: area, dimmable: dimmable)
    }

    private func fixture(_ id: String) -> Light? { fixtureLights.first { $0.id == "light.\(id)" } }

    @Test func modelScenarioA() throws {
        let m = allLightsModel(fixtureLights, hidden: autoHiddenA)
        #expect(m.subtitle == "35 lights in 8 rooms"); #expect(m.onTitle == "3 on")
        #expect(m.onDetail == "Kitchen Island · Floor Lamp · Desk Lamp")
        #expect(m.rooms.map(\.header).prefix(2) == ["Bedroom · All off", "Dining · All off"])
        #expect(m.rooms.first { $0.name == "Kitchen" }?.header == "Kitchen · 1 on")
        #expect(m.hiddenTitle == "Hidden · 6")
    }

    @Test func roomsSortAToZWithNameOrderInside() {
        let m = allLightsModel(fixtureLights, hidden: autoHiddenA)
        #expect(m.rooms.map(\.name) == ["Bedroom", "Dining", "Garage", "Hall", "Kitchen", "Living", "Office", "Porch"])
        // Name order inside a room; a lit light is not pulled to the room's top.
        #expect(m.rooms.first { $0.name == "Kitchen" }?.lights.map(\.id) == lightIds([
            "kitchen_ceiling", "kitchen_island", "pantry_light", "pendant_lights",
            "under_cabinet_strip_left", "under_cabinet_strip_right",
        ]))
        #expect(m.rooms.flatMap(\.lights).count == 35)
        #expect(Set(m.hidden.map(\.id)) == autoHiddenA)
    }

    @Test func noAreaGoesLastUnderOther() {
        let lights = [light("light.b", "B"), light("light.a", "A", area: "Zoo"), light("light.c", "C", area: "Attic", on: true)]
        let m = allLightsModel(lights, hidden: [])
        #expect(m.rooms.map(\.name) == ["Attic", "Zoo", "Other"])
        #expect(m.rooms.map(\.header) == ["Attic · 1 on", "Zoo · All off", "Other · All off"])
        #expect(m.subtitle == "3 lights in 3 rooms")
    }

    @Test func roomNameFallsBackToOther() {
        #expect(allLightsRoomName(light("light.a", "A", area: "Den")) == "Den")
        #expect(allLightsRoomName(light("light.a", "A")) == "Other")
        #expect(allLightsRoomName(light("light.a", "A", area: "  ")) == "Other")
    }

    @Test func singularCountsAndNoHidden() {
        let m = allLightsModel([light("light.a", "A", area: "Den")], hidden: ["light.gone"])
        #expect(m.subtitle == "1 light in 1 room")
        #expect(m.hidden.isEmpty); #expect(m.hiddenTitle == nil)
    }

    @Test func noVisibleLights() {
        let m = allLightsModel([light("light.a", "A")], hidden: ["light.a"])
        #expect(m.subtitle == "No lights to show")
        #expect(m.rooms.isEmpty); #expect(m.hiddenTitle == "Hidden · 1")
    }

    @Test func allOffSkipsHidden() {
        #expect(allOffTargets(fixtureLights, hidden: autoHiddenA) == ["light.kitchen_island", "light.floor_lamp", "light.desk_lamp"])
    }

    @Test func allOffSkipsUnavailableAndOff() {
        let lights = [light("light.a", "A", on: true, available: false), light("light.b", "B"),
                      light("light.c", "C", on: true)]
        #expect(allOffTargets(lights, hidden: []) == ["light.c"])
        #expect(allOffTargets([light("light.b", "B")], hidden: []).isEmpty)
    }

    @Test func brightnessOnlyForDimmableOn() throws {
        #expect(showsBrightness(try #require(fixture("kitchen_island"))))
        #expect(showsBrightness(try #require(fixture("floor_lamp"))))
        #expect(!showsBrightness(try #require(fixture("desk_lamp"))))
        #expect(!showsBrightness(try #require(fixture("kitchen_ceiling"))))
        #expect(!showsBrightness(light("light.x", "X", on: true, available: false, dimmable: true)))
    }

    @Test func brightnessPercentClamps() {
        #expect(brightnessPercent(0) == 1); #expect(brightnessPercent(-5) == 1)
        #expect(brightnessPercent(42.4) == 42); #expect(brightnessPercent(42.6) == 43)
        #expect(brightnessPercent(100) == 100); #expect(brightnessPercent(250) == 100)
        #expect(brightnessPercent(.nan) == 1); #expect(brightnessPercent(.infinity) == 100)
    }

    @Test func everyLightOff() {
        let lights = fixtureLights.map {
            Light(id: $0.id, name: $0.name, on: false, percent: nil, since: nil, available: $0.available,
                  area: $0.area, dimmable: $0.dimmable)
        }
        let m = allLightsModel(lights, hidden: autoHiddenA)
        #expect(m.onTitle == "0 on")
        #expect(m.onDetail == "Every light is off")
        #expect(m.rooms.allSatisfy { $0.header.hasSuffix(" · All off") })
    }

    @Test func hiddenLitLightIsIgnored() {
        let m = allLightsModel(fixtureLights, hidden: autoHiddenA)
        // coffee_plug_led is on but hidden: not in "3 on", not in Kitchen's count.
        #expect(!m.onDetail.contains("Coffee Plug LED"))
        #expect(m.hidden.contains { $0.id == "light.coffee_plug_led" })
    }

    @Test func readingsMatchTheWidget() throws {
        #expect(allLightsReading(try #require(fixture("kitchen_island"))) == "On · 80%")
        #expect(allLightsReading(light("light.x", "X", on: true)) == "On")
        #expect(allLightsReading(try #require(fixture("kitchen_ceiling"))) == "Off")
        #expect(allLightsReading(try #require(fixture("closet_light"))) == "Unavailable")
    }

    // MARK: - The brightness bar's drag

    @Test func sidewaysDragAdjustsAndVerticalScrolls() {
        #expect(brightnessDragIntent(dx: 12, dy: 3) == .adjust)
        #expect(brightnessDragIntent(dx: -12, dy: 3) == .adjust)
        #expect(brightnessDragIntent(dx: 3, dy: 12) == .scroll)
        #expect(brightnessDragIntent(dx: 3, dy: -12) == .scroll)
        // A 45° drag is a scroll: the page wins ties.
        #expect(brightnessDragIntent(dx: 10, dy: 10) == .scroll)
    }

    @Test func shortMoveIsUndecided() {
        #expect(brightnessDragIntent(dx: 0, dy: 0) == .undecided)
        #expect(brightnessDragIntent(dx: brightnessDragSlop - 1, dy: 0) == .undecided)
        #expect(brightnessDragIntent(dx: brightnessDragSlop, dy: 0) == .adjust)
    }
}
