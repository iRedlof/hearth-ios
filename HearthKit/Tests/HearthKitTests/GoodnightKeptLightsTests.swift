import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// QA-204 and #322's follow-ups: what Goodnight says about lights it kept or couldn't tell about.
@Suite("Goodnight says what it can't tell about the lights (QA-204)")
struct GoodnightKeptLightsTests {
    typealias House = GoodnightHouse
    private static let restored = #","restored":true"#

    private static func keeping(_ ids: [String], single: Bool = true) -> GoodnightConfig {
        GoodnightConfig(enabled: true).keepingOn(ids, single: single ? true : nil)
    }
    private static func run(_ house: House, _ config: GoodnightConfig = keeping([])) async -> GoodnightResult {
        await house.run(config, ha: house.haConfig(garage: nil))
    }
    private static func named(_ name: String) -> String { #","friendly_name":"\#(name)""# }

    // MARK: - A kept light that went off too

    /// A group nothing marks as one takes its kept lamp along: that is said, by the lamp's own name.
    @Test func aKeptLightThatWentOffTooIsNamed() async {
        let house = House([House.light("test_lamp", "on", Self.named("Reading lamp")), House.light("test_fan", "on", Self.named("Test fan")),
                           House.light("test_zigbee")] + House.secure)
        house.along = ["light.test_zigbee": ["light.test_lamp", "light.test_fan"]]
        let result = await Self.run(house, Self.keeping(["light.test_lamp", "light.test_fan"]))
        #expect(house.commands[0].ids == ["light.test_zigbee"])
        #expect(result.summary == "Goodnight completed successfully. Reading lamp, Test fan went off too.")
        #expect(result.keptWentOff == ["Reading lamp", "Test fan"])
    }

    /// Only a light that was on, and that a reading shows off: not one already off, gone or unavailable.
    @Test(arguments: [("off", "off"), ("on", "on"), ("on", "unavailable")])
    func nothingElseIsClaimed(before: String, after: String) async {
        let house = House([House.light("test_lamp", before), House.light("test_zigbee")] + House.secure)
        if after != "on" { house.along = ["light.test_zigbee": ["light.test_lamp"]]; house.alongState = after }
        #expect(await Self.run(house, Self.keeping(["light.test_lamp"])).summary == "Goodnight completed successfully.")
    }

    // MARK: - Lights Hearth can't tell about

    /// The live ones are switched, and the rest are counted: never "all done", never "failed".
    @Test func restoredLightsAreCountedAndTheLiveOnesGoOff() async {
        for (count, words) in [(1, "Couldn't tell for 1 light."), (2, "Couldn't tell for 2 lights.")] {
            let house = House([House.light("test_lamp")] + (1...count).map { House.light("test_old_\($0)", "unavailable", Self.restored) } + House.secure)
            let result = await Self.run(house)
            #expect(house.commands[0].ids == ["light.test_lamp"])
            #expect(result.summary == words)
            #expect(!result.lightsOff)
            #expect(house.record?.entityIDs == ["light.test_lamp", House.door, House.panel], "what it sent is still learned")
        }
    }

    @Test func aHomesOnlyLeftoverLightIsNotAFailure() async {
        let house = House([House.light("test_old", "unavailable", Self.restored)] + House.secure)
        #expect(await Self.run(house).summary == "Couldn't tell for 1 light.")
        #expect(house.services() == ["lock/lock", "alarm_control_panel/alarm_arm_night"])
        let loading = House([House.light("test_one", "unavailable", Self.restored), House.light("test_two", "unavailable", Self.restored)] + House.secure)
        #expect(await Self.run(loading).summary == "Goodnight didn't finish. Lights weren't turned off.")
    }

    @Test func itIsSaidBesideOtherFailuresAndTheArming() async {
        func house() -> House {
            House([House.light("test_lamp"), House.light("test_old", "unavailable", Self.restored)] + House.secure)
        }
        let failed = house(); failed.ignored = [House.door]
        #expect(await Self.run(failed).summary == "Goodnight didn't finish. Couldn't tell for 1 light. No answer from the lock.")
        let arming = house(); arming.exitDelay = 60
        #expect(await Self.run(arming).summary == "Couldn't tell for 1 light. Alarm is arming.")
    }

    /// Unseen runs: said once, not every night, until another light can't be told.
    @Test func aLeftoverLightAlertsOnce() async {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("goodnight-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = GoodnightRunStore(directory: folder)
        func night(_ old: [String], exitDelay: TimeInterval = 0) async -> String? {
            let house = House([House.light("test_lamp")] + old.map { House.light($0, "unavailable", Self.restored) } + House.secure)
            house.exitDelay = exitDelay
            house.before = { if $0 == 0 { house.pass(90) } }     // its answer comes too late to be seen
            let clock = house.clock(), last = Last()
            let alert = GoodnightAlert(show: { body, _ in last.set(body) }, remove: { last.set(nil) })
            _ = await alert.covering(clock, home: "home", store: store) { await house.run(ha: house.haConfig(garage: nil), clock: clock, ours: $0) }
            return last.value
        }
        #expect(await night(["test_old"]) == "Couldn't tell for 1 light.")
        #expect(await night(["test_old"]) == nil)
        #expect(await night(["test_old"], exitDelay: 60) == "Couldn't confirm the alarm armed · Check again")
        #expect(await night(["test_old", "test_new"]) == "Couldn't tell for 2 lights.")
        #expect(await night([]) == "Goodnight completed successfully.")
        #expect(await night(["test_old"]) == "Couldn't tell for 1 light.", "back again: a new outage")
    }
    private final class Last: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: String?
        var value: String? { lock.withLock { stored } }
        func set(_ new: String?) { lock.withLock { stored = new } }
    }

    // MARK: - The "Keep on" sheet

    /// A listed group has no row to untick, so only a choice that isn't available now says so.
    @Test func onlyAChoiceWithARowSaysToUntickIt() throws {
        let zone = #"[{"entity_id":"light.test_zone","state":"on","attributes":{"friendly_name":"Test zone","is_hue_group":true}}]"#
        let lights = try GoodnightLights(statesJson: zone)
        #expect(lights.unknownLines(Self.keeping(["light.test_zone", "light.test_gone"], single: false)) == [
            "Hearth can't tell which lights are in Test zone. Choose them here.",
            "Hearth can't tell which lights are in Test Gone. Choose them here. If it was removed, untick it."])
    }

    /// An unavailable group has lost its marks and looks like a single light. Saved then, it isn't marked
    /// as one: gone later, it can't be told, and no light is switched.
    @Test func aGroupSavedWhileUnavailableIsNotMarkedAsSingle() throws {
        func lights(_ state: String) throws -> GoodnightLights {
            try GoodnightLights(statesJson: #"[{"entity_id":"light.test_room","state":"\#(state)","attributes":{}},{"entity_id":"light.test_lamp","state":"on","attributes":{}}]"#)
        }
        let old = Self.keeping(["light.test_room"], single: false)
        let down = try lights("unavailable")
        let saved = down.saving(["light.test_room", "light.test_lamp"], over: old)
        #expect(saved.keepOnLights == ["light.test_room", "light.test_lamp"] && saved.keepOnAreSingle == nil)
        #expect(try GoodnightLights(statesJson: "[]").keptOn(saved).unknown == ["light.test_room", "light.test_lamp"])
        #expect(down.saving(["light.test_lamp"], over: old).keepOnAreSingle == true, "unticked: nothing left to doubt")
        #expect(try lights("on").saving(["light.test_room"], over: old).keepOnAreSingle == true)
    }
}
