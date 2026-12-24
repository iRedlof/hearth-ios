import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// QA-206, F-61b: iOS can pause Goodnight anywhere. Nothing it still had to do may go out late.
@Suite("Goodnight never sends a late step (QA-206)")
struct GoodnightLateStepsTests {
    typealias House = GoodnightHouse

    @Test func aSlowNormalRunFinishes() async {
        let house = House([House.cover(House.garage, "open")] + (1...60).map { House.light("test_\($0)") } + House.secure)
        house.latency = 1.5
        house.closing = 18
        let result = await house.run()
        #expect(result.completed)
        #expect(result.summary == "Goodnight completed successfully.")
        #expect(house.services() == ["cover/close_cover", "light/turn_off", "lock/lock", "alarm_control_panel/alarm_arm_night"])
        #expect(house.commands[1].ids.count == 60)
        #expect(house.elapsed < 40)
        #expect(house.record?.entityIDs == [House.garage] + (1...60).map { "light.test_\($0)" } + [House.door, House.panel])
        #expect(house.record?.timestamp == House.tap)
    }

    /// Paused right before each request in turn, and resumed after the run's limit.
    @Test func pausedAnywhereAndResumedMinutesLaterSendsNothingMore() async {
        let normal = House()
        _ = await normal.run()
        let last = normal.paths.lastIndex { $0.hasPrefix("/api/services/") }!
        #expect(normal.commands.count == 4)
        for at in 0..<normal.paths.count {
            let house = House()
            house.before = { if $0 == at { house.pass(301) } }
            let result = await house.run()
            #expect(house.commands.allSatisfy { $0.at < 300 }, "paused before request \(at)")
            #expect(house.commands.count == normal.paths[..<at].filter { $0.hasPrefix("/api/services/") }.count)
            if at <= last {
                #expect(!result.completed && house.record == nil)
                #expect(result.summary.hasPrefix("Goodnight didn't finish. "))
            }
        }
    }

    /// A shorter pause stops the step it fell in; the steps after it still read first and go.
    @Test(arguments: [16.0, 100]) func aShortPauseStopsOnlyItsOwnStep(pause: TimeInterval) async {
        let normal = House()
        _ = await normal.run()
        for (command, words) in [("/api/services/cover/close_cover", "Garage wasn't closed."),
                                 ("/api/services/light/turn_off", "Lights weren't turned off."),
                                 ("/api/services/lock/lock", "Door wasn't locked."),
                                 ("/api/services/alarm_control_panel/alarm_arm_night", "Alarm wasn't armed.")] {
            let send = normal.paths.firstIndex(of: command)!
            for at in [send - 1, send] {     // before its read, and between its read and its send
                let house = House()
                house.before = { if $0 == at { house.pass(pause) } }
                let result = await house.run()
                #expect(house.commands.count == 3, "\(command) \(at)")
                #expect(!house.paths.contains(command))
                #expect(result.summary == "Goodnight didn't finish. \(words)")
            }
        }
    }

    /// 6 s between the read and the send is over the 5 s limit, well inside the step's 15 s.
    @Test func aCommandLeavesWithinFiveSecondsOfItsRead() async {
        let house = House()
        house.before = { if $0 == 2 { house.pass(6) } }
        let result = await house.run()
        #expect(result.summary == "Goodnight didn't finish. Garage wasn't closed.")
        #expect(house.commands.allSatisfy { $0.readAge <= 5 })
    }

    /// Either clock is enough to stop it: the wall clock can be set back while the time passes, or jump.
    @Test(arguments: [(-3600.0, 400.0), (400, 1), (-3600, 1)])
    func eitherClockStopsTheRun(wall: TimeInterval, continuous: TimeInterval) async {
        for at in 0..<9 {
            let house = House()
            house.before = { if $0 == at { house.pass(wall: wall, continuous: continuous) } }
            _ = await house.run()
            #expect(house.commands.count == house.paths.prefix(at).filter { $0.hasPrefix("/api/services/") }.count)
        }
    }

