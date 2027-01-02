import Testing
@testable import HearthKit

@Suite("Routines page: a step's name and symbol")
struct RoutineStepTextTests {
    @Test("A lock and the alarm go by their device, and every symbol stays")
    func namesAndSymbols() {
        let steps: [(id: String, name: String, symbol: String)] = [
            ("lock.front_door", "Front Door", "lock.fill"),
            ("alarm_control_panel.home_alarm", "Alarm", "shield.fill"),
            ("cover.garage_1", "Close Garage", "door.garage.closed"),
            ("light.kitchen", "Kitchen off", "lightbulb.fill"),
            // The words in a device's own name count for the symbol too.
            ("lock.office_door", "Office Door", "lightbulb.fill"),
            ("lock.closet", "Closet", "door.garage.closed"),
            ("cover.office_garage", "Close Office Garage", "lightbulb.fill")
        ]
        for step in steps {
            #expect(RoutineStepText.name(step.id) == step.name)
            #expect(RoutineStepText.symbol(step.id) == step.symbol, "\(step.id)")
        }
    }
}
