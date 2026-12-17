import Foundation
import Testing
@testable import HearthKit

/// The front door's Lock / Unlock step (roadmap "Lock failure copy", Android `LockProgress` #61):
/// one send, a read every 1.2 s over a 30 s window plus one at its end; only the target confirms.
@Suite("Lock step: one send, a 30 s window, HA's own answer held in place")
struct LockStepTests {
    private func run(_ ha: ProgressFakeHa, action: String = "lock", jammedRetry: Bool = false) async throws -> LockStepResult {
        let start = ha.now
        return try await runLockStep(entityID: ha.entityID, action: action, startedAt: start, jammedRetry: jammedRetry,
            isCurrent: { ha.current },
            read: { try ha.reading() },
            send: { command in try ha.send(command.service) },
            sent: { ha.markSent() },
            sleep: { ha.advance($0) },
            now: { ha.now })
    }

    @Test("Lock, locking, locked: confirmed on HA's locked, with one send")
    func confirms() async throws {
        let ha = ProgressFakeHa(entityID: "lock.front_door", initial: "unlocked")
        ha.onSend = { _ in [(0.2, "locking"), (4.6, "locked")] }
        #expect(try await run(ha) == .confirmed)
        #expect(ha.sends == ["lock"])
        #expect(ha.sent == [0])
        #expect(ha.elapsed <= 6.1)
    }