    @Test func aRunStartsWithinTwoMinutesOrNotAtAll() async {
        let late = House()
        late.before = { if $0 == 0 { late.pass(121) } }
        let result = await late.run()
        #expect(late.commands.isEmpty && late.paths.count == 1, "it reads nothing more either")
        #expect(result.summary == "Goodnight didn't finish. Garage wasn't closed. Lights weren't turned off. Door wasn't locked. Alarm wasn't armed.")
        let slow = House()
        slow.closing = 3
        slow.before = { if $0 == 0 { slow.pass(115) } }
        #expect(await slow.run().completed)
    }

    /// Tapped in its last minute, started after its end.
    @Test func aRunStartsOnlyInsideItsHours() async {
        let house = House()
        house.pass(3_590)     // 22:59:50, and the hours end at 23:00
        house.before = { if $0 == 0 { house.pass(30) } }
        let result = await house.run(GoodnightConfig(enabled: true, startHour: 21, endHour: 23), clock: house.clock())
        #expect(house.commands.isEmpty && !result.completed)
    }

    // MARK: - The garage is read right before

    @Test(arguments: [("closed", "Goodnight completed successfully."),
                      ("opening", "Goodnight didn't finish. Garage wasn't closed."),
                      ("closing", "The garage was still closing. Check that it shut."),
                      ("unknown", "Goodnight didn't finish. Couldn't read the garage, so it wasn't closed."),
                      ("unavailable", "Goodnight didn't finish. Couldn't read the garage, so it wasn't closed.")])
    func onlyAnOpenGarageIsClosed(state: String, summary: String) async {
        let house = House([House.cover(House.garage, state)] + House.secure)
        #expect(await house.run().summary == summary)
        #expect(house.services() == ["lock/lock", "alarm_control_panel/alarm_arm_night"])
    }

    @Test func anUnreadableGarageIsNeverClosed() async {
        let house = House()
        house.status = ["/api/states/\(House.garage)": 502]
        #expect(await house.run().summary == "Goodnight didn't finish. Couldn't read the garage, so it wasn't closed.")
        #expect(!house.services().contains("cover/close_cover"))
    }

