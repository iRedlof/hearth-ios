import Foundation
import Testing
@testable import HearthKit

/// Goodnight arms in its own mode, also in one the alarm card has no key for (QA-216). These run
/// Goodnight's real lock and alarm steps, with no stand-in.
@Suite("Goodnight arms the alarm (QA-216)")
struct GoodnightArmTests {
    private static let night = "alarm_control_panel/alarm_arm_night", home = "alarm_control_panel/alarm_arm_home"

    private func goodnight(_ house: GoodnightTestHouse, _ mode: GoodnightArmMode) async -> GoodnightResult {
        let config = HaConfig(baseUrl: "https://home.invalid", token: "inert", entityId: "alarm_control_panel.test",
                              lockId: "lock.test_door", garageId: "")
        return await GoodnightRuntime.run(config: GoodnightConfig(enabled: true, armMode: mode), haConfig: config, now: Date(),
                                          injectedRecord: { _ in }, client: house.client(config), store: house.store, wait: {},
                                          clock: GoodnightTestHouse.stoppedClock)
    }

    /// Night when the panel has it, else Home, as the Arm mode setting says. A panel with neither, or
    /// one that doesn't say, gets nothing, and the step has failed.
    @Test(arguments: [(GoodnightArmMode.night, 7 as Int?, [night], true), (.night, 4, [night], true),
                      (.night, 3, [home], true), (.night, 2, [], false), (.night, nil, [], false),
                      (.home, 7, [home], true), (.home, 1, [home], true), (.home, 6, [], false), (.home, nil, [], false)])
    func theModeSentIsOneThePanelHas(mode: GoodnightArmMode, features: Int?, sent: [String], armed: Bool) async {
        let house = GoodnightTestHouse(features: features)
        let result = await goodnight(house, mode)
        #expect(house.services == ["lock/lock"] + sent)
        #expect(result.armed == armed)
        #expect(result.locked)
    }

    @Test func alreadyArmedForNightIsDone() async {
        let house = GoodnightTestHouse(door: "locked", panel: "armed_night")
        let result = await goodnight(house, .night)
        #expect(house.services.isEmpty)
        #expect(result.armed && result.locked)
    }

    /// Armed another way, on its way, or not telling: nothing is sent, and it isn't called done.
    @Test(arguments: ["armed_home", "armed_away", "armed_vacation", "armed_custom_bypass", "arming", "pending",
                      "disarming", "triggered", "unknown", "unavailable"])
    func onlyADisarmedPanelIsArmed(panel: String) async {
        let house = GoodnightTestHouse(door: "locked", panel: panel)
        let result = await goodnight(house, .night)
        #expect(house.services.isEmpty)
        #expect(!result.armed)
    }

    @Test func aRefusedArmIsNotDone() async {
        let house = GoodnightTestHouse(refused: [Self.night])
        #expect(!(await goodnight(house, .night)).armed)
        #expect(house.services == ["lock/lock", Self.night], "once, and no other mode instead")
    }

    // MARK: - What may be sent, and what the card offers

    private static func reading(_ state: String, features: Int?) -> HaStateReading {
        let attributes = features.map { #""supported_features":\#($0)"# } ?? ""
        return HaStateReading(entityID: "alarm_control_panel.test",
                              json: #"{"entity_id":"alarm_control_panel.test","state":"\#(state)","attributes":{\#(attributes)}}"#,
                              checkedAt: Date())
    }

    @Test(arguments: [("armHome", 1, "alarm_arm_home"), ("armAway", 2, "alarm_arm_away"), ("armNight", 4, "alarm_arm_night")])
    func eachModeNeedsItsOwnFeatureAndADisarmedPanel(action: String, bit: Int, service: String) {
        func sent(_ state: String, _ features: Int?) -> String? {
            alarmCommand(Self.reading(state, features: features), entityID: "alarm_control_panel.test", action: action)?.service
        }
        #expect(sent("disarmed", bit) == service)
        #expect(sent("disarmed", 7 - bit) == nil)
        #expect(sent("disarmed", nil) == nil)
        for state in ["armed_home", "armed_away", "armed_night", "arming", "pending", "triggered", "unavailable"] {
            #expect(sent(state, 7) == nil, "\(state)")
        }
    }

    /// The card's keys stay Home and Away.
    @Test func theCardOffersNoNightKey() {
        #expect(alarmAvailableActions(AlarmState.fromJson(Self.reading("disarmed", features: 7).json)) == [.armHome, .armAway])
    }
}
