import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// Home Assistant's 401 (QA-193) meets Goodnight and the card's late-Arm Disarm (QA-206): it may come after the
/// change began, so each command is sent once and a reading decides.
@Suite("A 401 with Goodnight's Arm about (QA-193, QA-206)")
struct RefusedLateArmTests {
    typealias House = GoodnightHouse
    private static let panel = "alarm_control_panel.home"

    /// `mayLand`: the Arm from before can still arm the panel.
    private static func disarm(_ states: [String], mayLand: Bool) async throws -> (AlarmActionResult, sends: Int) {
        nonisolated(unsafe) var reads = 0, sends = 0
        let result = try await executeAlarmAction(entityID: panel, action: "disarm", isCurrent: { true }, read: {
            defer { reads += 1 }
            let json = #"{"entity_id":"\#(panel)","state":"\#(states[min(reads, states.count - 1)])"}"#
            return HaStateReading(entityID: panel, json: json, checkedAt: Date(timeIntervalSince1970: TimeInterval(reads)))
        }, send: { _ in sends += 1; throw HaError(HaClientText.notSent, code: 401) }, wait: {}, lateArm: LateArm(mayLand: { mayLand }))
        return (result, sends)
    }

    @Test("A Disarm answered 401: an old \"disarmed\" doesn't confirm it while the Arm may still land", arguments: [
        (["disarmed"], true, AlarmActionResult.refusedUnconfirmed),
        (["disarmed", "disarmed", "armed_night"], true, .refusedUnconfirmed),
        (["disarmed", "armed_night", "disarmed"], true, .confirmed),      // it armed, then went off
        (["armed_night", "disarmed"], true, .confirmed),                  // the first reading counts too
        (["disarmed"], false, .confirmed),                                // it can't arm any more
    ] as [([String], Bool, AlarmActionResult)])
    func disarm401(_ states: [String], _ mayLand: Bool, _ expected: AlarmActionResult) async throws {
        let (result, sends) = try await Self.disarm(states, mayLand: mayLand)
        #expect(result == expected && sends == 1)
    }

    @Test("Each Goodnight step answered 401 is sent once, and a reading settles it", arguments: [
        ("cover/close_cover", House.garage, "closed"), ("lock/lock", House.door, "locked"),
        ("light/turn_off", "light.test_lamp", "off"), ("alarm_control_panel/alarm_arm_night", House.panel, "armed_night"),
    ])
    func goodnight401(_ service: String, _ id: String, _ done: String) async {
        for worked in [true, false] {
            let house = House(House.usual.filter { $0.id != "light.test_spot" })
            let path = "/api/services/" + service
            house.signedIn = true
            house.status[path] = 401
            if worked { house.onItsWay = { if $0 == path { house.set(id, done) } } }
            let result = await house.run()
            #expect(house.paths.filter { $0 == path }.count == 1, "\(service)")
            #expect(result.completed == worked, "\(service) \(result.summary)")
        }
    }
}
