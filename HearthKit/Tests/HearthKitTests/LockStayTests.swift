import Foundation
import Testing
@testable import HearthKit

private typealias Home = ArmHoldHome

/// iOS draws a card for sure only when a key's action returns. So Lock's and Unlock's action stays until the step's end is written, at
/// most 8 s after its request left, and the card made then says only what the home has reported.
@Suite("Lock's and Unlock's end is on the card when their action returns")
struct LockStayTests {
    private static let door = Home.lock

    /// A card with this key on it, tapped at 0; its request leaves at 0.125. The step's id.
    private func sent(_ action: String) throws -> (home: Home, step: String) {
        let home = Home()
        home.set(Self.door, action == "lock" ? "unlocked" : "locked")
        try home.draw(at: -400)
        try home.draw(at: -1)
        let step = try #require(try home.tap(action, at: 0, on: Self.door))
        #expect(try home.store.claimLockStepDispatch(expectedScope: "fixture", operationID: step, now: Home.at(0.125)) == .claimed)
        return (home, step)
    }
    private func target(_ action: String) -> String { action == "lock" ? "locked" : "unlocked" }

    // MARK: One tap, one command

    @Test("Tapped again and again while the action stays: the home gets one command, and the last card is the home's", arguments: ["lock", "unlock"])
    func oneTapOneCommand(action: String) async throws {
        let home = Home(), ha = ProgressFakeHa(entityID: Self.door, initial: action == "lock" ? "unlocked" : "locked", start: Home.at(0))
        ha.onSend = { _ in [(0.2, action == "lock" ? "locking" : "unlocking"), (5, action == "lock" ? "locked" : "unlocked")] }
        home.set(Self.door, action == "lock" ? "unlocked" : "locked")
        try home.draw(at: -400)
        try home.draw(at: -1)
        let store = home.store, old = home.card, step = try #require(try home.tap(action, at: 0, on: Self.door))
        /// The same key and the other one, on the old card and with the newest number.
        @Sendable func tapsSendNothing(at seconds: TimeInterval) throws {
            for key in ["lock", "unlock"] {
                for revision in [old.alarmRevision, try store.snapshot().alarmRevision] {
                    #expect(try store.beginAlarmOperation(expectedScope: "fixture", expectedRevision: revision, entityID: Self.door, action: key,
                                                          now: Home.at(seconds)) == nil)
                }
            }
        }
        let result = try await runLockStep(entityID: Self.door, action: action, startedAt: Home.at(0),
            isCurrent: { (try? store.snapshot())?.alarmOperation?.id == step },
            claimDispatch: { _ in try store.claimLockStepDispatch(expectedScope: "fixture", operationID: step, now: ha.now) },
            read: { try ha.reading() },
            send: { command in try ha.send(command.service) },
            observe: { _ = try store.observeAlarmOperation(expectedScope: "fixture", operationID: step, reading: $0) },
            sleep: { ha.advance($0); try tapsSendNothing(at: ha.elapsed) },
            now: { ha.now })
        #expect(result == .confirmed && ha.sends == [action])
        _ = try #require(try store.finishLockStep(expectedScope: "fixture", operationID: step, outcome: nil, heldSince: nil, now: ha.now))
        home.set(Self.door, target(action))
        try home.draw(at: ha.elapsed + 0.1)
        #expect(home.card.doorState == (action == "lock" ? "Locked" : "Unlocked") && home.card.lockProgress == nil)
        // Once more on the card from before all this.
        #expect(try store.beginAlarmOperation(expectedScope: "fixture", expectedRevision: old.alarmRevision, entityID: Self.door, action: action,
                                              now: Home.at(ha.elapsed + 0.2)) == nil)
        #expect(ha.sends == [action])
    }

    @Test("Locked at the return: the Unlock in Lock's place rests, so a second tap on Lock unlocks nothing", arguments: [0.25, 2, 60, 179])
    func unlockRests(after: TimeInterval) throws {
        let (home, step) = try sent("lock")
        _ = try #require(try home.store.finishLockStep(expectedScope: "fixture", operationID: step, outcome: nil, heldSince: nil, now: Home.at(5)))
        home.set(Self.door, "locked")
        try home.draw(at: 5)
        #expect(home.card.doorAction == .unlock && home.card.unlockDimmed == true)
        #expect(try home.tap("unlock", at: 5 + after, on: Self.door) == nil)
        #expect(try home.store.snapshot().alarmOperation == nil)
    }

    // MARK: The card at the return

    @Test("The action has stayed its 8 s: the card says Locked or Unlocked only when the lock has just said so",
          arguments: ["lock", "unlock"], ["done", "moving", "still the old", "unavailable", "silent"])
    func cardAtReturn(action: String, lock: String) async throws {
        let (home, step) = try sent(action), now = Home.at(8.25), old = action == "lock" ? "unlocked" : "locked"
        let state = ["done": target(action), "moving": action == "lock" ? "locking" : "unlocking", "still the old": old, "unavailable": "unavailable"][lock]
        let running = try #require(try home.store.snapshot().alarmOperation)
        let json = try await lockStateForRunningStep(running, now: now, settleAfter: 5, limit: 2, read: {
            guard let state else { try await Task.sleep(for: .seconds(600)); return "" }
            return Home.reading(Self.door, state, at: 8.3).json
        })
        #expect((json == nil) == (lock == "silent"))
        if let json {
            _ = try #require(try home.store.settleLockStep(expectedScope: "fixture", operationID: step,
                reading: HaStateReading(entityID: Self.door, json: json, checkedAt: Home.at(8.3)), now: now))
        }
        let context = try home.store.snapshot(), card = alarmStoredSnapshot(context, now: now)
        let cards = [card] + alarmWidgetCards(card, context, now: now).map(\.card)
        for card in cards where lock == "done" {
            #expect(card.doorState == (action == "lock" ? "Locked" : "Unlocked") && card.lockProgress == nil && !card.commandPending)
        }
        for card in cards where lock != "done" {
            #expect(card.doorState != (action == "lock" ? "Locked" : "Unlocked"))
            #expect(card.lockProgress != nil || card.lockHeld?.key == .checkAgain)
        }
    }

    @Test("The lock isn't asked in the step's first seconds, and a request that left long ago is given the usual time")
    func whenAsked() async throws {
        let (home, _) = try sent("lock"), running = try #require(try home.store.snapshot().alarmOperation)
        #expect(try await lockStateForRunningStep(running, now: Home.at(2), settleAfter: 5, read: { Issue.record("asked"); return "" }) == nil)
        let slow = try await lockStateForRunningStep(running, now: Home.at(20), settleAfter: 5, limit: 0.01, read: {
            try await Task.sleep(for: .milliseconds(60)); return "late"
        })
        #expect(slow == "late")
    }

    private static let side = "binary_sensor.side_door"
    private static let answers = [door: "locked", Home.garage: "closed", side: "off", Home.panel: "armed_home"]
    private static func json(_ id: String) -> String {
        guard id == side else { return Home.reading(id, answers[id] ?? "unknown", at: 5).json }
        return #"{"entity_id":"\#(id)","state":"off","attributes":{"friendly_name":"Side Door","device_class":"door"}}"#
    }

    /// The card at the return, 5 s after the tap, when this device is silent or the home can't be reached for it. The Side door is shown too.
    private func cardAfterLock(silent: String, unreachable: Bool) async throws -> (card: AlarmSnapshot, merged: HaStoreSnapshot, result: AlarmFetchResult) {
        let home = Home(), ended = Home.at(5), waitedFor = AlarmStepGate()
        home.set(Home.panel, "armed_home")
        home.set(Self.door, "unlocked")
        _ = try home.store.saveConfig(HaConfig(baseUrl: "https://home.example", token: "fixture", entityId: Home.panel, lockId: Self.door,
            lockName: "Front Door", doorIdsJson: #"["cover.garage","binary_sensor.side_door"]"#, doorsChosen: true, garageId: Home.garage))
        try home.draw(at: -1)
        let before = HaStateReading(entityID: Self.side, json: Self.json(Self.side), checkedAt: Home.at(-1))
        _ = try #require(try home.store.merge([Self.side: before], expectedScope: "fixture", checkedAt: Home.at(-1)))
        let step = try #require(try home.tap("lock", at: 0, on: Self.door))
        #expect(try home.store.claimLockStepDispatch(expectedScope: "fixture", operationID: step, now: Home.at(0.125)) == .claimed)
        _ = try #require(try home.store.finishLockStep(expectedScope: "fixture", operationID: step, outcome: nil, heldSince: nil, now: ended))
        let result = await alarmReadingsForCard(try home.store.snapshot(), now: ended, limit: 2, request: { id in
            if id == silent {
                if unreachable { throw URLError(.cannotConnectToHost) }
                try await Task.sleep(for: .seconds(600))
                waitedFor.open()
            }
            return Self.json(id)
        })
        #expect(!waitedFor.isOpen)       // the card is made before a silent device would have answered
        let merged = try #require(try home.store.merge(result.readings, expectedScope: "fixture", failures: result.errors, checkedAt: ended))
        return (alarmStoredSnapshot(merged, now: ended), merged, result)
    }

    @Test("A silent garage or house door doesn't hold up the card after the end and is last known there, never as if just read",
          arguments: [Home.garage, side], [false, true])
    func silentDoor(silent: String, unreachable: Bool) async throws {
        let (card, merged, result) = try await cardAfterLock(silent: silent, unreachable: unreachable)
        #expect(Set(result.errors.keys) == [silent] && result.readings[silent]?.checkedAt == Home.at(-1))
        #expect(card.doorState == "Locked" && !card.doorStale && card.actions == [.disarm])
        #expect(card.garage?.stale == (silent == Home.garage))
        #expect(card.house?.rows.map(\.old) == [silent == Self.side])
        if silent == Self.side { #expect(card.house?.rows.map(\.value) == ["Was shut"]) }
        #expect(alarmProgressTimeline(merged, now: Home.at(5)).reloadAt == Home.at(65))
    }

    @Test("A silent alarm keeps its last reading and that one's time, so Disarm stays a key; it is asked again a minute later", arguments: [false, true])
    func silentAlarm(unreachable: Bool) async throws {
        let (card, merged, result) = try await cardAfterLock(silent: Home.panel, unreachable: unreachable)
        #expect(result.errors.isEmpty && result.readings[Home.panel]?.checkedAt == Home.at(-1))
        #expect(card.actions == [.disarm] && card.doorState == "Locked")
        #expect(card.garage?.stale == false && card.house?.rows.map(\.old) == [false])
        #expect(alarmProgressTimeline(merged, now: Home.at(5)).reloadAt == Home.at(65))
    }

    @Test("Any other error right after the end stands, and so does silence from a device that had already failed")
    func otherErrors() async throws {
        let (home, step) = try sent("lock"), ended = Home.at(5)
        _ = try #require(try home.store.finishLockStep(expectedScope: "fixture", operationID: step, outcome: nil, heldSince: nil, now: ended))
        _ = try #require(try home.store.merge([:], expectedScope: "fixture", failures: [Home.panel: "Can't reach home"], checkedAt: ended))
        let result = await alarmReadingsForCard(try home.store.snapshot(), now: ended, limit: 2, request: { id in
            if id == Home.panel { try await Task.sleep(for: .seconds(600)) }
            if id == Home.garage { throw HaError("Not found", code: 404) }
            return Home.reading(id, "locked", at: 5).json
        })
        #expect(Set(result.errors.keys) == [Home.panel, Home.garage])
    }

    // MARK: The action

    @Test("Without an end it returns 8 s after the request left, and the step goes on")
    func bound() async throws {
        let over = AlarmStepGate(), returned = AlarmStepGate(), goesOn = AlarmStepGate(), finished = AlarmStepGate(), waited = AlarmStepWaits()
        let action = Task {
            await alarmStepPerform(endWait: lockEndWait, sleep: { waited.add($0); await over.wait() }) { signals in
                signals.handedOver()
                await goesOn.wait()
                finished.open()
            }
            returned.open()
        }
        over.open()
        await returned.wait()
        #expect(waited.all == [.seconds(8)] && !finished.isOpen)
        goesOn.open()
        await finished.wait()
        await action.value
    }

    /// The runtime itself isn't in this package, so its text is looked at.
    @Test("The runtime stays so long, counts from the request, and tells every written end before it asks for a new card")
    func runtime() throws {
        let text = try CpWidgetRefreshArrowTests.source("Shared/LockStepRuntime.swift")
        #expect(text.contains("await alarmStepPerform(endWait: lockEndWait,"))
        #expect(text.contains("guard isCurrent(), clock.inTime(id: id) else { return false }\n                                signals.handedOver()\n                                return true"))
        let run = try #require(text.components(separatedBy: "private static func run(").last?.components(separatedBy: "private static func safetyRetry(").first)
        // What stands before each new card: if an end is written there, it is told after the last of them.
        for part in run.components(separatedBy: "await notify()") where part.contains("store.finish") {
            let written = try #require(part.range(of: "store.finish", options: .backwards))
            #expect(part[written.upperBound...].contains("signals.ended()"))
        }
        #expect(run.components(separatedBy: "signals.ended()").count == 5)
        let live = try CpWidgetRefreshArrowTests.source("Shared/AlarmLiveSnapshot.swift")
        #expect(live.contains("try await lockStateForRunningStep(lock, now: now, settleAfter: settleAfter,"))
    }
}
