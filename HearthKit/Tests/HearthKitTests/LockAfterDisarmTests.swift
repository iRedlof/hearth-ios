import Foundation
import Testing
@testable import HearthKit

private typealias Home = ArmHoldHome

private final class LooksAtDoor: @unchecked Sendable {
    private let lock = NSLock()
    private var waits: [TimeInterval] = [], looks = 0
    var waited: [TimeInterval] { lock.withLock { waits } }
    var count: Int { lock.withLock { looks } }
    func wait(_ seconds: TimeInterval) { lock.withLock { waits.append(seconds) } }
    func look() { lock.withLock { looks += 1 } }
}

@Suite("A Disarm took the card over from a Lock that had left: with Safety alerts on, a door that stayed open is still told")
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

    @Test("The door is read once when its rest is over, and nothing is sent or written",
          arguments: [("unlocked", LockAfterDisarm.notLocked), ("open", .notLocked), ("jammed", .notLocked), ("unlocking", .notLocked), ("locked", .locked),
                      ("locking", .unknown), ("unavailable", .unknown), ("silent", .unknown)])
    func oneLook(state: String, expected: LockAfterDisarm) async throws {
        let (home, step) = try overtaken(), store = home.store, looks = LooksAtDoor(), before = try store.snapshot()
        let end = try await lockAfterDisarm(step, enabled: true, left: { try store.snapshot().lockRetryLeft }, read: {
            looks.look()
            guard state != "silent" else { throw URLError(.timedOut) }
            return Home.reading(Home.lock, state, at: 15)
        }, sleep: { looks.wait($0) }, now: { Home.at(4) })
        #expect(end == expected && looks.count == 1 && looks.waited == [11])
        let after = try home.store.snapshot()
        #expect(after.alarmOperation == before.alarmOperation && after.alarmRevision == before.alarmRevision && after.readings == before.readings)
    }

    @Test("Not without Safety alerts, not for an Unlock, and not for a Lock that hadn't left", arguments: ["off", "unlock", "not sent"])
    func notTold(why: String) async throws {
        let (home, step) = try overtaken(why == "unlock" ? "unlock" : "lock", sent: why != "not sent"), store = home.store, looks = LooksAtDoor()
        let end = try await lockAfterDisarm(step, enabled: why != "off", left: { try store.snapshot().lockRetryLeft },
            read: { looks.look(); return Home.reading(Home.lock, "unlocked", at: 15) }, sleep: { looks.wait($0) }, now: { Home.at(4) })
        #expect(end == nil && looks.count == 0 && looks.waited.isEmpty)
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
        let end = try await lockAfterDisarm(step, enabled: true, left: { try store.snapshot().lockRetryLeft }, read: {
            looks.look()
            if when == "while it looks" { try lockAgain() }
            return Home.reading(Home.lock, "unlocked", at: 16)
        }, sleep: { looks.wait($0); if when == "while it waits" { try lockAgain() } }, now: { Home.at(6) })
        #expect(end == nil && looks.count == (when == "while it looks" ? 1 : 0))
        #expect(try home.store.snapshot().alarmOperation?.action == "lock")
    }

    /// The runtime isn't in this package, so its text is looked at.
    @Test("The runtime looks after every end of a Lock's step but one that was repeated, which tells its own; the words are the same")
    func runtime() throws {
        let text = try CpWidgetRefreshArrowTests.source("Shared/LockStepRuntime.swift")
        #expect(text.contains("if !isRepeated { await tellAfterDisarm(operation, client: client, config: config, store: store) }\n            awake.end()"))
        let tells = try CpWidgetRefreshArrowTests.lines(text, from: "private static func tellAfterDisarm(", to: "\n    }\n").joined(separator: "\n")
        #expect(tells.contains("enabled: HouseFeaturesStore.safetyEnabled") && tells.contains("case .notLocked: postWontLock(entityID)"))
        #expect(!tells.contains("callService") && !tells.contains("store.begin") && !tells.contains("store.finish"))
        #expect(text.components(separatedBy: "postWontLock(entityID)").count == 3)
    }
}
