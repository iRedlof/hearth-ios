import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// A Disarm while Goodnight runs ends it (QA-986): nothing that hasn't left yet leaves any more, and Goodnight says what. Its real steps
/// run against the made-up home; the Disarm comes at the keypad or from the card, right after one of Goodnight's own requests.
@Suite("A Disarm stops Goodnight (QA-986)")
struct GoodnightDisarmTests {
    private static let close = "cover/close_cover", light = "light/turn_off", lock = "lock/lock"
    private static let arm = "alarm_control_panel/alarm_arm_night", panel = "alarm_control_panel.test"
    private static let hour: TimeInterval = 60 * 60
    /// Everything Goodnight sends here, in its order.
    private static let all = [close, close, light, light, lock, arm]
    private static let config = HaConfig(baseUrl: "https://home.invalid", token: "inert", entityId: panel, lockId: "lock.test_door",
                                         doorIdsJson: #"["cover.one","cover.two"]"#, garageId: "cover.one")

    private func house(_ state: String, panelFails: Int = 0, since: TimeInterval = 48 * Self.hour, clockAhead: TimeInterval = 0,
                       features: Int = 7) throws -> GoodnightTestHouse {
        let house = GoodnightTestHouse(panel: state, features: features, garages: ["cover.one": ["open"], "cover.two": ["open"]],
                                       lights: ["light.a", "light.b"], panelFails: panelFails,
                                       panelSince: since, clockAhead: clockAhead)
        try house.store.saveConfig(Self.config)
        return house
    }

    private func goodnight(_ house: GoodnightTestHouse, withStore: Bool = true,
                           beforeRequest: @escaping @Sendable () -> Void = {},
                           clockRead: @escaping @Sendable () -> Void = {}) async -> GoodnightResult {
        let moment = (Date(), ContinuousClock().now)        // stands still from this run's start on
        return await GoodnightRuntime.run(config: GoodnightConfig(enabled: true, armMode: .night), haConfig: Self.config, now: Date(),
                                   injectedRecord: { _ in }, client: house.client(Self.config, beforeRequest: beforeRequest),
                                   store: withStore ? house.store : nil, garageRead: GoodnightTestHouse.patientRead, wait: {},
                                   clock: { clockRead(); return moment })
    }

    /// The card's Disarm, as the key begins it.
    @Sendable private static func tapDisarm(_ store: HaStateStore, revision: String? = nil) {
        do {
            let now = try store.snapshot()
            _ = try store.beginAlarmOperation(expectedScope: now.scope, expectedRevision: revision ?? now.alarmRevision, entityID: panel, action: "disarm")
        } catch { Issue.record(error) }
    }

    // MARK: - Nobody disarms

    @Test("Without a Disarm everything goes out, in the same order as before")
    func undisturbed() async throws {
        let house = try self.house("disarmed"), result = await goodnight(house)
        #expect(house.services == Self.all)
        #expect(result.notDone.isEmpty && result.locked && result.armed && result.lightsOff)
    }

    @Test("Armed in another mode the whole time: nothing is armed, the rest is done")
    func alreadyArmed() async throws {
        let house = try self.house("armed_home"), result = await goodnight(house)
        #expect(house.services == [Self.close, Self.close, Self.light, Self.light, Self.lock])
        #expect(result.arm == .already("armed_home") && result.notDone.isEmpty)
    }

    // MARK: - Somebody disarms

    /// After which request, what has left by then, and what Goodnight says wasn't done.
    private static let moments: [(String, [String], [String])] = [
        ("cover/close_cover", ["cover/close_cover"], ["lock", "cover.two", "lights", "alarm"]),
        ("lock/lock", ["cover/close_cover", "cover/close_cover", "light/turn_off", "light/turn_off", "lock/lock"], ["alarm"]),
    ]

    @Test("At the keypad, from armed, arming, entry delay or siren: no step leaves after it", arguments: moments,
          ["armed_away", "arming", "pending", "triggered"])
    func atTheKeypad(moment: (String, [String], [String]), state: String) async throws {
        let house = try self.house(state)
        house.after(moment.0) { house.setPanel("disarmed") }
        let result = await goodnight(house)
        #expect(house.services == moment.1)
        #expect(named(result) == moment.2)
        #expect(!result.armed)
    }

    @Test("From the card: no step leaves after it", arguments: moments)
    func fromTheCard(moment: (String, [String], [String])) async throws {
        let house = try self.house("armed_away"), store = house.store
        house.after(moment.0) { Self.tapDisarm(store) }       // it hasn't reached the home yet
        let result = await goodnight(house)
        #expect(house.services == moment.1)
        #expect(named(result) == moment.2)
    }

    @Test("From the card between two lights: the second one stays on")
    func betweenTwoLights() async throws {
        let house = try self.house("armed_away"), store = house.store
        house.after(Self.light) { Self.tapDisarm(store) }
        let result = await goodnight(house)
        #expect(house.services == [Self.close, Self.close, Self.light])
        #expect(named(result) == ["lock", "lights", "alarm"])
    }

    /// The requests: 1 the panel, 2 the lights' list, 3 and 4 the first garage, 5 a look, 6 and 7 the second garage, 8 a look,
    /// 9 and 10 the lights, 11 a look, 12 to 14 the lock, 15 a look, 16 the Arm's reading, 17 the Arm.
    @Test("From the card at the last moment, with the command already at the door: it doesn't leave", arguments: [
        (4, 0, ["lock", "cover.one", "cover.two", "lights", "alarm"]), (7, 1, ["lock", "cover.two", "lights", "alarm"]),
        (9, 2, ["lock", "lights", "alarm"]), (10, 3, ["lock", "lights", "alarm"]), (13, 4, ["lock", "alarm"]), (17, 5, ["alarm"]),
    ])
    func atTheLastMoment(request: Int, left: Int, notDone: [String]) async throws {
        let house = try self.house("disarmed"), store = house.store, requests = Counter()
        let result = await goodnight(house) { if requests.next() == request { Self.tapDisarm(store) } }
        #expect(house.services == Array(Self.all.prefix(left)))
        #expect(named(result) == notDone)
    }

    /// The panel's readings: 1 at the start, 2 between the garages, 3 before the lights, 4 before the lock, 5 before the Arm, 6 the Arm's own.
    @Test("At the keypad right after one of Goodnight's readings: the next one sees it", arguments: [
        (1, 1, ["lock", "cover.two", "lights", "alarm"]), (2, 2, ["lock", "lights", "alarm"]), (3, 4, ["lock", "alarm"]),
        (4, 5, ["alarm"]), (5, 5, ["alarm"]),
    ])
    func afterEachReading(reading: Int, left: Int, notDone: [String]) async throws {
        let house = try self.house("armed_away")
        house.after("panel \(reading)") { house.setPanel("disarmed") }
        let result = await goodnight(house)
        #expect(house.services == Array(Self.all.prefix(left)))
        #expect(named(result) == notDone)
    }

    @Test("After the Arm has left it is as before: nothing was left undone")
    func afterTheArm() async throws {
        let house = try self.house("disarmed")
        house.after(Self.arm) { house.setPanel("disarmed") }
        let result = await goodnight(house)
        #expect(house.services.last == Self.arm && result.notDone.isEmpty)
    }

    // MARK: - Nobody can say

    @Test("The panel can't be read at all: everything but the Arm, and the Arm step has failed as before")
    func neverRead() async throws {
        let house = try self.house("disarmed", panelFails: 99), result = await goodnight(house)
        #expect(house.services == Array(Self.all.dropLast()))
        #expect(result.arm == .notSent && result.notDone.isEmpty && result.locked)
    }

    /// Asked only once, the change of a minute ago would be a doubt, and the log doesn't answer.
    @Test("One failed reading at the start is asked once more")
    func readTheSecondTime() async throws {
        let house = try self.house("disarmed", panelFails: 1, since: 60)
        house.stopLog(answers: false)
        let result = await goodnight(house)
        #expect(house.services == Self.all && result.armed)
    }

    // MARK: - Off both times, but changed in between

    @Test("The panel was only gone for a moment, or the home started again: everything goes out, also the Arm",
          arguments: [["unavailable", "disarmed"], ["unknown", "disarmed"], ["disarmed"]], [close, lock])
    func goneForAMoment(states: [String], request: String) async throws {
        let house = try self.house("disarmed")
        house.after(request) { states.forEach { house.setPanel($0) } }
        let result = await goodnight(house)
        #expect(house.services == Self.all)
        #expect(result.armed && result.notDone.isEmpty)
    }

    @Test("Armed and disarmed again between two looks: the log says so, and no step leaves after it",
          arguments: ["armed_home", "arming", "triggered"], moments)
    func armedInBetween(state: String, moment: (String, [String], [String])) async throws {
        let house = try self.house("disarmed")
        house.after(moment.0) { house.setPanel(state, "disarmed") }
        let result = await goodnight(house)
        #expect(house.services == moment.1)
        #expect(named(result) == moment.2)
    }

    @Test("The log doesn't answer, or hasn't got the last change yet: everything but the Arm", arguments: [true, false])
    func noClearLog(answers: Bool) async throws {
        let house = try self.house("disarmed")
        house.after(Self.close) { house.stopLog(answers: answers); house.setPanel("unavailable", "disarmed") }
        let result = await goodnight(house)
        #expect(house.services == [Self.close, Self.close, Self.light, Self.light, Self.lock])
        #expect(result.arm == .unsure && result.notDone.isEmpty)
    }

    @Test("What a log says", arguments: [
        ([("armed_home", 1.0), ("disarmed", 2.0)], 2), ([("unavailable", 1), ("disarmed", 2)], 2), ([("disarmed", 2)], 1),
        // Without the last change it says nothing.
        ([], nil), ([("armed_home", 1)], nil), ([("disarmed", 1)], nil),
        // Before the time that counts, and after the last reading.
        ([("armed_home", -1), ("disarmed", 2)], 1), ([("disarmed", 2), ("armed_home", 3)], 1),
    ] as [([(String, Double)], Int?)])
    func log(rows: [(String, Double)], counted: Int?) {
        let start = Date(timeIntervalSince1970: 1_800_000_000), format = ISO8601DateFormatter()
        let body = "[" + rows.map { #"{"when":"\#(format.string(from: start.addingTimeInterval($0.1)))","state":"\#($0.0)"}"# }.joined(separator: ",") + "]"
        #expect(GoodnightDisarmWatch.changes(inLog: body, after: start, until: start.addingTimeInterval(2))?.count == counted)
        #expect(GoodnightDisarmWatch.changes(inLog: "no log", after: start, until: start) == nil)
    }

    // MARK: - Not readable when Goodnight began

    @Test("Off for long: nobody has disarmed since, so everything goes out without asking the log", arguments: [6 * 60.0, 2 * hour, 48 * hour])
    func readLate(since: TimeInterval) async throws {
        let house = try self.house("disarmed", panelFails: 2, since: since)
        house.stopLog(answers: false)
        let result = await goodnight(house)
        #expect(house.services == Self.all && result.armed && result.notDone.isEmpty)
    }

    @Test("Off for long, and gone for a moment: the log says so, and everything goes out")
    func readLateAndGone() async throws {
        let house = try self.house("disarmed", since: 2 * Self.hour)
        house.setPanel("unavailable")
        house.after("panel 1") { house.setPanel("disarmed") }
        let result = await goodnight(house)
        #expect(house.services == Self.all && result.armed && result.notDone.isEmpty)
    }

    @Test("It has no Night, which only a later reading shows: armed as Home, as the setting says")
    func readLateWithoutNight() async throws {
        let house = try self.house("disarmed", since: 2 * Self.hour, features: 3)
        house.setPanel("unavailable")
        house.after("panel 1") { house.setPanel("disarmed") }
        _ = await goodnight(house)
        #expect(house.services == Self.all.dropLast() + ["alarm_control_panel/alarm_arm_home"])
    }

    @Test("Disarmed twice in the log with nothing between: it may lack an arming, so no Arm")
    func readLateWithALineMissing() async throws {
        let house = try self.house("disarmed", panelFails: 2, since: 2 * Self.hour)
        house.after("panel 2") { house.setPanel("disarmed") }
        let result = await goodnight(house)
        #expect(house.services == Array(Self.all.dropLast()) && result.arm == .unsure)
    }

    @Test("Armed when it couldn't be read, and disarmed then, with the home's clock right, behind or ahead: no Arm",
          arguments: [0.0, -240, 240], [2 * hour, 48 * hour])
    func disarmedUnread(clockAhead: TimeInterval, since: TimeInterval) async throws {
        let house = try self.house("armed_away", panelFails: 2, since: since, clockAhead: clockAhead)
        house.after("panel 2") { house.setPanel("disarmed") }
        let result = await goodnight(house)
        #expect(house.services == Array(Self.all.dropLast()))
        #expect(result.arm == .unsure && result.notDone.isEmpty)
    }

    @Test("Off for long, then armed and disarmed when it couldn't be read: no Arm")
    func armedUnread() async throws {
        let house = try self.house("disarmed", panelFails: 2, since: 2 * Self.hour)
        house.after("panel 2") { house.setPanel("armed_home", "disarmed") }
        let result = await goodnight(house)
        #expect(house.services == Array(Self.all.dropLast()) && result.arm == .unsure)
    }

    @Test("Gone for a moment, and the log doesn't answer, lacks the last change, or doesn't reach back to before: no Arm",
          arguments: [(true, false, 2 * hour), (true, true, 2 * hour), (false, true, 48 * hour)])
    func readLateNoClearLog(stopped: Bool, answers: Bool, since: TimeInterval) async throws {
        let house = try self.house("disarmed", panelFails: 2, since: since)
        house.after("panel 2") {
            if stopped { house.stopLog(answers: answers) }
            house.setPanel("unavailable", "disarmed")
        }
        let result = await goodnight(house)
        #expect(house.services == Array(Self.all.dropLast()) && result.arm == .unsure)
    }

    @Test("First read as on, then off: a Disarm, and no step leaves after it")
    func readLateAsOn() async throws {
        let house = try self.house("armed_away", panelFails: 2)
        house.after("panel 3") { house.setPanel("disarmed") }       // between the garages
        let result = await goodnight(house)
        #expect(house.services == [Self.close, Self.close])
        #expect(named(result) == ["lock", "lights", "alarm"])
    }

    // MARK: - Right before the Arm leaves

    /// The Arm asks twice, as its notice is written in between. Goodnight looks at its clock all along: the Disarm comes at each look.
    @Test("From the card at any moment until the Arm leaves: it doesn't")
    func whileTheArmIsLet() async throws {
        func run(tapAt look: Int?) async throws -> (looks: Int, services: [String]) {
            let house = try self.house("disarmed"), store = house.store, requests = Counter(), looks = Counter(), left = Counter()
            house.after(Self.arm) { left.set(looks.now) }
            _ = await goodnight(house, beforeRequest: { _ = requests.next() }, clockRead: {
                if requests.now == 17, looks.next() == look { Self.tapDisarm(store) }
            })
            return (left.now, house.services)
        }
        let all = try await run(tapAt: nil)
        #expect(all.services == Self.all && all.looks > 3)
        // The last look comes when it is let go.
        for look in 1..<max(2, all.looks) {
            #expect(try await run(tapAt: look).services == Array(Self.all.dropLast()), "look \(look) of \(all.looks)")
        }
    }

    @Test("No store, no Arm")
    func noStore() async throws {
        let house = try self.house("disarmed"), result = await goodnight(house, withStore: false)
        #expect(!house.services.contains(Self.arm) && result.arm == .unsure)
    }

    @Test("The watch keeps when it last read the alarm off, whoever switched it off")
    func offSeen() {
        let start = Date(timeIntervalSince1970: 1_800_000_000), watch = GoodnightDisarmWatch(entityID: Self.panel, store: nil, started: start)
        func reading(_ state: String, _ seconds: TimeInterval) -> HaStateReading {
            HaStateReading(entityID: Self.panel, json: #"{"entity_id":"\#(Self.panel)","state":"\#(state)","attributes":{}}"#, checkedAt: start.addingTimeInterval(seconds))
        }
        watch.began(reading("armed_home", 0))
        #expect(watch.offSeenAt == nil)
        for (state, seconds) in [("disarmed", 10.0), ("disarmed", 20), ("unavailable", 30), ("armed_home", 40)] { watch.saw(reading(state, seconds)) }
        #expect(watch.offSeenAt == start.addingTimeInterval(20))
    }

    // MARK: - The mark

    @Test("Only a Disarm that began leaves a mark: no refused one, no Arm, no Lock")
    func theMark() throws {
        let old = try self.house("armed_away"), before = try old.store.disarmMark()
        Self.tapDisarm(old.store, revision: "an old card")
        #expect(try old.store.disarmMark() == before)
        for (entity, action, marks) in [(Self.panel, "disarm", true), (Self.panel, "armHome", false), ("lock.test_door", "lock", false)] {
            let house = try self.house("disarmed"), now = try house.store.snapshot(), before = try house.store.disarmMark()
            let begun = try house.store.beginAlarmOperation(expectedScope: now.scope, expectedRevision: now.alarmRevision, entityID: entity, action: action)
            #expect(begun?.alarmOperation?.action == action)
            #expect(try (house.store.disarmMark() != before) == marks, "\(action)")
        }
    }

    // MARK: - What it says

    @Test(arguments: [
        (false, false, GoodnightArm.stopped, "Goodnight stopped: the alarm was disarmed. Not done: alarm. To run it again, start Goodnight."),
        (true, true, .stopped, "Goodnight stopped: the alarm was disarmed. Not done: lock, lights, alarm. To run it again, start Goodnight."),
        (false, false, .unsure, "Couldn't tell whether somebody disarmed, so the alarm wasn't armed."),
    ])
    func words(lights: Bool, lock: Bool, arm: GoodnightArm, said: String) {
        let result = GoodnightResult(garages: [], lightsOff: !lights, locked: !lock, arm: arm, lightsStopped: lights, lockStopped: lock)
        #expect(result.closing == said)
    }

    @Test("One garage is called garage, two by their names")
    func garageWords() {
        func garage(_ name: String) -> GoodnightGarage { GoodnightGarage(id: name, name: name, isGarage: true, end: .stopped, looks: .none) }
        func said(_ names: [String]) -> String {
            GoodnightResult(garages: names.map(garage), lightsOff: false, locked: false, arm: .stopped, lightsStopped: true, lockStopped: true).closing
        }
        #expect(said(["Left"]) == "Goodnight stopped: the alarm was disarmed. Not done: lock, garage, lights, alarm. To run it again, start Goodnight.")
        #expect(said(["Left", "Right"]) == "Goodnight stopped: the alarm was disarmed. Not done: lock, Left, Right, lights, alarm. To run it again, start Goodnight.")
    }

    @Test("What else has to be looked at stands between what wasn't done and how to go on")
    func wordsWithMore() {
        let open = GoodnightGarage(id: "cover.one", name: "One", isGarage: true, end: .notSent, looks: .none)
        let result = GoodnightResult(garages: [open], lightsOff: false, locked: false, arm: .stopped, lockStopped: true)
        #expect(result.closing == "Goodnight stopped: the alarm was disarmed. Not done: lock, alarm. Goodnight completed with errors: lights. "
            + "The garage didn't get the Close. Look at it. To run it again, start Goodnight.")
    }

    // MARK: - Goodnight's page

    @Test("The page says it for a day; a run that iOS stopped only once it can't be running any more")
    func page() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func said(_ run: GoodnightLastRun, after seconds: TimeInterval) -> [String]? {
            run.note(now: start.addingTimeInterval(seconds)) { _ in "10:04 PM" }.map { [$0.title, $0.detail] }
        }
        let unarmed = GoodnightLastRun(startedAt: start, unarmed: "Words."), open = ["Couldn't confirm the alarm armed", "10:04 PM · Check the alarm."]
        #expect(said(unarmed, after: 1) == ["Goodnight didn't arm", "10:04 PM · Words."])
        #expect(said(unarmed, after: 86_399) != nil && said(unarmed, after: 86_400) == nil && said(unarmed, after: -1) == nil)
        #expect(said(GoodnightLastRun(startedAt: start), after: 149) == nil)
        #expect(said(GoodnightLastRun(startedAt: start), after: 150) == open)
        #expect(said(GoodnightLastRun(startedAt: start, unconfirmed: true), after: 1) == open)
    }

    @Test("Only an Arm that surely didn't go through is called \"didn't arm\"", arguments: [
        (GoodnightArm.noAlarm, nil), (.armed, nil), (.arming, nil), (.already("armed_home"), nil),
        (.unknown, "Couldn't confirm the alarm armed"),
        (.refused, "Goodnight didn't arm"), (.notSent, "Goodnight didn't arm"), (.stopped, "Goodnight didn't arm"), (.unsure, "Goodnight didn't arm"),
    ] as [(GoodnightArm, String?)])
    func pageTitle(arm: GoodnightArm, title: String?) {
        let start = Date(timeIntervalSince1970: 1_800_000_000), result = GoodnightResult(garages: [], lightsOff: true, locked: true, arm: arm)
        let note = result.lastRun(startedAt: start)?.note(now: start.addingTimeInterval(30)) { _ in "10:04 PM" }
        #expect(note?.title == title)
        #expect(title == nil || arm == .unknown || note?.detail == "10:04 PM · " + result.closing)
    }

    @Test func lastRunIsKept() throws {
        let name = "goodnight-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        #expect(GoodnightStore.lastRun(defaults: defaults) == nil)
        for run in [GoodnightLastRun(startedAt: start), GoodnightLastRun(startedAt: start, unarmed: "Words."), GoodnightLastRun(startedAt: start, unconfirmed: true)] {
            GoodnightStore.saveLastRun(run, defaults: defaults)
            #expect(GoodnightStore.lastRun(defaults: defaults) == run)
        }
        GoodnightStore.saveLastRun(nil, defaults: defaults)
        #expect(GoodnightStore.lastRun(defaults: defaults) == nil)
    }

    @Test("The alarm read armed, in any mode, ends the page's note only in the first 30 minutes after the start", arguments: [
        ("armed_night", 1, true), ("armed_home", 1_799, true), ("armed_away", 1_800, false), ("armed_night", 28_800, false), ("armed_night", -1, false),
        ("disarmed", 60, false), ("arming", 60, false)] as [(String, TimeInterval, Bool)])
    func armedEndsTheNote(state: String, after seconds: TimeInterval, clears: Bool) throws {
        let name = "goodnight-\(UUID().uuidString)", defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func reading(_ id: String) -> HaStateReading {
            HaStateReading(entityID: id, json: #"{"entity_id":"\#(id)","state":"\#(state)","attributes":{}}"#, checkedAt: start.addingTimeInterval(seconds))
        }
        for run in [GoodnightLastRun(startedAt: start), GoodnightLastRun(startedAt: start, unarmed: "Words."), GoodnightLastRun(startedAt: start, unconfirmed: true)] {
            GoodnightStore.saveLastRun(run, defaults: defaults)
            GoodnightStore.alarmRead(reading("alarm_control_panel.other"), entityID: Self.panel, defaults: defaults)
            #expect(GoodnightStore.lastRun(defaults: defaults) == run, "another alarm says nothing")
            GoodnightStore.alarmRead(reading(Self.panel), entityID: Self.panel, defaults: defaults)
            #expect(GoodnightStore.lastRun(defaults: defaults) == (clears ? nil : run))
        }
    }

    /// The reading place isn't in this package, so its text is looked at.
    @Test("Every reading of the alarm in the app and the widget goes there, but not one that failed")
    func readingsEndTheNote() throws {
        let text = try CpWidgetRefreshArrowTests.source("Shared/AlarmLiveSnapshot.swift")
        #expect(text.contains("result.errors[id] == nil, let reading = result.readings[id] {\n                await ArmNotices.keeper.settle(store)\n                GoodnightStore.alarmRead(reading, entityID: id)"))
        #expect(text.components(separatedBy: "ArmNotices.keeper.settle(store)").count == 3, "the other one follows the end of the card's own command")
    }

    /// `notDone` with the garages by id: what a door is called is tested apart.
    private func named(_ result: GoodnightResult) -> [String] {
        let doors = result.garages.filter { $0.end == .stopped }, first = result.lockStopped ? 1 : 0
        return Array(result.notDone.prefix(first)) + doors.map(\.id) + result.notDone.dropFirst(first + doors.count)
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var now: Int { lock.withLock { count } }
        func next() -> Int { lock.withLock { count += 1; return count } }
        func set(_ value: Int) { lock.withLock { count = value } }
    }
}
