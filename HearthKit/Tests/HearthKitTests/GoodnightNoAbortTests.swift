import Foundation
import Testing
@testable import HearthKit

/// A Goodnight step that fails never stops the ones after it.
@Suite("Goodnight goes on after a failed step")
struct GoodnightNoAbortTests {
    private static let commands = ["cover/close_cover", "light/turn_off", "lock/lock", "alarm_control_panel/alarm_arm_night"]

    @Test("Each step's failure leaves the others", arguments: 0..<4)
    func oneFailure(failing: Int) async {
        let house = GoodnightHouse()
        house.status = ["/api/services/\(Self.commands[failing])": 400]
        let result = await house.run()
        #expect(house.services() == Self.commands)
        #expect([result.garagesClosed, result.lightsOff, result.locked, result.armed] == (0..<4).map { $0 != failing })
        #expect(house.record == nil)
    }

    @Test("One garage's failure leaves the next garage")
    func oneGarage() async {
        let house = GoodnightHouse([GoodnightHouse.cover("cover.test_one", "unavailable"), GoodnightHouse.cover("cover.test_two", "open")])
        let result = await house.run(ha: house.haConfig(doors: ["cover.test_one", "cover.test_two"], garage: nil, lock: "", panel: ""))
        #expect(house.commands.map(\.ids) == [["cover.test_two"]])
        #expect(result.garages.map(\.outcome) == [.unread, .done])
    }
}
