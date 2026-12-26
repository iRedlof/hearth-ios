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
        try await WidgetChange.perform(kind: LockStepRuntime.kind) { try await change() }
    }

    private func change() async throws -> some IntentResult {
        guard !scope.isEmpty, !operation.isEmpty, let store = HaConfigStore.store else { return .result() }
        AlarmLiveSnapshot.noteTap(in: .door, at: .now)
        _ = try store.recheckLockOperation(expectedScope: scope, operationID: operation)
        RefreshTurnsStore.bump(kind: LockStepRuntime.kind)
        await MainActor.run { RefreshSignal.shared.bump() }
        return .result()
    }
}

/// The front door's Lock / Unlock from the Alarm card (roadmap "Lock failure copy"). As the garage
/// (`DoorActionRuntime`), the intent returns once Home Assistant has the command, so its free
/// completion reload draws "Locking…" with the ring at once; the step's own wait runs on in this
/// process to HA's answer and settles it with one reload. Unlock reaches here only through
/// `AlarmGatedIntent` (device authentication), its Try again included.
enum LockStepRuntime {
    static let kind = "com.rohit.hearth.alarm"
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "LockStep")

    private static func record(_ write: () throws -> HaStoreSnapshot?) {
        do { _ = try write() } catch {
            logger.error("lock step store write failed: \(error.localizedDescription, privacy: .public)")
        }
    }

    private static func notify() async {
        WidgetReloads.changed(kind: kind)
        await MainActor.run { RefreshSignal.shared.bump() }
    }

    static func perform(scope: String, revision: String, entityID: String, action: String,
                        jammedRetry: Bool) async throws {
        StepTiming.mark("intent.start")
        let tappedAt = Date.now
        // After device auth (a gated Unlock reaches here only once iOS has authenticated): the
        // dispatch clock and a jammed Unlock's window both start now.
        let clock = WidgetDispatchClock()
        guard !scope.isEmpty, !revision.isEmpty, !entityID.isEmpty, let store = HaConfigStore.store,
              LockAction(rawValue: action) != nil else { return }
        let lastTap = AlarmLiveSnapshot.noteTap(in: .door, at: tappedAt)
        _ = try store.expireAlarmOperation()
        let awake = CpProcessAwake(reason: "Lock command")
        // Write the pending step, hand the step (its live read, its one call, its wait) to its
        // own task, return. A lock's call blocks until the lock has acted, so it must never sit
        // between the tap and the ring. A second tap while the first runs is refused (one send).
        let begun = try widgetStepPerform(begin: { () throws -> (HaStoreSnapshot, AlarmOperation, HaConfig)? in
            guard let started = try store.beginAlarmOperation(expectedScope: scope, expectedRevision: revision,
                    entityID: entityID, action: action, jammedRetry: jammedRetry, tappedAt: tappedAt, lastTap: lastTap), let config = started.config,
                  let operation = started.alarmOperation else { return nil }
            if operation.stepAction == .unlock { LockSafety.notifier.replaced() }   // a new Lock leaves an earlier one's alert (QA-492)
            StepTiming.mark("pending.written", operation.id)
            return (started, operation, config)
        }, step: { begun in
            let (started, operation, config) = begun
            let isCurrent: @Sendable () -> Bool = {
                guard let current = HaConfigStore.context(), current.scope == scope,
                      current.alarmRevision == started.alarmRevision, haSameConnection(current.config, config),
                      current.config?.lockId == config.lockId,
                      let active = current.alarmOperation, active.id == operation.id, active.pending,
                      Date().timeIntervalSince(active.startedAt) <= 90 else { return false }
                return true
            }
            await run(store: store, scope: scope, operation: operation, client: HaClient(config), config: config,
                      isCurrent: isCurrent, clock: clock)
            awake.end()
        }, handedOff: { task in awake.onExpiry { task.cancel() } })
        guard let begun else {
            awake.end()
            _ = AlarmLiveSnapshot.refusedAsNew(action, in: .door, tapped: tappedAt, lastTap: lastTap)
            return
        }
        StepTiming.mark("intent.return", begun.1.id)
    }

    private static func run(store: HaStateStore, scope: String, operation: AlarmOperation, client: HaClient,
                            config: HaConfig, isCurrent: @escaping @Sendable () -> Bool, clock: WidgetDispatchClock) async {
        let id = operation.id, entityID = operation.entityID
        let seen = StepStateSeen()
        // "Couldn't confirm" is with iOS before anything is sent, so a Lock that iOS ends is still told (QA-234).
        // It never holds the Lock up for long, and never stops it.
        await waitAtMost(LockSafetyText.scheduleLimit) {
            await LockSafety.notifier.begin(operation, name: lockName(config), scope: scope, store: store)
        }
        let ended: @Sendable (LockSafetyEnding) -> Void = { LockSafety.notifier.ended($0, operation, scope: scope, store: store) }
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
                            entityId: command.entityID, isAuthorized: { isCurrent() && clock.inTime(id: id) })
                    } catch where clock.expiredAtBoundary {
                        throw WidgetNotSent()   // stopped at its dispatch boundary: "Lock wasn't sent" (N3)
                    }
                },
                sent: { StepTiming.mark("ha.answered", id) },
                deliveryUnknown: {
                    StepTiming.mark("ha.unknown", id)
                    record { try store.markLockSendUncertain(expectedScope: scope, operationID: id); return nil }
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
            // reload's check to settle. So does its alert.
            return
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
            ended(.unknown)   // goes if nothing was sent
            await notify()
            return
        }
        switch result {
        case .confirmed:
            ended(.locked)
            record { try store.finishLockStep(expectedScope: scope, operationID: id, outcome: nil, heldSince: nil) }
            ActionHistoryStore.record(ActionHistoryRecord(timestamp: .now, entityIDs: [entityID],
                                                          sourceKey: "alarm.\(operation.action)"), now: .now)
        case .held(let outcome, let baseline, let uncertain):
            record { try store.finishLockStep(expectedScope: scope, operationID: id, outcome: outcome, heldSince: baseline) }
            // The card shows its held line first; Safety alerts' retry (Lock only, never after a
            // send of unknown delivery) comes after it.
            await notify()
            guard !uncertain, outcome != .notSent else {
                ended(outcome == .notSent ? .notSent : .unknown)
                return
            }
            if await safetyRetry(outcome, operation: operation, scope: scope, client: client,
                                 config: config, store: store) {
                await notify()   // its result, HA's honest state ("Locked" when it went through)
            } else {
                ended(.unknown)
            }
            return
        case .obsolete:
            record { try store.finishAlarmOperation(expectedScope: scope, operationID: id,
                                                    error: "Update interrupted · Refresh to check") }
            // Its alert stays: the card doesn't say whether it was sent.
        case .rejected:
            record { try store.finishAlarmOperation(expectedScope: scope, operationID: id,
                                                    error: "Action no longer available · Refresh to check") }
            ended(.notSent)
        }
        await notify()
    }

    /// Safety alerts (an automation, ruling F-59): after the card's Lock step ended in a definite
    /// failure, the background retry runs as it did before the steps (`lockSafetyRetry`), never
    /// beside the step and never for Unlock. It stops if a newer card command took over.
    /// The store marks the held step `retrying` first (the card reads "Still locking" and refuses
    /// taps), claims each of the retry's sends under its lock, and ends the mark when it is done.
    private static func safetyRetry(_ outcome: WidgetHeldOutcome, operation: AlarmOperation, scope: String,
                                    client: HaClient, config: HaConfig, store: HaStateStore) async -> Bool {
        let entityID = operation.entityID, action = operation.action, id = operation.id
        guard lockSafetyRetryApplies(action: action, outcome: outcome, enabled: HouseFeaturesStore.safetyEnabled) else {
            return false
        }
        let began: Bool
        do { began = try store.beginLockSafetyRetry(expectedScope: scope, operationID: id) } catch {
            logger.error("lock safety retry store write failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
        guard began else { return false }
        await waitAtMost(LockSafetyText.scheduleLimit) {
            await LockSafety.notifier.repeats(operation, name: lockName(config), scope: scope, store: store)
        }
        await notify()   // "Still locking", taps refused, while the retry runs (at most 20 s)
        let stillOurs: @Sendable () -> Bool = {
            guard let current = HaConfigStore.context(), current.scope == scope,
                  haSameConnection(current.config, config), current.config?.lockId == entityID,
                  current.alarmOperation?.id == operation.id else { return false }
            return Date().timeIntervalSince(operation.startedAt) <= 120
        }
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
                let attempt = WidgetDispatchClock()
                _ = try await executeAlarmAction(entityID: entityID, action: action, isCurrent: stillOurs, read: read,
                    send: { command in
                        attempt.preflight(ended: .now)
                        // Its alert moves first, so a kill from here on is told too.
                        await waitAtMost(LockSafetyText.scheduleLimit) {
                            await LockSafety.notifier.sends(operation, scope: scope, store: store)
                        }
                        // Each retry send, claimed under the store's lock: still this step's retry.
                        guard stillOurs(), HouseFeaturesStore.safetyEnabled, attempt.inTime(id: id),
                              try store.claimLockSafetyRetrySend(expectedScope: scope, operationID: id) else {
                            throw WidgetNotSent()
                        }
                        try await widgetSendClassifying({
                            try await client.callService(domain: command.domain, service: command.service,
                                entityId: command.entityID, isAuthorized: { stillOurs() && HouseFeaturesStore.safetyEnabled && attempt.inTime(id: id) })
                        }, unknown: { unknown.set() })
                    },
                    wait: { try await Task.sleep(for: .seconds(2)) }, confirmationAttempts: 1)
            },
            verify: {
                let done = try alarmObservation(await read(), entityID: entityID)?.state == LockAction.lock.target
                if done { locked.set() }
                return done
            },
            onFinalFailure: {
                guard stillOurs() else { return }
                LockSafety.notifier.ended(.wontLock, operation, scope: scope, store: store)
            })
        LockSafety.notifier.ended(locked.value ? .locked : .unknown, operation, scope: scope, store: store)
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