    @Test("Cadence: a read as the call returns, then every 1.2 s across the 30 s window, and one at its end")
    func cadence() async throws {
        let ha = ProgressFakeHa(entityID: "lock.front_door", initial: "unlocked")
        _ = try await run(ha)
        let polls = Array(ha.reads.dropFirst())
        #expect(polls.first == 0)
        #expect(polls.count == 26)
        for (earlier, later) in zip(polls, polls.dropFirst()) { #expect(later - earlier <= 1.2 + 1e-9) }
        #expect(polls.last.map { abs($0 - 30) < 1e-6 } == true)
    }

    @Test("A lock that never changes ends as no answer at 30 s")
    func noAnswer() async throws {
        let ha = ProgressFakeHa(entityID: "lock.front_door", initial: "unlocked")
        guard case .held(.noAnswer, _, _) = try await run(ha) else { Issue.record("not no answer"); return }
        #expect(ha.sends == ["lock"])
    }

    @Test("Still locking at the window's end is no answer, never Didn't lock")
    func stillLockingAtTheEnd() async throws {
        let ha = ProgressFakeHa(entityID: "lock.front_door", initial: "unlocked")
        ha.onSend = { _ in [(0.2, "locking")] }
        guard case .held(.noAnswer, _, _) = try await run(ha) else { Issue.record("not no answer"); return }
    }

    @Test("A lock that goes back to unlocked reads Didn't lock, never no answer")
    func wrongEnd() async throws {
        let ha = ProgressFakeHa(entityID: "lock.front_door", initial: "unlocked")
        ha.onSend = { _ in [(0.2, "locking"), (3, "unlocked")] }
        guard case .held(.wrongEnd, let baseline, _) = try await run(ha) else { Issue.record("not wrong end"); return }
        #expect(baseline == ha.start.addingTimeInterval(3))
    }

    @Test("A jammed lock is HA's own answer, held at the window's end (jammed mid-window doesn't end it early)")
    func jammed() async throws {
        let ha = ProgressFakeHa(entityID: "lock.poorly_installed_door", initial: "unlocked")
        ha.onSend = { _ in [(0.2, "locking"), (2, "jammed")] }
        guard case .held(.jammed, _, _) = try await run(ha) else { Issue.record("not jammed"); return }
        #expect(ha.elapsed >= 30 - 0.01)
        // …and one that jams then locks in the window is confirmed.
        let recovers = ProgressFakeHa(entityID: "lock.front_door", initial: "unlocked")
        recovers.onSend = { _ in [(2, "jammed"), (9, "locked")] }
        #expect(try await run(recovers) == .confirmed)
    }

    @Test("A refused Lock reads Didn't lock after one re-read; one already locked by then is confirmed")
    func refused() async throws {
        let ha = ProgressFakeHa(entityID: "lock.front_door", initial: "unlocked")
        ha.refuse = "Home Assistant replied 400"
        guard case .held(.refused, _, _) = try await run(ha) else { Issue.record("not refused"); return }
        #expect(ha.sends == ["lock"])
        #expect(ha.reads.count == 2)   // the pre-send read and the one re-read
        let raced = ProgressFakeHa(entityID: "lock.front_door", initial: "unlocked")
        raced.refuse = "Home Assistant replied 409"
        raced.appliesWhenRefused = true
        raced.onSend = { _ in [(0, "locked")] }
        // The refusal's re-read already shows the target: confirmed, no held words.
        #expect(try await run(raced) == .confirmed)
        #expect(raced.sends == ["lock"])
    }

    @Test("Unlock: locked, unlocking, unlocked; a lock that is already at the target sends nothing")
    func unlock() async throws {
        let ha = ProgressFakeHa(entityID: "lock.front_door", initial: "locked")
        ha.onSend = { _ in [(0.2, "unlocking"), (2, "unlocked")] }
        #expect(try await run(ha, action: "unlock") == .confirmed)
        #expect(ha.sends == ["unlock"])
        let done = ProgressFakeHa(entityID: "lock.front_door", initial: "locked")
        #expect(try await run(done, action: "lock") == .confirmed)
        #expect(done.sends.isEmpty)
    }

    @Test("Unlock on a jammed lock is refused unless it is the door's own gated retry")
    func jammedUnlock() async throws {
        let plain = ProgressFakeHa(entityID: "lock.front_door", initial: "jammed")
        #expect(try await run(plain, action: "unlock") == .rejected)
        #expect(plain.sends.isEmpty)
        let retry = ProgressFakeHa(entityID: "lock.front_door", initial: "jammed")
        retry.onSend = { _ in [(1, "unlocked")] }
        #expect(try await run(retry, action: "unlock", jammedRetry: true) == .confirmed)
        #expect(retry.sends == ["unlock"])
        // A retry flag never lets Lock or an ordinary state through differently.
        let locked = ProgressFakeHa(entityID: "lock.front_door", initial: "locked")
        #expect(try await run(locked, action: "unlock", jammedRetry: true) != .rejected)
    }

    @Test("After a hold, HA's reading decides: target clears, moving reads Still …, jammed, else Didn't")
    func heldDecision() {
        #expect(lockHeldDecision(sent: .lock, state: "locked") == .clear)
        #expect(lockHeldDecision(sent: .unlock, state: "unlocked") == .clear)
        #expect(lockHeldDecision(sent: .unlock, state: "open") == .clear)
        #expect(lockHeldDecision(sent: .lock, state: "locking") == .held(.stillMoving, title: .lock))
        #expect(lockHeldDecision(sent: .unlock, state: "unlocking") == .held(.stillMoving, title: .unlock))
        #expect(lockHeldDecision(sent: .lock, state: "opening") == .held(.stillMoving, title: .unlock))
        #expect(lockHeldDecision(sent: .lock, state: "jammed") == .held(.jammed, title: .lock))
        #expect(lockHeldDecision(sent: .lock, state: "unlocked") == .held(.wrongEnd, title: .lock))
        #expect(lockHeldDecision(sent: .unlock, state: "locked") == .held(.wrongEnd, title: .unlock))
        #expect(lockHeldDecision(sent: .lock, state: "unavailable") == .keep)
        #expect(lockHeldDecision(sent: .lock, state: "unknown") == .keep)
    }
}

/// Safety alerts' background retry around the card's Lock step (ruling F-59).
@Suite("Lock step and Safety alerts: one retry after a definite failure, Lock only")
struct LockSafetyRetryTests {
    private func step(_ ha: ProgressFakeHa, _ action: String) async throws -> LockStepResult {
        try await runLockStep(entityID: ha.entityID, action: action, startedAt: ha.now,
            isCurrent: { true }, read: { try ha.reading() }, send: { try ha.send($0.service) },
            sleep: { ha.advance($0) }, now: { ha.now })
    }

