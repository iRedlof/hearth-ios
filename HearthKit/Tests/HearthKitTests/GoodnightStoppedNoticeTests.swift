import Foundation
import Testing
@testable import HearthCore
@testable import HearthKit

/// A Disarm that stops a running Goodnight is told once, with the doors somebody has to look at. The run's real steps meet the made-up home.
@Suite("Goodnight stopped: the notice names what Hearth didn't do")
struct GoodnightStoppedNoticeTests {
    private static let panel = "alarm_control_panel.test", stopped = "Goodnight stopped", notSent = "Arm wasn't sent"
    private static let config = HaConfig(baseUrl: "https://home.invalid", token: "inert", entityId: panel, lockId: "lock.test_door", lockName: "Front Door",
                                         doorIdsJson: #"["cover.one"]"#, garageId: "cover.one")

    // MARK: - The words

    private static func garage(_ name: String, _ end: GoodnightGarageEnd) -> GoodnightGarage {
        GoodnightGarage(id: "cover." + name, name: name, isGarage: true, end: end, looks: .none)
    }
    private static func doors(_ lock: String, _ garages: [GoodnightGarage], name: String = "Front Door", arm: GoodnightArm = .stopped) -> String? {
        GoodnightResult(garages: garages, lightsOff: true, locked: lock == "done", arm: arm, lockStopped: lock == "not done").stop(lockName: name)?.doors
    }

    @Test("One sentence for the front door and the garage", arguments: [
        ("not done", GoodnightGarageEnd.stopped, "Hearth didn't lock the front door or close the garage. Check both."),
        ("not done", .shut, "Hearth didn't lock the front door. Check it."),
        ("done", .stopped, "Hearth didn't close the garage. Check it."),
        ("unsure", .shut, "Couldn't confirm the front door locked. Check it."),
        ("done", .unconfirmed, "Couldn't confirm the garage closed. Check it."),
        ("unsure", .unconfirmed, "Couldn't confirm the front door locked and the garage closed. Check both."),
        ("not done", .unconfirmed, "Hearth didn't lock the front door and couldn't confirm the garage closed. Check both."),
        ("unsure", .unread, "Hearth didn't close the garage and couldn't confirm the front door locked. Check both."),
        ("done", .shut, nil),
    ] as [(String, GoodnightGarageEnd, String?)])
    func sentence(lock: String, garage: GoodnightGarageEnd, said: String?) {
        #expect(Self.doors(lock, [Self.garage("Cellar", garage)]) == said)
        #expect(Self.doors(lock, [Self.garage("Cellar", garage)], arm: .unsure) == said)
        #expect(GoodnightResult(garages: [], lightsOff: true, locked: false, arm: .refused).stop(lockName: "") == nil)
    }

    @Test("Every end of a garage is named, unless it is shut", arguments: [
        (GoodnightGarageEnd.unread, "didn't close"), (.notSent, "didn't close"), (.leftOpen, "didn't close"), (.stopped, "didn't close"),
        (.closing, "Couldn't confirm"), (.stillOpen, "Couldn't confirm"), (.unconfirmed, "Couldn't confirm")])
    func everyEnd(end: GoodnightGarageEnd, words: String) {
        #expect(Self.doors("done", [Self.garage("Cellar", end)])?.contains(words) == true)
    }

    @Test("The lock has its own name, unless that only says front door", arguments: [
        ("", "the front door"), ("  front DOOR ", "the front door"), ("Front Door Lock", "the front door"), ("Cellar Side Door", "Cellar Side Door")])
    func lockName(name: String, said: String) {
        #expect(Self.doors("not done", [], name: name) == "Hearth didn't lock \(said). Check it.")
    }

    @Test("Two garages are called by their names, more are the garage doors")
    func severalGarages() {
        #expect(Self.doors("done", [Self.garage("Cellar", .stopped), Self.garage("Shed", .stopped)]) == "Hearth didn't close Cellar or Shed. Check both.")
        #expect(Self.doors("done", [Self.garage("Cellar", .shut), Self.garage("Shed", .stopped)]) == "Hearth didn't close Shed. Check it.")
        #expect(Self.doors("done", [Self.garage("Cellar", .unconfirmed), Self.garage("Shed", .stopped)])
                == "Hearth didn't close Shed and couldn't confirm Cellar closed. Check both.")
        #expect(Self.doors("not done", ["Cellar", "Shed"].map { Self.garage($0, .stopped) })
                == "Hearth didn't lock the front door, or close Cellar or Shed. Check them.")
        #expect(Self.doors("not done", ["Cellar", "Shed", "Attic"].map { Self.garage($0, .stopped) })
                == "Hearth didn't lock the front door or close the garage doors. Check them.")
    }

    // MARK: - A real run

    @Test("Once, with Safety alerts off too, and the planned notice goes", arguments: [
        ("card, before the Close", "Hearth didn't lock the front door or close the garage. Check both."),
        ("keypad, after the Close", "Hearth didn't lock the front door and couldn't confirm the garage closed. Check both."),
        ("keypad, after the lights", "Hearth didn't lock the front door. Check it."),
        ("card, after the Lock", "Disarm was used, so Hearth didn't arm the alarm."),
        ("card, after a Lock without an answer", "Couldn't confirm the front door locked. Check it."),
    ])
    func told(moment: String, said: String) async throws { try await tells(moment, panel: "armed_away", said) }

    @Test("While the alarm goes off or its entry delay runs, only the doors are told at once; without one the planned notice stays", arguments: [
        ("card, before the Close", "Hearth didn't lock the front door or close the garage. Check both."),
        ("card, after the Lock", nil),
    ] as [(String, String?)], ["triggered", "pending"])
    func goingOff(moment: (String, String?), panel: String) async throws { try await tells(moment.0, panel: panel, moment.1, keepsPlanned: moment.1 == nil) }

    @Test("Going off when it was disarmed, and read as off after that: it is told at once", arguments: ["triggered", "pending"])
    func readsOffAgain(panel: String) async throws {
        try await tells("keypad, after the Lock", panel: panel, "Disarm was used, so Hearth didn't arm the alarm.")
    }

    /// The Disarm comes at `moment`; `said`: the one notice then, or none.
    private func tells(_ moment: String, panel: String, _ said: String?, keepsPlanned: Bool = false) async throws {
        let garage = moment.hasSuffix("Close") ? "open" : "closed"
        let house = GoodnightTestHouse(panel: panel, lost: moment.hasSuffix("answer") ? ["lock/lock"] : [], garages: ["cover.one": [garage]], lights: ["light.a"])
        try house.store.saveConfig(Self.config)
        let store = house.store, phone = StoppedPhone(), close = Requests()
        switch moment {
        case "keypad, after the Close": house.after("cover/close_cover") { house.setPanel("disarmed") }
        case "keypad, after the lights": house.after("light/turn_off") { house.setPanel("disarmed") }
        case "keypad, after the Lock": house.after("lock/lock") { house.setPanel("disarmed") }
        case "card, before the Close": break
        default: house.after("lock/lock") { Self.tapDisarm(store) }
        }
        let client = house.client(Self.config) {
            // 1 the panel, 2 the lights' list, 3 the garage, 4 its Close.
            if moment == "card, before the Close", close.next() == 4 { Self.tapDisarm(store) }
        }
        let now = (Date(), ContinuousClock().now)
        let result = await GoodnightRuntime.run(config: GoodnightConfig(enabled: true, armMode: .night), haConfig: Self.config, now: now.0,
                                                injectedRecord: { _ in }, client: client, notices: (keeper: phone.keeper, store: store), store: store,
                                                garageRead: GoodnightTestHouse.patientRead, wait: {}, clock: { now })
        #expect(result.arm == .stopped)
        #expect(phone.shown == (said.map { [[Self.stopped, $0]] } ?? []))
        phone.keeper.clean(store)
        await phone.keeper.settle(store)
        #expect(phone.waiting.values.map { $0 } == (keepsPlanned ? [["Couldn't confirm the alarm armed", "Check the alarm, doors and garage."]] : []))
        #expect(try store.snapshot().armNotices.isEmpty != keepsPlanned)
        #expect(phone.shown.count == (said == nil ? 0 : 1))
        #expect(!house.services.contains("alarm_control_panel/alarm_arm_night"))         // `house`: its folder must stay until here
    }

    // MARK: - Afterwards

    /// A Goodnight that began a moment ago; the alarm is read armed 60 s after that, and the run ends with `stop`.
    private func ends(_ stop: GoodnightStop, armedSince: Bool) async throws -> StoppedPhone {
        let house = GoodnightTestHouse(), phone = StoppedPhone(), store = house.store, start = Date()
        try store.saveConfig(Self.config)
        await phone.keeper.goodnightBegan("run", entityID: Self.panel, action: "armNight", at: start, store: store)
        #expect(phone.waiting.values.map { $0 } == [["Couldn't confirm the alarm armed", "Check the alarm, doors and garage."]])
        if armedSince {
            let armed = HaStateReading(entityID: Self.panel, json: #"{"entity_id":"\#(Self.panel)","state":"armed_home","attributes":{}}"#, checkedAt: start.addingTimeInterval(60))
            _ = try #require(try store.merge([Self.panel: armed], expectedScope: try store.snapshot().scope))
        }
        await phone.keeper.goodnightEnded("run", .heldBack, action: "armNight", leftAt: nil, offSeen: start.addingTimeInterval(30), stop: stop, store: store)
        #expect(phone.waiting.isEmpty)
        #expect(try store.snapshot().armNotices.isEmpty)
        #expect(house.services.isEmpty)         // `house`: its folder must stay until here
        return phone
    }

    @Test("Armed again since then: a door is still told, the alarm isn't", arguments: ["Hearth didn't lock the front door. Check it.", nil])
    func armedAgain(doors: String?) async throws {
        let phone = try await ends(GoodnightStop(isCertain: true, doors: doors), armedSince: true)
        #expect(phone.shown == (doors.map { [[Self.stopped, $0]] } ?? []))
    }

    @Test("The siren goes on after the run's end: the planned notice still stays, until the alarm is armed")
    func sirenGoesOn() async throws {
        let house = GoodnightTestHouse(), phone = StoppedPhone(), store = house.store, start = Date()
        try store.saveConfig(Self.config)
        func reading(_ state: String, at seconds: TimeInterval) -> HaStateReading {
            HaStateReading(entityID: Self.panel, json: #"{"entity_id":"\#(Self.panel)","state":"\#(state)","attributes":{}}"#, checkedAt: start.addingTimeInterval(seconds))
        }
        await phone.keeper.goodnightBegan("run", entityID: Self.panel, action: "armNight", at: start, store: store)
        await phone.keeper.goodnightEnded("run", .heldBack, action: "armNight", leftAt: nil, stop: GoodnightStop(isCertain: true, doors: nil),
                                          panel: reading("triggered", at: 30), store: store)
        _ = try #require(try store.merge([Self.panel: reading("triggered", at: 60)], expectedScope: try store.snapshot().scope))
        await phone.keeper.settle(store)
        #expect(phone.waiting.count == 1 && phone.shown.isEmpty)
        _ = try #require(try store.merge([Self.panel: reading("armed_home", at: 70)], expectedScope: try store.snapshot().scope))
        await phone.keeper.settle(store)
        #expect(phone.waiting.isEmpty && phone.shown.isEmpty)
        #expect(house.services.isEmpty)         // `house`: its folder must stay until here
    }

    @Test("Nobody can say whether somebody disarmed: never \"stopped\", and a door is named", arguments: ["Couldn't confirm the garage closed. Check it.", nil])
    func unsure(doors: String?) async throws {
        let phone = try await ends(GoodnightStop(isCertain: false, doors: doors), armedSince: false)
        #expect(phone.shown == [[Self.notSent, doors ?? "Tap to check"]])
    }

    @Test("Only Goodnight's planned notice speaks of the doors")
    func cardsArm() async throws {
        let home = ArmHoldHome(), phone = StoppedPhone(alerts: true), before = try home.store.snapshot()
        let arm = try #require(try home.store.beginAlarmOperation(expectedScope: before.scope, expectedRevision: before.alarmRevision, entityID: ArmHoldHome.panel,
                                                                  action: "armHome", owesNotice: true)?.alarmOperation?.id)
        await phone.keeper.began(arm, store: home.store)
        #expect(phone.waiting.values.map { $0 } == [["Couldn't confirm the alarm armed", "Check the alarm."]])
    }

    /// The card's Disarm, as the key begins it.
    @Sendable private static func tapDisarm(_ store: HaStateStore) {
        do {
            let now = try store.snapshot()
            _ = try store.beginAlarmOperation(expectedScope: now.scope, expectedRevision: now.alarmRevision, entityID: panel, action: "disarm")
        } catch { Issue.record(error) }
    }
}

private final class Requests: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func next() -> Int { lock.withLock { count += 1; return count } }
}

/// What iOS holds and has shown, each as its title and its text.
private final class StoppedPhone: @unchecked Sendable {
    private let lock = NSLock(), alerts: Bool
    private var _waiting: [String: [String]] = [:], _shown: [(id: String, words: [String])] = []
    init(alerts: Bool = false) { self.alerts = alerts }
    var waiting: [String: [String]] { lock.withLock { _waiting } }
    var shown: [[String]] { lock.withLock { _shown.map(\.words) } }
    var keeper: ArmNoticeKeeper {
        ArmNoticeKeeper(enabled: { self.alerts }, add: { id, title, body, after in
            self.lock.withLock { if after == nil { self._shown.append((id, [title, body])) } else { self._waiting[id] = [title, body] } }
        }, remove: { id, shown in
            self.lock.withLock {
                self._waiting[id] = nil
                if shown { self._shown.removeAll { $0.id == id } }
            }
        }, failed: { Issue.record($0) })
    }
}
