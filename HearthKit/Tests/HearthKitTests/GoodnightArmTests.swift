import Foundation
import Testing
@testable import HearthKit

/// QA-216: the alarm card offers Home and Away, and that list also decided what may be sent, so
/// Goodnight's Night was rejected before any request and the alarm stayed off. These run Goodnight's
/// real lock and alarm steps, with no stand-in.
@Suite("Goodnight arms the alarm (QA-216)")
struct GoodnightArmTests {
    private static let night = "alarm_control_panel/alarm_arm_night", home = "alarm_control_panel/alarm_arm_home"

    private static let disarmed = "disarmed"

    /// The door and the panel only; `features` nil: the panel reports none.
    private static func house(door: String = "unlocked", panel: String = disarmed, features: Int? = 7) -> GoodnightHouse {
        GoodnightHouse([(id: GoodnightHouse.door, state: door, more: ""),
                        (id: GoodnightHouse.panel, state: panel, more: features.map { #","supported_features":\#($0)"# } ?? "")])
    }
    private func goodnight(_ house: GoodnightHouse, _ mode: GoodnightArmMode) async -> GoodnightResult {
        await house.run(GoodnightConfig(enabled: true, armMode: mode), ha: house.haConfig(garage: nil))
    }

    /// Night when the panel has it, else Home, as the Arm mode setting says. A panel with neither, or
    /// one that doesn't say, gets nothing, and the step has failed.
    @Test(arguments: [(GoodnightArmMode.night, 7 as Int?, [night], true), (.night, 4, [night], true),
                      (.night, 3, [home], true), (.night, 2, [], false), (.night, nil, [], false),
                      (.home, 7, [home], true), (.home, 1, [home], true), (.home, 6, [], false), (.home, nil, [], false)])
    func theModeSentIsOneThePanelHas(mode: GoodnightArmMode, features: Int?, sent: [String], armed: Bool) async {
        let house = Self.house(features: features)
        let result = await goodnight(house, mode)
        #expect(house.services() == ["lock/lock"] + sent)
        #expect(result.armed == armed)
        #expect(result.locked)
    }

    @Test func alreadyArmedForNightIsDone() async {
        let house = Self.house(door: "locked", panel: "armed_night")
        let result = await goodnight(house, .night)
        #expect(house.commands.isEmpty)
        #expect(result.armed && result.locked)
    }

    /// Armed another way, on its way, or not telling: nothing is sent, and it isn't called done.
    @Test(arguments: ["armed_home", "armed_away", "armed_vacation", "armed_custom_bypass", "arming", "pending",
                      "disarming", "triggered", "unknown", "unavailable"])
    func onlyADisarmedPanelIsArmed(panel: String) async {
        let house = Self.house(door: "locked", panel: panel)
        let result = await goodnight(house, .night)
        #expect(house.commands.isEmpty)
        #expect(!result.armed)
    }

    /// Only a reading that shows modes without Night steps down to Home. A panel missing from the start's
    /// answer, or unavailable or unknown then, may well have Night: it is asked for, never Home instead.
    @Test(arguments: [true, false], ["missing", "unavailable", "unknown", "no modes"])
    func aPanelThatCouldntBeReadAtTheStartIsNeverArmedHome(allStates: Bool, start: String) async {
        let house = Self.house()
        let features = start == "unavailable" ? #","supported_features":3"# : ""     // said while unavailable: not to be trusted
        switch start {
        case "missing": house.leave(GoodnightHouse.panel)
        case "no modes": house.replace(GoodnightHouse.panel, "disarmed", "")
        default: house.replace(GoodnightHouse.panel, start, features)
        }
        if !allStates { house.status = ["/api/states": 502] }
        let reads = allStates ? 1 : 2
        house.before = {
            guard $0 == reads else { return }
            house.status = [:]
            house.replace(GoodnightHouse.panel, "disarmed", #","supported_features":7"#)
        }
        #expect(await goodnight(house, .night).armed)
        #expect(house.services() == ["lock/lock", Self.night])
    }

    /// A panel that says it has no Night is armed Home, on either path.
    @Test(arguments: [true, false]) func aPanelWithoutNightIsArmedHome(allStates: Bool) async {
        let house = Self.house(features: 3)
        if !allStates { house.status = ["/api/states": 502] }
        #expect(await goodnight(house, .night).armed)
        #expect(house.services() == ["lock/lock", Self.home])
    }

    @Test func aRefusedArmIsNotDone() async {
        let house = Self.house()
        house.status = ["/api/services/\(Self.night)": 400]
        #expect(!(await goodnight(house, .night)).armed)
        #expect(house.services() == ["lock/lock", Self.night], "once, and no other mode instead")
    }

    /// The panel changed a moment before our Arm reached it, so it refused: how it reads after that decides,
    /// never the refusal, and never by a second Arm.
    @Test(arguments: [("armed_night", "Goodnight completed successfully."),
                      ("armed_home", "Goodnight completed successfully. The alarm was already armed Home, so it wasn't changed to Night."),
                      ("armed_away", "Goodnight completed successfully. The alarm was already armed Away, so it wasn't changed to Night."),
                      ("arming", "Goodnight didn't finish. The alarm was already arming."),
                      ("pending", "Goodnight didn't finish. The alarm was already arming."),
                      ("triggered", "Goodnight didn't finish. The alarm is going off, so Goodnight didn't change it."),
                      ("disarmed", "Goodnight didn't finish. Alarm wasn't armed."),
                      ("unavailable", "Goodnight didn't finish. Couldn't confirm the alarm armed."),
                      ("unread", "Goodnight didn't finish. Couldn't confirm the alarm armed.")])
    func aRefusedArmIsDecidedByTheReadingAfterIt(state: String, summary: String) async {
        let house = await Self.refusing { house in
            if state == "unread" { house.status["/api/states/\(GoodnightHouse.panel)"] = 502 } else { house.set(GoodnightHouse.panel, state) }
        }
        let result = await goodnight(house, .night)
        #expect(house.services() == ["lock/lock", Self.night])
        #expect(result.summary == summary)
        #expect((house.record != nil) == (state == "armed_night"))
        #expect((result.arm != nil) == (state == "arming"), "only one still arming is watched")
    }

    /// Home Assistant's own state can be a moment behind the panel's refusal.
    @Test func aRefusedArmIsReadMoreThanOnce() async {
        let house = await Self.refusing { _ in }
        let refuse = house.before!
        house.before = {
            await refuse($0)
            if house.commands.count == 2, house.paths.last == "/api/states/\(GoodnightHouse.panel)" { house.set(GoodnightHouse.panel, "armed_night") }
        }
        #expect(await goodnight(house, .night).completed)
        #expect(house.services() == ["lock/lock", Self.night])
    }

    /// Refuses the Arm, after `change` right before it leaves.
    private static func refusing(_ change: @escaping @Sendable (GoodnightHouse) -> Void) async -> GoodnightHouse {
        let usual = house()
        _ = await usual.run(GoodnightConfig(enabled: true), ha: usual.haConfig(garage: nil))
        let at = usual.paths.firstIndex(of: "/api/services/\(night)")!
        let house = house()
        house.status = ["/api/services/\(night)": 400]
        house.before = { [unowned house] in if $0 == at { change(house) } }
        return house
    }

    /// A kept group whose lamps can't be told, with the real lock and alarm steps (#322 with #330).
    @Test func aKeptGroupThatCantBeToldStopsOnlyTheLights() async {
        let house = GoodnightHouse([GoodnightHouse.light("test_lamp"), GoodnightHouse.light("test_spot")] + GoodnightHouse.secure)
        let config = GoodnightConfig(enabled: true, keepOnLights: ["light.test_group"])
        let result = await house.run(config, ha: house.haConfig(garage: nil))
        #expect(house.services() == ["lock/lock", Self.night])
        #expect(result.locked && result.armed)
        #expect(result.summary == "Goodnight didn't finish. Lights weren't turned off.")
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