    private func retry(_ ha: ProgressFakeHa, action: String, outcome: WidgetHeldOutcome, alerts: SafetyAlertCount) async -> Bool {
        await lockSafetyRetry(action: action, outcome: outcome, enabled: true,
            execute: {
                _ = try await executeAlarmAction(entityID: ha.entityID, action: action, isCurrent: { true },
                    read: { try ha.reading() }, send: { try ha.send($0.service) },
                    wait: { ha.advance(2) }, confirmationAttempts: 1)
            },
            verify: { try alarmObservation(ha.reading(), entityID: ha.entityID)?.state == "locked" },
            sleep: { duration in ha.advance(Double(duration.components.seconds)) },
            onFinalFailure: { alerts.bump() })
    }

    @Test("(a) A card Lock fails: exactly one background retry, after the failure, then HA's Locked clears the held line")
    func lockFailsThenRetries() async throws {
        let ha = ProgressFakeHa(entityID: "lock.front_door", initial: "unlocked")
        ha.onSend = { _ in [(0.2, "locking"), (3, "unlocked")] }
        guard case .held(let outcome, let baseline, _) = try await step(ha, "lock") else { Issue.record("not held"); return }
        #expect(outcome == .wrongEnd)
        let stepEnded = ha.elapsed
        // The retry's own send goes through.
        ha.onSend = { _ in [(0.2, "locking"), (1.5, "locked")] }
        let alerts = SafetyAlertCount()
        #expect(await retry(ha, action: "lock", outcome: outcome, alerts: alerts))
        #expect(ha.sends == ["lock", "lock"])
        #expect(alerts.value == 0)
        // Its send came after the step had ended, never beside it.
        #expect(ha.sendClock.count == 2 && ha.sendClock[1] >= stepEnded)
        let after = try ha.reading()
        #expect(alarmObservation(after, entityID: ha.entityID)?.state == "locked")
        #expect(try #require(alarmObservation(after, entityID: ha.entityID)?.lastChanged) > baseline!)
        #expect(lockHeldDecision(sent: .lock, state: "locked") == .clear)
    }

    @Test("(b) Unlock never retries in the background, whatever its failure")
    func unlockNeverRetries() async throws {
        let ha = ProgressFakeHa(entityID: "lock.front_door", initial: "locked")
        ha.refuse = "Home Assistant replied 400"
        guard case .held(let outcome, _, _) = try await step(ha, "unlock") else { Issue.record("not held"); return }
        let alerts = SafetyAlertCount()
        #expect(!(await retry(ha, action: "unlock", outcome: outcome, alerts: alerts)))
        for outcome in WidgetHeldOutcome.allCases {
            #expect(!lockSafetyRetryApplies(action: "unlock", outcome: outcome, enabled: true))
        }
        #expect(ha.sends == ["unlock"])
    }

    @Test("No answer, Still locking, or Safety alerts off: no background retry")
    func onlyDefiniteFailures() {
        #expect(!lockSafetyRetryApplies(action: "lock", outcome: .noAnswer, enabled: true))
        #expect(!lockSafetyRetryApplies(action: "lock", outcome: .stillMoving, enabled: true))
        #expect(!lockSafetyRetryApplies(action: "lock", outcome: .refused, enabled: false))
        #expect([WidgetHeldOutcome.refused, .wrongEnd, .jammed].allSatisfy {
            lockSafetyRetryApplies(action: "lock", outcome: $0, enabled: true)
        })
    }
}

final class SafetyAlertCount: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var value: Int { lock.withLock { count } }
    func bump() { lock.withLock { count += 1 } }
}