    @Test func severalGaragesAreNamed() async {
        let house = House([House.cover("cover.test_left", "open", name: "Test left"), House.cover("cover.test_right", "opening", name: "Test right"),
                           House.cover("cover.test_gate", "unknown", name: "Test gate"), House.cover("cover.test_slow", "open", name: "Test slow")] + House.secure)
        house.ignored = ["cover.test_slow"]
        let ha = house.haConfig(doors: ["cover.test_left", "cover.test_right", "cover.test_gate", "cover.test_slow"], garage: nil)
        #expect(await house.run(ha: ha).summary
            == "Goodnight didn't finish. Test right wasn't closed. Couldn't read Test gate, so it wasn't closed. Test slow was still open. Check that it shut.")
    }

    // MARK: - How the garage's Close ended (QA-302)

    /// The garage says closing for `closing` seconds, whatever the door does; the run reads for about 25.
    @Test(arguments: [(20.0, "Goodnight completed successfully."), (60, "The garage was still closing. Check that it shut.")])
    func aCloseIsDoneOnlyOnceItReadsClosed(closing: TimeInterval, summary: String) async {
        let house = House(); house.closing = closing
        let result = await house.run()
        #expect(result.summary == summary)
        #expect(result.completed == (closing == 20) && result.finished == result.completed)
        #expect((house.record != nil) == result.completed)
        #expect(house.services().filter { $0 == "cover/close_cover" }.count == 1)
    }

    /// Closing at first, then this at the end.
    @Test(arguments: [("open", "Goodnight didn't finish. The garage was still open. Check that it shut."), ("opening", "Goodnight didn't finish. The garage was still open. Check that it shut."),
                      ("unavailable", "Goodnight didn't finish. No answer from the garage."), ("unknown", "Goodnight didn't finish. No answer from the garage."),
                      ("closed", "Goodnight completed successfully.")])
    func theLastReadingSaysHowTheCloseEnded(ends: String, summary: String) async {
        let house = House(); house.closing = 60
        house.before = { _ in if house.elapsed > 10, house.services().contains("cover/close_cover") { house.set(House.garage, ends) } }
        #expect(await house.run().summary == summary)
        #expect(house.services().filter { $0 == "cover/close_cover" }.count == 1, "never a second Close")
    }

    /// Nothing can be read after the Close, or nobody knows whether it arrived: no answer.
    @Test func withoutAReadingOrAKnownDeliveryItIsNoAnswer() async {
        let unread = House([House.cover(House.garage, "open")]); unread.closing = 60
        unread.before = { _ in      // the lights are still read, once
            guard let close = unread.paths.firstIndex(of: "/api/services/cover/close_cover") else { return }
            if unread.paths[close...].contains("/api/states") { unread.status["/api/states"] = 502 }
        }
        #expect(await unread.run(ha: unread.haConfig(lock: "", panel: "")).summary == "Goodnight didn't finish. No answer from the garage. Couldn't read the doors.")
        let unknown = House()
        unknown.status = ["/api/services/cover/close_cover": 502]
        unknown.ignored = [House.garage]
        #expect(await unknown.run().summary == "Goodnight didn't finish. No answer from the garage.")
        #expect(unknown.services().filter { $0 == "cover/close_cover" }.count == 1)
    }

    /// It read like this once, then no reading worked any more, or the run was stopped: nobody knows how it ended.
    @Test(arguments: ["open", "closing"], ["502", "not a list", "another run", "cancelled"])
    func anOldReadingIsntHowItEnded(state: String, then: String) async {
        let house = House([House.cover(House.garage, "open")])
        if state == "closing" { house.closing = 60 } else { house.ignored = [House.garage] }
        final class Flag: @unchecked Sendable { var isSet = false }
        let waited = Flag()         // the run waits only once its first reading after the steps is there
        @Sendable func seen() -> Bool { waited.isSet }
        house.before = { _ in
            guard seen() else { return }
            if then == "502" { house.status["/api/states"] = 502 }
            if then == "not a list" { house.statesReply = "<html>" }
        }
        house.wakes = { waited.isSet = true; return then != "cancelled" }
        let result = await house.run(ha: house.haConfig(lock: "", panel: ""), ours: { then != "another run" || !seen() })
        #expect(seen() && result.summary == "Goodnight didn't finish. No answer from the garage.")
        #expect(house.services().filter { $0 == "cover/close_cover" }.count == 1)
    }

    /// Still open: "didn't close" only as long after the Close as the card waits. A slow door may be moving before.
    @Test(arguments: [(0.0, "The garage was still open. Check that it shut."), (40, "The garage was still open. Check that it shut."), (70, "Garage didn't close.")])
    func anOpenGarageDidntCloseOnlyAfterTheCardsTime(slow: TimeInterval, words: String) async {
        let house = House()
        house.ignored = [House.garage]
        house.onItsWay = { if $0 == "/api/services/light/turn_off" { house.pass(slow) } }
        let result = await house.run()
        #expect(result.summary == "Goodnight didn't finish. " + words)
        #expect(!result.finished && result.notice?.title == "Goodnight didn't finish" && house.record == nil)
    }

    /// The run's last reading is asked for `age` seconds after the first Close left, and takes `takes` to arrive.
    private static func lastReading(_ house: House, after age: TimeInterval, takes: TimeInterval = 0) {
        final class Noted: @unchecked Sendable { var (left, waits) = (0.0, 0) }
        let noted = Noted()
        house.before = { _ in if !house.services().contains("cover/close_cover") { noted.left = house.elapsed } }
        house.wakes = {
            noted.waits += 1
            if noted.waits == 2 { house.pass(noted.left + age - 2 - house.elapsed) }        // the third reading is the last one, 2 s from here
            return true
        }
        house.onItsWay = { if $0 == "/api/states", noted.waits == 2 { house.pass(takes) } }
    }

    /// When it was asked for counts: one that arrives later says no more about the door.
    @Test(arguments: [(59.0, 0.0, "The garage was still open. Check that it shut."), (59, 5, "The garage was still open. Check that it shut."),
                      (60.01, 0, "Garage didn't close.")])
    func theLastReadingCountsFromWhenItWasAsked(age: TimeInterval, takes: TimeInterval, words: String) async {
        let house = House([House.cover(House.garage, "open")])
        house.ignored = [House.garage]
        Self.lastReading(house, after: age, takes: takes)
        #expect(await house.run(ha: house.haConfig(lock: "", panel: "")).summary == "Goodnight didn't finish. " + words)
        #expect(house.services().filter { $0 == "cover/close_cover" }.count == 1)
    }

    /// Each garage by its own Close and its own reading, with its whole name.
    @Test func twoGaragesEachSayTheirOwn() async {
        let (left, right) = ("cover.test_left", "cover.test_right"), long = "Test garage with a very long name on the far side of the house"
        func run(_ set: (House) -> Void) async -> String {
            let house = House([House.cover(left, "open", name: "Test left"), House.cover(right, "open", name: long)])
            set(house)
            let summary = await house.run(ha: house.haConfig(doors: [left, right], garage: nil, lock: "", panel: "")).summary
            #expect(house.commands.filter { $0.service == "cover/close_cover" }.map(\.ids) == [[left], [right]])
            return summary
        }
        #expect(await run { $0.ignored = [right] } == "Goodnight didn't finish. \(long) was still open. Check that it shut.")
        #expect(await run { $0.ignored = [right]; $0.closing = 200; Self.lastReading($0, after: 70) }
            == "Goodnight didn't finish. Test left was still closing. Check that it shut. \(long) didn't close.")
        // The second Close left a moment later, so its time isn't over yet.
        #expect(await run { $0.ignored = [left, right]; Self.lastReading($0, after: 60.01) }
            == "Goodnight didn't finish. Test left didn't close. \(long) was still open. Check that it shut.")
    }

    /// With something else to say, each keeps its own sentence; only what failed says it didn't finish.
    @Test func aClosingGarageNeverHidesAFailureNorMakesOne() async {
        let door = House(); door.closing = 60; door.ignored = [House.door]
        #expect(await door.run().summary == "Goodnight didn't finish. The garage was still closing. Check that it shut. No answer from the lock.")
        let alarm = House(); alarm.closing = 60; alarm.exitDelay = 60
        let arming = await alarm.run()
        #expect(arming.summary == "The garage was still closing. Check that it shut. Alarm is arming.")
        #expect(arming.untold == "Test garage was still closing. Check that it shut.")
        let armed = House([House.cover(House.garage, "open"), (id: House.panel, state: "armed_away", more: #","supported_features":7"#)])
        armed.closing = 60
        #expect(await armed.run(ha: armed.haConfig(lock: "")).summary
            == "The garage was still closing. Check that it shut. The alarm was already armed Away, so it wasn't changed to Night.")
        let two = House([House.cover("cover.test_left", "open", name: "Test left"), House.cover("cover.test_right", "closed", name: "Test right")] + House.secure)
        two.closing = 60
        #expect(await two.run(ha: two.haConfig(doors: ["cover.test_left", "cover.test_right"], garage: nil)).summary
            == "Test left was still closing. Check that it shut.")
    }

    // MARK: - Sent, but not confirmed

    @Test func whatHomeAssistantNeverConfirmedIsNoAnswer() async {
        let house = House()
        house.ignored = [House.garage, House.door, House.panel]
        let result = await house.run()
        #expect(house.commands.count == 4)
        #expect(result.summary == "Goodnight didn't finish. The garage was still open. Check that it shut. No answer from the lock. Couldn't confirm the alarm armed.")
        #expect(house.record == nil)
    }

    /// A 5xx may have arrived: what the house then shows decides. A 4xx is a refusal.
    @Test func anUnknownDeliveryIsReadAgainAndARefusalIsNot() async {
        let commands = ["cover/close_cover", "light/turn_off", "lock/lock", "alarm_control_panel/alarm_arm_night"]
        let unknown = House()
        unknown.status = Dictionary(uniqueKeysWithValues: commands.map { ("/api/services/\($0)", 502) })
        #expect(await unknown.run().completed)
        #expect(unknown.services() == commands, "each once: never sent again")
        let refused = House()
        refused.status = Dictionary(uniqueKeysWithValues: commands.map { ("/api/services/\($0)", 400) })
        #expect(await refused.run().summary
            == "Goodnight didn't finish. Garage wasn't closed. Lights weren't turned off. Door wasn't locked. Alarm wasn't armed.")
        #expect(refused.services() == commands)
    }

    /// Nothing is sent to an alarm that isn't off, and the answer says how it was found. Only one that
    /// is already armed lets the run say it completed; none is recorded as a full Goodnight.
    @Test(arguments: [("armed_home", "Goodnight completed successfully. The alarm was already armed Home, so it wasn't changed to Night."),
                      ("armed_away", "Goodnight completed successfully. The alarm was already armed Away, so it wasn't changed to Night."),
                      ("armed_custom_bypass", "Goodnight completed successfully. The alarm was already armed, so it wasn't changed to Night."),
                      ("arming", "Goodnight didn't finish. The alarm was already arming."),
                      ("pending", "Goodnight didn't finish. The alarm was already arming."),
                      ("triggered", "Goodnight didn't finish. The alarm is going off, so Goodnight didn't change it."),
                      ("disarming", "Goodnight didn't finish. Alarm wasn't armed."),
                      ("unavailable", "Goodnight didn't finish. Alarm wasn't armed.")])
    func anAlarmThatIsNotOffIsLeftAlone(state: String, summary: String) async {
        let house = House([(id: House.panel, state: state, more: #","supported_features":7"#)])
        let result = await house.run(ha: house.haConfig(garage: nil, lock: ""))
        #expect(house.commands.isEmpty)
        #expect(result.summary == summary)
        #expect(!result.armed && house.record == nil)
    }

    @Test func anAlreadyArmedAlarmNeverHidesAnotherFailure() async {
        let house = House([(id: House.door, state: "jammed", more: ""), (id: House.panel, state: "armed_away", more: "")])
        house.ignored = [House.door]
        #expect(await house.run(GoodnightConfig(enabled: true, armMode: .home), ha: house.haConfig(garage: nil)).summary
            == "Goodnight didn't finish. No answer from the lock. The alarm was already armed Away, so it wasn't changed to Home.")
    }

    // MARK: - Lights

    @Test func lightsAreConfirmedToo() async {
        let some = House(); some.ignored = ["light.test_spot"]
        #expect(await some.run().summary == "Goodnight didn't finish. Some lights weren't turned off.")
        #expect(some.record == nil)
        let none = House(); none.ignored = ["light.test_spot", "light.test_lamp"]
        #expect(await none.run().summary == "Goodnight didn't finish. Lights weren't turned off.")
        let unseen = House()
        unseen.before = { _ in if unseen.services().contains("light/turn_off") { unseen.status["/api/states"] = 502 } }
        #expect(await unseen.run(ha: unseen.haConfig(garage: nil)).summary
            == "Goodnight didn't finish. Couldn't read the doors. No answer from the lights.")
    }

    /// "Keep on" saved while the run is going counts, up to the moment the request leaves.
    @Test func keepOnIsReadRightBeforeTheSend() async {
        let house = House()
        let old = GoodnightConfig(enabled: true)
        let new = old.keepingOn(["light.test_lamp"], single: true)
        #expect(await house.run(old, latest: { new }).completed)
        #expect(house.commands[1].ids == ["light.test_spot"])
        #expect(house.record?.entityIDs == [House.garage, "light.test_spot", House.door, House.panel])

        let late = House()
        let result = await late.run(old, latest: { late.elapsed > 50 ? new : old })
        #expect(result.completed)
        let changed = House()
        let send = late.paths.firstIndex(of: "/api/services/light/turn_off")!
        changed.before = { if $0 == send { changed.ignored = ["saved"] } }
        #expect(await changed.run(old, latest: { changed.ignored.isEmpty ? old : new }).summary
            == "Goodnight didn't finish. Lights weren't turned off.")
        #expect(!changed.services().contains("light/turn_off"))
    }

    /// The clocks are asked last: what is checked before them reads files, and that time counts too.
    @Test func timeSpentInTheOtherChecksCounts() async {
        let house = House()
        let result = await house.run(ours: { house.pass(6); return true })
        #expect(house.commands.isEmpty && !result.completed)
    }

    // MARK: - Lights that don't read off

    /// Only `off` is off. A light gone from the answer is no answer, one now unavailable can't be told.
    @Test func onlyOffCountsAsOff() async {
        for (state, summary) in [("unavailable", "Couldn't tell for 1 light."), ("unknown", "Couldn't tell for 1 light."),
                                 ("on", "Goodnight didn't finish. Some lights weren't turned off.")] {
            let house = House(); house.offAs = ["light.test_spot": state]
            let result = await house.run()
            #expect(result.summary == summary)
            #expect(!result.lightsOff && house.record == nil)
        }
        for (reply, doors) in [("[]", "Test Door"), ("<html>502</html>", "the doors"), (#"{"message":"no"}"#, "the doors"),
                               (#"[{"entity_id":"light.test_lamp","state":"off"}]"#, "Test Door")] {
            let house = House([House.light("test_lamp"), House.light("test_spot")] + House.secure)
            house.before = { _ in if house.services().contains("light/turn_off") { house.statesReply = reply } }
            #expect(await house.run(ha: house.haConfig(garage: nil)).summary
                == "Goodnight didn't finish. Couldn't read \(doors). No answer from the lights.")
        }
        let arming = House([House.light("test_lamp")] + House.secure)
        arming.offAs = ["light.test_lamp": "unavailable"]
        arming.exitDelay = 60
        #expect(await arming.run(ha: arming.haConfig(garage: nil)).summary == "Couldn't tell for 1 light. Alarm is arming.")
    }

    // MARK: - Which covers are garages

    /// A picked cover Home Assistant gives no type may be a garage. One that can't be read is a step not done, an
    /// open one is only named, and a closed one is as asked. One of another type is nobody's garage.
    @Test func aPickedCoverWithoutATypeIsNamed() async {
        let unread = "Goodnight didn't finish. Couldn't read Test Side, so it wasn't closed.", open = "Test Side is open. Goodnight doesn't close it."
        let closing = "Test Side was still closing. Check that it shut."
        for (state, more, words) in [("unavailable", "", unread), ("unknown", "", unread), ("open", "", open), ("opening", "", open), ("closed", "", nil),
                                     ("closing", "", closing), ("open", #","device_class":"blind""#, nil), ("unavailable", #","device_class":"blind""#, nil)] as [(String, String, String?)] {
            let house = House([(id: House.garage, state: "closed", more: #","device_class":"garage""#), (id: "cover.test_side", state: state, more: more)] + House.secure)
            let result = await house.run(ha: house.haConfig(doors: [House.garage, "cover.test_side"]))
            #expect(result.summary == words ?? "Goodnight completed successfully.", "\(state) \(more)")
            #expect((result.notice == nil) == (words != unread && words != closing), "an open one has no notification of its own")
            #expect((house.record == nil) == (words == unread || words == closing))
            #expect(!house.services().contains("cover/close_cover"))
        }
        // Beside a step that failed it is named too, and never in the notification.
        let house = House([(id: House.garage, state: "unavailable", more: ""), (id: "cover.test_side", state: "open", more: "")] + House.secure)
        let result = await house.run(ha: house.haConfig(doors: [House.garage, "cover.test_side"]))
        #expect(result.summary == "Goodnight didn't finish. Couldn't read the garage, so it wasn't closed. " + open)
        #expect(result.notice?.body.contains("Test Side") == false)
    }

    /// One without a type that is closing at its step: how it ends is read, and Goodnight sends it nothing.
    @Test(arguments: [("closed", "Goodnight completed successfully."), ("open", "Test Side is open. Goodnight doesn't close it.")])
    func aClosingCoverWithoutATypeIsReadToItsEnd(ends: String, summary: String) async {
        let house = House([House.cover(House.garage, "closed"), (id: "cover.test_side", state: "closing", more: "")] + House.secure)
        house.before = { _ in if house.isArmed { house.set("cover.test_side", ends) } }
        #expect(await house.run(ha: house.haConfig(doors: [House.garage, "cover.test_side"])).summary == summary)
        #expect(!house.services().contains("cover/close_cover"))
    }

    /// What the person tapped can't be read: nothing says it all ended as they asked.
    @Test func lostTapsAreNeverCompleted() async {
        struct Lost: Error {}
        let house = House([House.cover(House.garage, "closed")] + House.secure)
        house.set(House.panel, "armed_night")
        house.set(House.door, "locked")
        let result = await house.run(commanded: { _, _ in throw Lost() })
        #expect(result.summary == "Goodnight may not have finished. Check the doors and the alarm.")
        #expect(result.notice == .mayNotHaveFinished)
        #expect(!result.completed && !result.finished && house.record == nil)
        house.set(House.panel, "armed_away")
        let another = await house.run(commanded: { _, _ in throw Lost() })
        #expect(another.summary.hasPrefix("Goodnight may not have finished. Check the doors and the alarm."))
        #expect(!another.completed && !another.finished, "nor with the alarm on another way")
        let failed = await House().run(commanded: { _, _ in throw Lost() })
        #expect(failed.summary.hasPrefix("Goodnight didn't finish. "), "a step that wasn't done is said as always")
    }

    /// The garage picked in Hearth is closed whatever Home Assistant calls it. Any other cover it doesn't
    /// call a garage or gate is left alone, and isn't a failure.
    @Test func thePickedGarageCountsAndOtherCoversAreLeftAlone() async {
        for more in ["", #","device_class":"door""#] {
            let house = House([(id: House.garage, state: "open", more: more), (id: "cover.test_blind", state: "open", more: #","device_class":"blind""#)] + House.secure)
            #expect(await house.run(ha: house.haConfig(doors: ["cover.test_blind", House.garage])).completed)
            #expect(house.commands[0].ids == [House.garage])
            #expect(house.record?.entityIDs == [House.garage, House.door, House.panel])
        }
        // Nothing picked: the Doors selection's only cover is the Alarm card's garage, unless it says it is something else.
        for (more, closed) in [("", true), (#","device_class":"blind""#, false)] {
            let house = House([(id: "cover.test_only", state: "open", more: more)] + House.secure)
            let ha = HaConfig(baseUrl: "https://home.invalid", token: "inert", entityId: House.panel, lockId: House.door,
                              doorIdsJson: #"["cover.test_only"]"#, garageId: nil)
            #expect(await house.run(ha: ha).completed)
            #expect(house.services().contains("cover/close_cover") == closed)
        }
        let unread = House([(id: House.garage, state: "unavailable", more: "")] + House.secure)
        #expect(await unread.run().summary == "Goodnight didn't finish. Couldn't read the garage, so it wasn't closed.")
    }
}
