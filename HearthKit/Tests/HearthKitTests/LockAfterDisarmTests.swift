import Foundation
import Testing
@testable import HearthKit

private typealias Home = ArmHoldHome

private final class LooksAtDoor: @unchecked Sendable {
    private let lock = NSLock()
    private var waits: [TimeInterval] = [], looks = 0, readings: [HaStateReading] = [], losses = 0
    var waited: [TimeInterval] { lock.withLock { waits } }
    var count: Int { lock.withLock { looks } }
    func wait(_ seconds: TimeInterval) { lock.withLock { waits.append(seconds) } }
    func look() { lock.withLock { looks += 1 } }
    var kept: [HaStateReading] { lock.withLock { readings } }
    func keep(_ reading: HaStateReading) { lock.withLock { readings.append(reading) } }
    var lost: Int { lock.withLock { losses } }
    func lose() { lock.withLock { losses += 1 } }
}

@Suite("A Disarm took the card over from a Lock or Unlock that had left: the door is looked at once its rest is over")
struct LockAfterDisarmTests {
    /// The key was tapped at 0, its request left at 0.125 (`sent`), and Disarm was tapped at 3. The door rests until 15.
    private func overtaken(_ action: String = "lock", sent: Bool = true) throws -> (home: Home, step: AlarmOperation) {
        let home = Home()
        home.set(Home.panel, "armed_home")
        home.set(Home.lock, action == "lock" ? "unlocked" : "locked")
        try home.draw(at: -600)
        let id = try #require(try home.tap(action, at: 0, on: Home.lock)), step = try #require(try home.store.snapshot().alarmOperation)
        if sent { #expect(try home.store.claimLockStepDispatch(expectedScope: "fixture", operationID: id, now: Home.at(0.125)) == .claimed) }
        #expect(try home.tap("disarm", at: 3) != nil)
        return (home, step)
    }

    @Test("The door is read once when its rest is over, what it says is kept, and nothing is sent",
          arguments: [("unlocked", LockAfterDisarm.notLocked), ("open", .notLocked), ("jammed", .notLocked), ("unlocking", .notLocked), ("locked", .locked),
                      ("locking", .unknown), ("unavailable", .unknown), ("silent", .unknown)], ["lock", "unlock"])
    func oneLook(door: (state: String, expected: LockAfterDisarm), action: String) async throws {
        let (home, step) = try overtaken(action), state = door.state, store = home.store, looks = LooksAtDoor(), before = try store.snapshot()
        let end = try await lockAfterDisarm(step, left: { try store.snapshot().lockRetryLeft }, read: {
            looks.look()
            guard state != "silent" else { throw URLError(.timedOut) }
            return Home.reading(Home.lock, state, at: 15)
        }, keep: { looks.keep($0) }, notKept: { _ in looks.lose() }, sleep: { looks.wait($0) }, now: { Home.at(4) })
        #expect(end == door.expected && looks.count == 1 && looks.waited == [11] && looks.lost == 0)
        #expect(looks.kept == (state == "silent" ? [] : [Home.reading(Home.lock, state, at: 15)]))
        let after = try home.store.snapshot()
        #expect(after.alarmOperation == before.alarmOperation && after.alarmRevision == before.alarmRevision && after.readings == before.readings)
    }

    @Test("Not after one that hadn't left: nothing is on its way to the door", arguments: ["lock", "unlock"])
    func notLooked(action: String) async throws {
        let (home, step) = try overtaken(action, sent: false), store = home.store, looks = LooksAtDoor()
        let end = try await lockAfterDisarm(step, left: { try store.snapshot().lockRetryLeft },
            read: { looks.look(); return Home.reading(Home.lock, "unlocked", at: 15) }, keep: { looks.keep($0) }, notKept: { _ in looks.lose() }, sleep: { looks.wait($0) },
            now: { Home.at(4) })
        #expect(end == nil && looks.count == 0 && looks.waited.isEmpty && looks.kept.isEmpty)
        #expect(try home.store.snapshot().alarmOperation?.action == "disarm")
    }

    @Test("Once the door has had another command it says nothing about the old one", arguments: ["while it waits", "while it looks"])
    func anotherCommand(when: String) async throws {
        let (home, step) = try overtaken(), store = home.store, looks = LooksAtDoor(), disarm = try #require(try store.snapshot().alarmOperation?.id)
        _ = try #require(try store.finishAlarmStep(expectedScope: "fixture", operationID: disarm, end: .confirmed, now: Home.at(5)))
        @Sendable func lockAgain() throws {
            let revision = try store.snapshot().alarmRevision
            #expect(try store.beginAlarmOperation(expectedScope: "fixture", expectedRevision: revision, entityID: Home.lock, action: "lock",
                                                  now: Home.at(15.5)) != nil)
        }
        let end = try await lockAfterDisarm(step, left: { try store.snapshot().lockRetryLeft }, read: {
            looks.look()
            if when == "while it looks" { try lockAgain() }
            return Home.reading(Home.lock, "unlocked", at: 16)
        }, keep: { looks.keep($0) }, notKept: { _ in looks.lose() }, sleep: { looks.wait($0); if when == "while it waits" { try lockAgain() } }, now: { Home.at(6) })
        #expect(end == nil && looks.count == (when == "while it looks" ? 1 : 0) && looks.kept.isEmpty)
        #expect(try home.store.snapshot().alarmOperation?.action == "lock")
    }

    /// The whole way as the runtime goes it: the look, then who is told. `state`: the door's when its rest is over; "silent": no answer.
    private func told(_ action: String = "lock", state: String, isRepeated: Bool = false, safetyAlerts: Bool = true, stores: Bool = true)
        async throws -> (end: LockAfterDisarm?, message: LockAfterDisarmMessage?, looks: LooksAtDoor) {
        let (home, step) = try overtaken(action), store = home.store, looks = LooksAtDoor()
        let end = try await lockAfterDisarm(step, left: { try store.snapshot().lockRetryLeft }, read: {
            looks.look()
            guard state != "silent" else { throw URLError(.timedOut) }
            return Home.reading(Home.lock, state, at: 15)
        }, keep: { if stores { looks.keep($0) } else { throw CocoaError(.fileWriteUnknown) } }, notKept: { _ in looks.lose() }, sleep: { looks.wait($0) },
           now: { Home.at(4) })
        #expect(try home.store.snapshot().alarmOperation?.action == "disarm")       // `home`: its folder must stay until here
        return (end, end.flatMap { lockAfterDisarmMessage($0, of: step, isRepeated: isRepeated, safetyAlerts: safetyAlerts) }, looks)
    }

    @Test("With Safety alerts on a Lock's door is told: open, not known, or locked, when nothing is said",
          arguments: [("unlocked", LockAfterDisarmMessage.wontLock), ("jammed", .wontLock), ("locking", .cantConfirm), ("silent", .cantConfirm), ("locked", .nothing)])
    func tells(state: String, expected: LockAfterDisarmMessage) async throws {
        #expect(try await told(state: state).message == expected)
    }

    @Test("Nobody is told without Safety alerts, after an Unlock, or after a Lock that was repeated; the door is looked at all the same",
          arguments: ["off", "unlock", "repeated"], ["unlocked", "locked", "silent"])
    func notTold(why: String, state: String) async throws {
        let (end, message, looks) = try await told(why == "unlock" ? "unlock" : "lock", state: state, isRepeated: why == "repeated", safetyAlerts: why != "off")
        #expect(end != nil && looks.count == 1 && message == nil)
    }

    @Test("The reading can't be stored: that is noted, and the door that stayed open is told all the same")
    func notStored() async throws {
        let (end, message, looks) = try await told(state: "unlocked", stores: false)
        #expect(end == .notLocked && message == .wontLock && looks.lost == 1 && looks.kept.isEmpty)
    }

    @Test("What it kept is on the next card, also if the home can't be reached for that one", arguments: [("lock", "locked", "Locked"), ("unlock", "unlocked", "Unlocked")])
    func shown(action: String, state: String, word: String) async throws {
        let (home, step) = try overtaken(action), store = home.store, disarm = try #require(try store.snapshot().alarmOperation?.id)
        _ = try #require(try store.observeAlarmOperation(expectedScope: "fixture", operationID: disarm, reading: Home.reading(Home.panel, "disarmed", at: 3.5)))
        _ = try #require(try store.finishAlarmStep(expectedScope: "fixture", operationID: disarm, end: .confirmed, now: Home.at(4)))
        try home.draw(at: 4.25)
        let end = try await lockAfterDisarm(step, left: { try store.snapshot().lockRetryLeft }, read: { Home.reading(Home.lock, state, at: 15) },
            keep: { _ = try store.merge([Home.lock: $0], expectedScope: "fixture", checkedAt: $0.checkedAt) },
            notKept: { Issue.record($0) }, sleep: { _ in }, now: { Home.at(4) })
        #expect(end == (state == "locked" ? .locked : .notLocked))
        let card = alarmStoredSnapshot(try home.store.snapshot(), now: Home.at(15.25))
        #expect(card.doorState == word && !card.doorStale)
    }

    /// The runtime isn't in this package, so its text is looked at.
    @Test("The runtime looks after every end of the step and asks for a card; only for a Lock that wasn't repeated, and with Safety alerts on, it tells")
    func runtime() throws {
        let text = try CpWidgetRefreshArrowTests.source("Shared/LockStepRuntime.swift")
        #expect(text.contains("await lookAfterDisarm(operation, isRepeated: isRepeated, scope: scope, client: client, config: config, store: store)\n            awake.end()"))
        let tells = try CpWidgetRefreshArrowTests.lines(text, from: "private static func lookAfterDisarm(", to: "\n    }\n").joined(separator: "\n")
        #expect(tells.contains("guard let end else { return }\nawait notify()\nguard let message = lockAfterDisarmMessage(end, of: operation, isRepeated: isRepeated, safetyAlerts: HouseFeaturesStore.safetyEnabled)\nelse { return }"))
        #expect(tells.contains("case .wontLock: postWontLock(entityID)"))
        #expect(!tells.contains("callService") && !tells.contains("store.begin") && !tells.contains("store.finish"))
        #expect(text.components(separatedBy: "postWontLock(entityID)").count == 3)
    }
}
