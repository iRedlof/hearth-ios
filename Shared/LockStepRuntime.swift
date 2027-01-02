import AppIntents
import Foundation
import os
import WidgetKit
import HearthKit

/// Check again on the front door's held line ("No answer from the lock · Check again", "Still
/// locking · Check again"): a re-read only, never a send. The store marks the hold rechecked; the
/// reload's live read then lets HA's own state decide it (`lockHeldDecision`).
struct LockCheckAgainIntent: AppIntent {
    static var title: LocalizedStringResource { "Check the lock again" }
    static var isDiscoverable: Bool { false }

    @Parameter(title: "Account scope") var scope: String
    @Parameter(title: "Operation") var operation: String

    init() {}
    init(scope: String, operation: String) { self.scope = scope; self.operation = operation }

    func perform() async throws -> some IntentResult {
        guard !scope.isEmpty, !operation.isEmpty, let store = HaConfigStore.store else { return .result() }
        _ = try store.recheckLockOperation(expectedScope: scope, operationID: operation)
        RefreshTurnsStore.bump(kind: LockStepRuntime.kind)
        await MainActor.run { RefreshSignal.shared.bump() }
        return .result()
    }
}

/// The front door's Lock / Unlock from the Alarm card (roadmap "Lock failure copy"). As a Disarm, the key's action stays until the
/// step's end is written, at most `lockEndWait` after its request left: the card at its return, the one iOS draws for sure, says
/// "Locked" or what went wrong. Without an end by then it says "Locking…" with the ring; the step's own wait runs on in this
/// process to HA's answer and settles it with one reload. Unlock reaches here only through
/// `AlarmGatedIntent` (device authentication), its Try again included.
enum LockStepRuntime {
    static let kind = "com.rohit.hearth.alarm"
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "LockStep")

    /// Whether it was written: not if the step had ended already.
    @discardableResult private static func record(_ write: () throws -> HaStoreSnapshot?) -> Bool {
        do { return try write() != nil } catch {
            logger.error("lock step store write failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    /// Routines' learning hook: a Lock or Unlock that did what it should, once, by whoever wrote its end.
    static func note(_ operation: AlarmOperation) {
        ActionHistoryStore.record(ActionHistoryRecord(timestamp: .now, entityIDs: [operation.entityID],
                                                      sourceKey: "alarm.\(operation.action)"), now: .now)
    }

    private static func notify() async {
        WidgetCenter.shared.reloadTimelines(ofKind: kind)
        await MainActor.run { RefreshSignal.shared.bump() }
    }

    static func perform(scope: String, revision: String, entityID: String, action: String,
                        jammedRetry: Bool) async throws {
        StepTiming.mark("intent.start")
        // After device auth (a gated Unlock reaches here only once iOS has authenticated): the
        // dispatch clock and a jammed Unlock's window both start now.
        let clock = WidgetDispatchClock()
        guard !scope.isEmpty, !revision.isEmpty, !entityID.isEmpty, let store = HaConfigStore.store,
              LockAction(rawValue: action) != nil else { return }
        _ = try store.expireAlarmOperation()
        let awake = CpProcessAwake(reason: "Lock command")
        // Write the pending step, then hand the step (its live read, its one call, its wait) to its own task. A lock's call blocks
        // until the lock has acted, so the action's stay has its own limit. A second tap while the first runs is refused (one send).
        guard let started = try store.beginAlarmOperation(expectedScope: scope, expectedRevision: revision,
                entityID: entityID, action: action, jammedRetry: jammedRetry), let config = started.config,
              let operation = started.alarmOperation else {
            awake.end()
            let context = HaConfigStore.context()
            if (action == LockAction.unlock.rawValue ? context?.lockHold : context?.relockHold)?.holds(at: .now) == true {
                StepTiming.mark("key.double-tap", action)   // held, nothing sent
            }
            return
        }
        StepTiming.mark("pending.written", operation.id)
        await MainActor.run { RefreshSignal.shared.bump() }     // the app's own card; the widget is drawn when this returns
        await alarmStepPerform(endWait: lockEndWait, handedOff: { task in awake.onExpiry { task.cancel() } }, step: { signals in
            let isCurrent: @Sendable () -> Bool = {
                guard let current = HaConfigStore.context(), current.scope == scope,
                      current.alarmRevision == started.alarmRevision, haSameConnection(current.config, config),
                      current.config?.lockId == config.lockId,
                      let active = current.alarmOperation, active.id == operation.id, active.pending,
                      Date().timeIntervalSince(active.startedAt) <= 90 else { return false }
                return true
            }
            let client = HaClient(config)
            let isRepeated = await run(store: store, scope: scope, operation: operation, client: client, config: config,
                                       isCurrent: isCurrent, clock: clock, signals: signals)
            await lookAfterDisarm(operation, isRepeated: isRepeated, scope: scope, client: client, config: config, store: store)
            awake.end()
        })
        StepTiming.mark("intent.return", operation.id)
    }

    /// Returns whether Safety alerts repeated the Lock: then that has told how it ended.
    private static func run(store: HaStateStore, scope: String, operation: AlarmOperation, client: HaClient,
                            config: HaConfig, isCurrent: @escaping @Sendable () -> Bool, clock: WidgetDispatchClock,
                            signals: AlarmStepSignals) async -> Bool {
        let id = operation.id, entityID = operation.entityID
        let seen = StepStateSeen()
        let result: LockStepResult
        do {
            result = try await runLockStep(entityID: entityID, action: operation.action, startedAt: operation.startedAt,
                jammedRetry: operation.jammedRetry == true, isCurrent: isCurrent,
                // The dispatch deadline and the jammed Unlock window: the store's, at send time.
                claimDispatch: { preflight in
                    clock.claimed(try store.claimLockStepDispatch(expectedScope: scope, operationID: id,
                        preflightEnded: preflight, monotonicAge: clock.monotonicAge), preflight: preflight, id: id)
                },
                read: {
                    let read = await fetchHaStateReadings(config, ids: [entityID]) { id in
                        let json = try await client.stateJson(id)
                        guard AlarmState.fromJson(json)?.entityID == id else { throw HaError("Couldn't read the selected device") }
                        return json
                    }
                    if let message = read.errors[entityID] { throw HaError(message) }
                    guard let value = read.readings[entityID] else { throw HaError("Couldn't read the selected device") }
                    return value
                },
                send: { command in
                    // Final origin check before this sole service call; never resolves a new selection.
                    guard isCurrent() else { throw HaError("Configuration changed · Refresh to check") }
                    StepTiming.mark("ha.call", id)
                    do {
                        try await client.callService(domain: command.domain, service: command.service,
                            entityId: command.entityID, isAuthorized: {
                                guard isCurrent(), clock.inTime(id: id) else { return false }
                                signals.handedOver()
                                return true
                            })
                    } catch where clock.expiredAtBoundary {
                        throw WidgetNotSent()   // stopped at its dispatch boundary: "Lock wasn't sent" (N3)
                    }
                },
                sent: { StepTiming.mark("ha.answered", id) },
                deliveryUnknown: {
                    StepTiming.mark("ha.unknown", id)
                    record { try store.markLockSendUncertain(expectedScope: scope, operationID: id); return nil }
                    // A Lock of unknown delivery: "Can't confirm" is scheduled for its bound now, with
                    // the system, and cancelled or replaced once a reading after the send decides it.
                    LockConfirmSafety.schedule(operation, name: lockName(config))
                },
                observe: { reading in
                    _ = try store.observeAlarmOperation(expectedScope: scope, operationID: id, reading: reading)
                    // A new state from HA (locking, jammed) redraws the step, so its deadline entry
                    // is drawn from it even if this wait ends with the extension.
                    if await seen.changed(alarmObservation(reading, entityID: entityID)?.state) { await notify() }
                },
                sleep: { try await Task.sleep(for: .seconds($0)) })
        } catch is CancellationError {
            // iOS took the time back: the step stays pending for its deadline entry and the next
            // reload's check to settle.
            return false
        } catch {
            // After its one send, an error mid-wait is no answer (Check again), never a retry.
            let snapshot: HaStoreSnapshot?
            do { snapshot = try store.snapshot() } catch { snapshot = nil }
            let sent = snapshot?.alarmOperation.map { $0.id == id && $0.dispatchedAt != nil } ?? true
            if sent {
                record { try store.finishLockStep(expectedScope: scope, operationID: id, outcome: .noAnswer, heldSince: nil) }
            } else {
                record { try store.finishAlarmOperation(expectedScope: scope, operationID: id, error: friendlyError(error)) }
            }
            signals.ended()
            await notify()
            return false
        }
        defer { LockConfirmSafety.settle(store: store, scope: scope, name: lockName(config)) }
        switch result {
        case .confirmed:
            LockConfirmSafety.cancel(id)
            let isWritten = record { try store.finishLockStep(expectedScope: scope, operationID: id, outcome: nil, heldSince: nil) }
            signals.ended()
            if isWritten { note(operation) }        // the card's own reading has noted an end that it wrote
        case .held(let outcome, let baseline, let uncertain):
            record { try store.finishLockStep(expectedScope: scope, operationID: id, outcome: outcome, heldSince: baseline) }
            signals.ended()
            // The card shows its held line first; Safety alerts' retry (Lock only, never after a
            // send of unknown delivery) comes after it.
            await notify()
            guard !uncertain, await safetyRetry(outcome, operation: operation, scope: scope, client: client,
                                                config: config, store: store) else { return false }
            await notify()   // its result, HA's honest state ("Locked" when it went through)
            return true
        case .obsolete:
            record { try store.finishAlarmOperation(expectedScope: scope, operationID: id,
                                                    error: "Update interrupted · Refresh to check") }
        case .rejected:
            record { try store.finishAlarmOperation(expectedScope: scope, operationID: id,
                                                    error: "Action no longer available · Refresh to check") }
        }
        signals.ended()
        await notify()
        return false
    }

    /// After a Disarm took the card over from a Lock or Unlock that had left: one look at the door, no command (`lockAfterDisarm`), and a
    /// card with what it says; iOS may bring that card later. Safety alerts also tell a door that stayed open (`lockAfterDisarmMessage`).
    private static func lookAfterDisarm(_ operation: AlarmOperation, isRepeated: Bool, scope: String, client: HaClient, config: HaConfig,
                                        store: HaStateStore) async {
        let entityID = operation.entityID
        do {
            let end = try await lockAfterDisarm(operation, left: { try store.snapshot().lockRetryLeft },
                read: { HaStateReading(entityID: entityID, json: try await client.stateJson(entityID), checkedAt: .now) },
                keep: { _ = try store.merge([entityID: $0], expectedScope: scope, checkedAt: $0.checkedAt) },
                notKept: { logger.error("the door's state after a Disarm wasn't stored: \($0.localizedDescription, privacy: .public)") },
                sleep: { try await Task.sleep(for: .seconds($0)) })
            guard let end else { return }
            await notify()
            guard let message = lockAfterDisarmMessage(end, of: operation, isRepeated: isRepeated, safetyAlerts: HouseFeaturesStore.safetyEnabled)
            else { return }
            LockConfirmSafety.cancel(operation.id)      // decided now: only one of the two messages
            switch message {
            case .nothing: break
            case .wontLock: postWontLock(entityID)
            case .cantConfirm:
                HouseNotify.postImmediate(id: LockSafetyText.cantConfirmID(operation.id), title: LockSafetyText.cantConfirm(lockName(config)),
                                          body: LockSafetyText.cantConfirmBody)
            }
        } catch is CancellationError {
            // iOS took the time back.
        } catch {
            logger.error("lock not looked at after a Disarm: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func postWontLock(_ entityID: String) {
        let name = entityID.dropFirst("lock.".count).replacingOccurrences(of: "_", with: " ").capitalized
        HouseNotify.postImmediate(id: "safety-\(entityID)-\(LockAction.lock.rawValue)", title: "\(name) won't lock", body: "Tap to check")
    }

    /// Safety alerts (an automation, ruling F-59): after the card's Lock step ended in a definite
    /// failure, the background retry runs as it did before the steps (`lockSafetyRetry`), never
    /// beside the step and never for Unlock. It stops if a newer card command took over.
    /// The store marks the held step `retrying` first (the card reads "Still locking" and takes no
    /// tap but a Disarm), claims each of the retry's sends under its lock, and ends the mark when it is done.
    private static func safetyRetry(_ outcome: WidgetHeldOutcome, operation: AlarmOperation, scope: String,
                                    client: HaClient, config: HaConfig, store: HaStateStore) async -> Bool {
        let entityID = operation.entityID, action = operation.action, id = operation.id
        guard lockSafetyRetryApplies(action: action, outcome: outcome, enabled: HouseFeaturesStore.safetyEnabled) else {
            return false
        }
        let began: Bool
        let picture = LockRetryPicture(began: .now)
        do { began = try store.beginLockSafetyRetry(expectedScope: scope, operationID: id) } catch {
            logger.error("lock safety retry store write failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
        guard began else { return false }
        await notify()   // "Still locking" while the retry runs, and only Disarm works
        let sameDoor: @Sendable () -> HaStoreSnapshot? = {
            guard let current = HaConfigStore.context(), current.scope == scope,
                  haSameConnection(current.config, config), current.config?.lockId == entityID,
                  Date().timeIntervalSince(operation.startedAt) <= 120 else { return nil }
            return current
        }
        let stillOurs: @Sendable () -> Bool = { sameDoor()?.alarmOperation?.id == id }
        let read: @Sendable () async throws -> HaStateReading = {
            let json = try await client.stateJson(entityID)
            return HaStateReading(entityID: entityID, json: json, checkedAt: .now)
        }
        let locked = LockedFlag()
        // A retry send whose delivery is unknown ends the retries: no second send follows it.
        let unknown = LockedFlag()
        let ran = await lockSafetyRetry(action: action, outcome: outcome, enabled: HouseFeaturesStore.safetyEnabled,
            execute: {
                guard !unknown.value else { return }
                // Each attempt is a sign of life (the card stays the retry's, R1) and has its own
                // dispatch window (N5), as automations do per step.
                do { try store.touchLockSafetyRetry(expectedScope: scope, operationID: id) } catch {
                    logger.error("lock safety retry store write failed: \(error.localizedDescription, privacy: .public)")
                }
                if stillOurs(), await picture.outlived(bySignAt: .now) { await notify() }
                let attempt = WidgetDispatchClock()
                _ = try await executeAlarmAction(entityID: entityID, action: action, isCurrent: stillOurs, read: read,
                    send: { command in
                        attempt.preflight(ended: .now)
                        // Each retry send, claimed under the store's lock: still this step's retry.
                        guard stillOurs(), attempt.inTime(id: id),
                              try store.claimLockSafetyRetrySend(expectedScope: scope, operationID: id) else {
                            throw WidgetNotSent()
                        }
                        let claimed = Date.now
                        let redrawIfNeeded: @Sendable () async -> Void = {      // only after the call, so a redraw never holds the Lock up
                            if stillOurs(), await picture.outlived(bySignAt: claimed) { await notify() }
                        }
                        do {
                            try await widgetSendClassifying({
                                try await client.callService(domain: command.domain, service: command.service,
                                    entityId: command.entityID, isAuthorized: { stillOurs() && attempt.inTime(id: id) })
                            }, unknown: { unknown.set() })
                        } catch {
                            await redrawIfNeeded()
                            throw error
                        }
                        await redrawIfNeeded()
                    },
                    wait: { try await Task.sleep(for: .seconds(2)) }, confirmationAttempts: 1)
            },
            verify: {
                let done = try alarmObservation(await read(), entityID: entityID)?.state == LockAction.lock.target
                if done { locked.set() }
                return done
            },
            onFinalFailure: {
                guard sameDoor()?.tellsLockFailure(id) == true else { return }
                postWontLock(entityID)
            })
        record { try store.endLockSafetyRetry(expectedScope: scope, operationID: id, locked: locked.value); return nil }
        return ran
    }
}

/// The lock's own name for its notices ("Front Door"), else one made from its entity id.
func lockName(_ config: HaConfig) -> String {
    let name = config.lockName.trimmingCharacters(in: .whitespaces)
    if !name.isEmpty { return name }
    return config.lockId.dropFirst("lock.".count).replacingOccurrences(of: "_", with: " ").capitalized
}

/// A Lock's "Can't confirm" notice (roadmap "Can't confirm notices"): scheduled at its bound when
/// the send's delivery is unknown, cancelled by a reading after the send that finds it locked,
/// replaced by "<name> didn't lock · Try again" when one finds it not locked. Safety alerts only.
enum LockConfirmSafety {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "LockConfirmSafety")

    static func schedule(_ operation: AlarmOperation, name: String) {
        guard HouseFeaturesStore.safetyEnabled, let at = lockConfirmFollowUpAt(operation) else { return }
        HouseNotify.schedule(id: LockSafetyText.cantConfirmID(operation.id), title: LockSafetyText.cantConfirm(name),
                             body: LockSafetyText.cantConfirmBody, after: at.timeIntervalSinceNow)
    }

    static func cancel(_ operationID: String) { HouseNotify.cancel(ids: [LockSafetyText.cantConfirmID(operationID)]) }

    /// Decides the deferred notice once from the newest reading kept after the send (the step's
    /// own last read, or the widget's later one).
    static func settle(store: HaStateStore, scope: String, name: String) {
        do {
            let context = try store.snapshot()
            guard let operation = context.alarmOperation, let decided = try store.settleLockConfirmFollowUp(
                expectedScope: scope, operationID: operation.id, reading: context.readings[operation.entityID]) else { return }
            cancel(operation.id)
            if decided.1 == .didntLock, HouseFeaturesStore.safetyEnabled {
                HouseNotify.postImmediate(id: LockSafetyText.didntLockID, title: LockSafetyText.didntLock(name),
                                          body: LockSafetyText.didntLockBody)
            }
        } catch {
            logger.error("lock confirm follow-up store write failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// Whether the Safety retry's check found the lock locked.
final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var locked = false
    var value: Bool { lock.withLock { locked } }
    func set() { lock.withLock { locked = true } }
}

/// The last state a step's own wait saw from HA: true when a reading brings a new one (the first
/// reading only sets it).
actor StepStateSeen {
    private var last: String?
    private var started = false

    func changed(_ state: String?) -> Bool {
        guard let state else { return false }
        defer { last = state; started = true }
        return started && state != last
    }
}
