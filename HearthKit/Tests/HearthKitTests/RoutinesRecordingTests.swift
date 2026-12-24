import Testing
import Foundation
@testable import HearthKit

@Suite("Routines Recording Integration Tests")
struct RoutinesRecordingTests {
    // MARK: - GoodnightRuntime Recording Tests

    @Test("GoodnightRuntime records action-set on successful run")
    func testGoodnightRecordsOnSuccess() async {
        let house = GoodnightHouse()
        let result = await house.run(ha: house.haConfig(garage: nil))
        #expect(result.completed)
        #expect(house.record?.entityIDs == ["light.test_lamp", "light.test_spot", GoodnightHouse.door, GoodnightHouse.panel])
        #expect(house.record?.timestamp == GoodnightHouse.tap)
        #expect(house.record?.sourceKey == "goodnight")
    }

    @Test("GoodnightRuntime does NOT record when lock or arm fails",
          arguments: ["lock/lock", "alarm_control_panel/alarm_arm_night"])
    func testGoodnightDoesNotRecordOnFailure(command: String) async {
        let house = GoodnightHouse()
        house.status = ["/api/services/\(command)": 400]
        #expect(!(await house.run()).completed)
        #expect(house.record == nil)
    }
}
