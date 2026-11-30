import Testing
@testable import HearthKit

@Suite("Thermostat − and + keys: what VoiceOver says")
struct ClimateStepLabelTests {
    @Test("Each of the four keys says which setpoint it moves and which way")
    func fourDistinctNames() {
        let names = [
            climateStepAccessibilityLabel(side: .heat, up: false, value: "70°", enabled: true),
            climateStepAccessibilityLabel(side: .heat, up: true, value: "70°", enabled: true),
            climateStepAccessibilityLabel(side: .cool, up: false, value: "75°", enabled: true),
            climateStepAccessibilityLabel(side: .cool, up: true, value: "75°", enabled: true),
        ]
        #expect(names == ["Lower heat setpoint, now 70°", "Raise heat setpoint, now 70°",
                          "Lower cool setpoint, now 75°", "Raise cool setpoint, now 75°"])
        #expect(Set(names).count == 4)
    }

    @Test("A key at its limit says it is unavailable")
    func atTheLimit() {
        #expect(climateStepAccessibilityLabel(side: .cool, up: true, value: "75°", enabled: false)
                == "Raise cool setpoint, now 75°, unavailable")
    }
}
