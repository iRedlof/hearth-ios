import Foundation
import Testing
@testable import HearthKit

/// What the Alarm card draws for its garage and front-door steps, from the App Group record, at
/// each timeline entry's date (the widget redraws nothing while an intent runs; its entries do).
@Suite("Garage and lock steps on the Alarm card")
struct GarageLockProgressDisplayTests {
    private static let tap = Date(timeIntervalSince1970: 1_800_000_000)
    private let config = HaConfig(baseUrl: "https://home.example", token: "fixture",
        entityId: "alarm_control_panel.home", lockId: "lock.front", lockName: "Front Door",
        doorIdsJson: "[]", doorsChosen: true, garageId: "cover.garage")

    private func store() -> HaStateStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return HaStateStore(directory: directory, initialConfig: config, initialScope: "scope")
    }
    private func garage(_ state: String, at: Date, changed: Date? = nil, features: Int = 11) -> HaStateReading {
        let since = ISO8601DateFormatter().string(from: changed ?? at.addingTimeInterval(-3_600))
        return HaStateReading(entityID: "cover.garage",
            json: #"{"entity_id":"cover.garage","state":"\#(state)","last_changed":"\#(since)","attributes":{"device_class":"garage","supported_features":\#(features),"friendly_name":"Garage"}}"#,
            checkedAt: at)
    }
    private func lock(_ state: String, at: Date, changed: Date? = nil) -> HaStateReading {
        let since = ISO8601DateFormatter().string(from: changed ?? at.addingTimeInterval(-3_600))
        return HaStateReading(entityID: "lock.front",
            json: #"{"entity_id":"lock.front","state":"\#(state)","last_changed":"\#(since)","attributes":{"friendly_name":"Front Door"}}"#,
            checkedAt: at)
    }
    private func alarm(at: Date) -> HaStateReading {
        HaStateReading(entityID: "alarm_control_panel.home",
            json: #"{"entity_id":"alarm_control_panel.home","state":"disarmed","attributes":{"supported_features":3}}"#,
            checkedAt: at)
    }
    private func populated(garageState: String = "closed", lockState: String = "unlocked") throws -> HaStateStore {
        let store = store()
        _ = try store.merge(["alarm_control_panel.home": alarm(at: Self.tap.addingTimeInterval(-5)),
                             "lock.front": lock(lockState, at: Self.tap.addingTimeInterval(-5)),
                             "cover.garage": garage(garageState, at: Self.tap.addingTimeInterval(-5))],
                            expectedScope: "scope")
        return store
    }
    private func beginGarage(_ store: HaStateStore, action: String = "open") throws -> DoorOperation {
        let context = try store.snapshot()
        let begun = try #require(try store.beginDoorOperation(expectedScope: "scope",
            expectedRevision: context.doorActionRevision, entityID: "cover.garage", action: action, now: Self.tap))
        return try #require(begun.doorOperation)
    }
    private func beginLock(_ store: HaStateStore, action: String = "lock", jammedRetry: Bool = false,
                           at: Date = Self.tap) throws -> AlarmOperation? {
        let context = try store.snapshot()
        return try store.beginAlarmOperation(expectedScope: "scope", expectedRevision: context.alarmRevision,
            entityID: "lock.front", action: action, jammedRetry: jammedRetry, now: at)?.alarmOperation
    }
    private func card(_ store: HaStateStore, at seconds: TimeInterval) throws -> AlarmSnapshot {
        alarmStoredSnapshot(try store.snapshot(), now: Self.tap.addingTimeInterval(seconds))
    }

    // MARK: Garage

    @Test("Garage: named, waiting from 3 s; Stop keeps the ring; drawn as working until 60 s")
    func garageWorking() throws {
        let store = try populated()
        _ = try beginGarage(store)
        let named = try #require(try card(store, at: 0).garage)
        #expect(named.progress?.action == .garageOpen)
        #expect(alarmGarageStatusLines(named) == ["Opening garage…", "Opening…"])
        #expect(named.action == .stop)
        let waiting = try #require(try card(store, at: 4).garage)
        #expect(alarmGarageStatusLines(waiting) == ["Waiting for the door sensor…", "Confirming…"])
        let later = try #require(try card(store, at: 14).garage)
        #expect(alarmGarageStatusLines(later) == ["Waiting for the door sensor… 10\u{00A0}s+", "Confirming… 10\u{00A0}s+"])
        // 59.5 s is still working, drawn a second before the deadline; 60 s is no answer.
        #expect(try card(store, at: 59.5).garage?.progress != nil)
        let late = try #require(try card(store, at: 60).garage)
        #expect(late.progress == nil)
        #expect(alarmGarageStatusLines(late) == ["No answer from the garage · Check again", "No answer from the garage", "No answer"])
        #expect(late.held?.key == .checkAgain)
    }

    @Test("A duplicate tap while the door moves sends nothing and reads Still moving · wait for 4 s")
    func garageDuplicateTap() throws {
        let store = try populated()
        let operation = try beginGarage(store)
        // The second tap's begin is refused (one door command at a time)…
        let context = try store.snapshot()
        #expect(try store.beginDoorOperation(expectedScope: "scope", expectedRevision: context.doorActionRevision,
            entityID: "cover.garage", action: "open", now: Self.tap.addingTimeInterval(2)) == nil)
        // …and noted on the running one.
        _ = try #require(try store.noteDoorDuplicateTap(expectedScope: "scope", entityID: "cover.garage",
            now: Self.tap.addingTimeInterval(2)))
        #expect(try store.snapshot().doorOperation?.id == operation.id)
        #expect(try alarmGarageStatusLines(#require(card(store, at: 3).garage)).first == "Still moving · wait")
        #expect(try alarmGarageStatusLines(#require(card(store, at: 6.5).garage)).first == "Waiting for the door sensor…")
    }

    @Test("Didn't open holds with Try again while the door can take Open again; a door that changed loses it")
    func garageRefused() throws {
        let store = try populated()
        let operation = try beginGarage(store)
        _ = try #require(try store.finishGarageStep(expectedScope: "scope", operationID: operation.id,
            outcome: .refused, heldSince: Self.tap.addingTimeInterval(-3_605), now: Self.tap.addingTimeInterval(1)))
        let held = try #require(try card(store, at: 2).garage)
        #expect(alarmGarageStatusLines(held) == ["Didn't open · Try again", "Didn't open"])
        #expect(held.held?.key == .tryAgain)
        #expect(held.action == .open)
        // A background read with no change from HA keeps the held line.
        _ = try store.merge(["cover.garage": garage("closed", at: Self.tap.addingTimeInterval(30),
                                                    changed: Self.tap.addingTimeInterval(-3_605))], expectedScope: "scope")
        #expect(try card(store, at: 31).garage?.held != nil)
        // HA reports the door changed after it: the hold ends and the row is the door's own.
        _ = try store.merge(["cover.garage": garage("open", at: Self.tap.addingTimeInterval(60),
                                                    changed: Self.tap.addingTimeInterval(50))], expectedScope: "scope")
        let ended = try #require(try card(store, at: 61).garage)
        #expect(ended.held == nil)
        #expect(ended.state == "Open")
    }

    @Test("No answer's Check again re-reads only: the next reading after it ends the hold")
    func garageCheckAgain() throws {
        let store = try populated()
        let operation = try beginGarage(store)
        _ = try store.finishGarageStep(expectedScope: "scope", operationID: operation.id, outcome: .noAnswer,
            heldSince: Self.tap.addingTimeInterval(-3_605), now: Self.tap.addingTimeInterval(60))
        #expect(try card(store, at: 61).garage?.held?.key == .checkAgain)
        _ = try #require(try store.recheckDoorOperation(expectedScope: "scope", operationID: operation.id,
            now: Self.tap.addingTimeInterval(70)))
        #expect(try card(store, at: 70).garage?.held != nil)   // no reading after the tap yet
        _ = try store.merge(["cover.garage": garage("opening", at: Self.tap.addingTimeInterval(71),
                                                    changed: Self.tap.addingTimeInterval(1))], expectedScope: "scope")
        let reread = try #require(try card(store, at: 72).garage)
        #expect(reread.held == nil)
        #expect(reread.state == "Opening…")
    }

    @Test("A pending step nothing settled: the store ends it as no answer after its deadline, never interrupted")
    func garageExpiry() throws {
        let store = try populated()
        _ = try beginGarage(store)
        _ = try store.expireDoorOperation(now: Self.tap.addingTimeInterval(60.5))
        #expect(try store.snapshot().doorOperation?.pending == true)
        let expired = try store.expireDoorOperation(now: Self.tap.addingTimeInterval(61.5))
        #expect(expired.doorOperation?.outcome == .noAnswer)
        #expect(expired.doorOperation?.error == "No answer from the garage · Check again")
    }

    @Test("A reload's read-only check settles a pending step: open confirms; past the deadline, no answer")
    func garageSettle() throws {
        let store = try populated()
        let operation = try beginGarage(store)
        _ = try store.settleGarageStep(expectedScope: "scope", operationID: operation.id,
            reading: garage("opening", at: Self.tap.addingTimeInterval(20)), now: Self.tap.addingTimeInterval(20))
        #expect(try store.snapshot().doorOperation?.pending == true)
        let confirmed = try #require(try store.settleGarageStep(expectedScope: "scope", operationID: operation.id,
            reading: garage("open", at: Self.tap.addingTimeInterval(30)), now: Self.tap.addingTimeInterval(30)))
        #expect(confirmed.doorOperation?.pending == false)
        #expect(confirmed.doorOperation?.outcome == nil)
        #expect(alarmStoredSnapshot(confirmed, now: Self.tap.addingTimeInterval(30)).garage?.state == "Open")
    }

    /// Its line and what VoiceOver says for it are all that differs from one redraw to the next: the same keys, doing the same. Only a secure door
    /// becomes last known while the command that opens it isn't confirmed, from when the line sends people there.
    @Test("Between 3 s and the end nothing on the card changes but the step's own line, and a secure door that becomes last known",
          arguments: ["garage", "garage without Stop", "lock", "open", "open without Stop", "unlock"])
    func onlyTheLineChanges(step: String) throws {
        let store = store(), before = Self.tap.addingTimeInterval(-5), isLock = step.hasSuffix("lock"), opens = step.hasPrefix("open")
        let stops = step == "garage" || step == "open"
        _ = try store.merge(["alarm_control_panel.home": alarm(at: before), "lock.front": lock(step == "unlock" ? "locked" : "unlocked", at: before),
                             "cover.garage": garage(opens ? "closed" : "open", at: before, features: stops ? 11 : 3)], expectedScope: "scope")
        if isLock { _ = try #require(try beginLock(store, action: step)) } else { _ = try beginGarage(store, action: opens ? "open" : "close") }
        func still(_ seconds: TimeInterval) throws -> AlarmSnapshot {
            var drawn = try card(store, at: seconds)
            #expect((isLock ? drawn.lockProgress : drawn.garage?.progress) != nil)
            #expect(drawn.garage?.action == (stops ? .stop : isLock ? .close : nil))
            #expect(drawn.doorStale == (step == "unlock" && seconds >= 20) && (drawn.garage?.lastKnown == true) == (opens && seconds >= 40))
            if drawn.doorStale {
                #expect(drawn.doorSince?.hasPrefix("Last checked ") == true)
                drawn.doorStale = false
                drawn.doorSince = try card(store, at: 3).doorSince
            }
            drawn.garage?.lastKnown = nil
            drawn.garage?.progressDrawnAt = nil
            drawn.lockProgressDrawnAt = nil
            drawn.commandFeedback = nil
            return drawn
        }
        let first = try still(3)
        let later: [TimeInterval] = isLock ? [10, 20, 29.9] : [10, 20, 30, 40, 50, 59.9]
        for seconds in later {
            #expect(try still(seconds) == first)
        }
    }

    @Test("The garage's line has a height of its own, and its key is made without the line")
    func lineTakesNoRoom() throws {
        let row = try CpWidgetRefreshArrowTests.source("Shared/AlarmCompactDoorRow.swift")
        #expect(row.contains(".frame(height: layout.statusSize * AlarmDoorRowsMetrics.lineHeightFactor)\n        } else {"))
        #expect(row.contains(".frame(height: layout.rowHeight)") && row.contains(".fixedSize(horizontal: true, vertical: false)"))
        let garage = try CpWidgetRefreshArrowTests.source("Shared/AlarmGarageRowView.swift")
        #expect(garage.contains("label(progress.action.keyWord, ring: progress.ring)"))
        #expect(garage.contains("garage.held?.key == .tryAgain ? widgetTryAgain : action.label"))
    }

    // MARK: Lock

    @Test("Lock: the key reads Locking…; the rail names the door, then waits")
    func lockWorking() throws {
        let store = try populated()
        _ = try #require(try beginLock(store))
        let named = try card(store, at: 0)
        #expect(named.lockProgress?.action == .lock)
        #expect(named.alarmKeyTitle(for: "lock") == "Locking…")
        #expect(named.commandFeedback == "Locking front door…")
        #expect(try card(store, at: 5).commandFeedback == "Waiting for the lock…")
        #expect(try card(store, at: 12).railDetailSpoken == "Waiting for the lock… more than 10 seconds")
        let late = try card(store, at: 30)
        #expect(late.lockProgress == nil)
        #expect(late.lockHeld?.forms == ["No answer from the lock · Check again", "No answer from the lock", "No answer"])
        #expect(late.lockHeld?.key == .checkAgain)
    }

    @Test("Held lock lines: wrong end and jammed with Try again; a reading at the target clears them")
    func lockHeld() throws {
        let store = try populated()
        let operation = try #require(try beginLock(store))
        _ = try store.finishLockStep(expectedScope: "scope", operationID: operation.id, outcome: .wrongEnd,
            heldSince: Self.tap.addingTimeInterval(3), now: Self.tap.addingTimeInterval(30))
        _ = try store.merge(["lock.front": lock("unlocked", at: Self.tap.addingTimeInterval(30),
                                                changed: Self.tap.addingTimeInterval(3))], expectedScope: "scope")
        let held = try card(store, at: 31)
        #expect(held.lockHeld?.forms == ["Didn't lock · Try again", "Didn't lock"])
        #expect(held.lockRetry == "lock")
        // HA reports the lock changed after the hold: now locked, so the held words go.
        _ = try store.merge(["lock.front": lock("locked", at: Self.tap.addingTimeInterval(50),
                                                changed: Self.tap.addingTimeInterval(45))], expectedScope: "scope")
        let cleared = try card(store, at: 51)
        #expect(cleared.lockHeld == nil)
        #expect(cleared.operation == nil)
        #expect(cleared.doorState == "Locked")
    }

    @Test("Once a held no answer ends on a changed reading, HA still locking reads Still locking, never Didn't")
    func lockStillLocking() throws {
        let store = try populated()
        let operation = try #require(try beginLock(store))
        _ = try store.finishLockStep(expectedScope: "scope", operationID: operation.id, outcome: .noAnswer,
            heldSince: Self.tap.addingTimeInterval(-3_605), now: Self.tap.addingTimeInterval(30))
        _ = try store.recheckLockOperation(expectedScope: "scope", operationID: operation.id, now: Self.tap.addingTimeInterval(40))
        _ = try store.merge(["lock.front": lock("locking", at: Self.tap.addingTimeInterval(41),
                                                changed: Self.tap.addingTimeInterval(2))], expectedScope: "scope")
        let still = try card(store, at: 42)
        #expect(still.lockHeld?.forms == ["Still locking · Check again", "Still locking"])
        #expect(still.lockHeld?.key == .checkAgain)
        #expect(still.lockRetry == nil)
    }

    @Test("Jammed after a failed Unlock: Try again re-sends Unlock only within 30 s; after, the line reads Lock jammed and the key Lock")
    func jammedUnlockWindow() throws {
        let store = try populated(lockState: "locked")
        let operation = try #require(try beginLock(store, action: "unlock"))
        let end = Self.tap.addingTimeInterval(30)
        _ = try store.finishLockStep(expectedScope: "scope", operationID: operation.id, outcome: .jammed,
            heldSince: Self.tap.addingTimeInterval(2), now: end)
        _ = try store.merge(["lock.front": lock("jammed", at: end, changed: Self.tap.addingTimeInterval(2))],
                            expectedScope: "scope")
        let open = try card(store, at: 40)
        #expect(open.lockHeld?.forms == ["Lock jammed · Try again", "Lock jammed"])
        #expect(open.lockRetry == "unlock")
        #expect(open.lockRetryJammed == true)
        let closed = try card(store, at: 61)
        #expect(closed.lockHeld?.forms == ["Lock jammed"])
        #expect(closed.lockHeld?.key == .rowAction)
        #expect(closed.lockRetry == nil)
        #expect(closed.doorAction == .lock)
        // The store applies the same window at send time, under its lock.
        #expect(try beginLock(store, action: "unlock", jammedRetry: true, at: Self.tap.addingTimeInterval(61)) == nil)
        let retry = try #require(try beginLock(store, action: "unlock", jammedRetry: true, at: Self.tap.addingTimeInterval(50)))
        #expect(retry.jammedRetry == true)
    }

    @Test("A plain Unlock can't claim the jammed retry; a Lock's Try again never expires")
    func retryRules() throws {
        let store = try populated()
        #expect(try beginLock(store, action: "unlock", jammedRetry: true) == nil)
        let operation = try #require(try beginLock(store))
        _ = try store.finishLockStep(expectedScope: "scope", operationID: operation.id, outcome: .refused,
            heldSince: nil, now: Self.tap.addingTimeInterval(1))
        let later = try card(store, at: 3_000)
        #expect(later.lockHeld?.forms == ["Didn't lock · Try again", "Didn't lock"])
        #expect(later.lockRetry == "lock")
    }

    @Test("Past the deadline with the extension's wait ended, the newest reading decides: jammed, not no answer")
    func windowFromNewestReading() throws {
        let store = try populated()
        let operation = try #require(try beginLock(store))
        #expect(try store.claimLockStepDispatch(expectedScope: "scope", operationID: operation.id,
                                                now: Self.tap.addingTimeInterval(0.5)) == .claimed)
        // The step's own wait saw the jam (its observation is kept), then iOS ended it.
        _ = try store.observeAlarmOperation(expectedScope: "scope", operationID: operation.id,
            reading: lock("jammed", at: Self.tap.addingTimeInterval(4), changed: Self.tap.addingTimeInterval(2.7)))
        let atDeadline = try card(store, at: 30)
        #expect(atDeadline.lockHeld?.forms.first == "Lock jammed · Try again")
        let expired = try store.expireAlarmOperation(now: Self.tap.addingTimeInterval(31.5))
        #expect(expired.alarmOperation?.outcome == .jammed)
        // The wrong end needs a change during the step; an unchanged lock is no answer.
        #expect(lockWindowOutcome(.lock, reading: lock("unlocked", at: Self.tap.addingTimeInterval(20), changed: Self.tap.addingTimeInterval(3)),
                                  entityID: "lock.front", dispatchedAt: Self.tap) == .wrongEnd)
        #expect(lockWindowOutcome(.lock, reading: lock("unlocked", at: Self.tap.addingTimeInterval(20)),
                                  entityID: "lock.front", dispatchedAt: Self.tap) == .noAnswer)
        #expect(lockWindowOutcome(.lock, reading: lock("jammed", at: Self.tap.addingTimeInterval(-1)),
                                  entityID: "lock.front", dispatchedAt: Self.tap) == .noAnswer)
    }

    @Test("A Close past its deadline whose newest reading is open reads Garage didn't close; still closing is no answer")
    func closeWindowFromNewestReading() throws {
        let store = try populated(garageState: "open")
        let operation = try beginGarage(store, action: "close")
        #expect(try store.claimGarageStepDispatch(expectedScope: "scope", operationID: operation.id,
                                                  now: Self.tap.addingTimeInterval(0.5)) == .claimed)
        _ = try store.observeDoorOperation(expectedScope: "scope", operationID: operation.id,
            reading: garage("open", at: Self.tap.addingTimeInterval(40)))
        let held = try #require(try card(store, at: 60).garage)
        #expect(held.held?.forms.first == "Garage didn't close · Try again")
        #expect(held.action == .close)
        #expect(garageWindowOutcome(.garageClose, reading: garage("closing", at: Self.tap.addingTimeInterval(40)),
                                    entityID: "cover.garage", dispatchedAt: Self.tap) == .noAnswer)
        #expect(garageWindowOutcome(.garageOpen, reading: garage("closed", at: Self.tap.addingTimeInterval(40)),
                                    entityID: "cover.garage", dispatchedAt: Self.tap) == .noAnswer)
    }

    @Test("A pending lock step nothing settled is ended by the store as no answer after 30 s")
    func lockExpiry() throws {
        let store = try populated()
        _ = try #require(try beginLock(store))
        let expired = try store.expireAlarmOperation(now: Self.tap.addingTimeInterval(31.5))
        #expect(expired.alarmOperation?.outcome == .noAnswer)
        #expect(expired.alarmOperation?.error == "No answer from the lock · Check again")
    }
}
