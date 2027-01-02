import Foundation
import os
import HearthKit

enum AlarmLiveSnapshot {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "AlarmAction")

    static func fetch(now: Date = .now) async -> AlarmSnapshot {
        // A step whose own wait may have ended with the extension: one read-only check first, so a
        // fresh reading (taken after its send) settles it before the store's expiry could (#222
        // review I1). Never on the tap's own completion reload, which must draw the ring at once.
        if let raw = HaConfigStore.context(), raw.alarmOperation?.pending == true || garageCommandPending(raw) {
            _ = await settleStep(raw, now: now)
            await settleAlarm(raw, now: now)
        }
        guard let context = try? HaConfigStore.alarmContext(now: now) else { return storageUnavailable(now: now) }
        if let store = HaConfigStore.store {
            GarageCloseSafety.postOwedAlert(store: store, scope: context.scope)
            if let config = context.config { LockConfirmSafety.settle(store: store, scope: context.scope, name: lockName(config)) }
        }
        // While one of the card's own commands is in flight, only that command's validated replies
        // update the card; an ordinary refresh waits for it (the Doors card did the same).
        if context.alarmOperation?.pending == true || garageCommandPending(context) {
            return alarmStoredSnapshot(context, now: now)
        }
        let result = await alarmReadingsForCard(context, now: now)
        do {
            guard let store = HaConfigStore.store,
                  let merged = try store.merge(result.readings, expectedScope: context.scope,
                    expectedAlarmRevision: context.alarmRevision, failures: result.errors, checkedAt: now),
                  context.config?.entityId == merged.config?.entityId,
                  context.config?.lockId == merged.config?.lockId,
                  context.config.flatMap(garageSelectedID) == merged.config.flatMap(garageSelectedID) else {
                return cached(now: now, error: "Configuration changed · Refresh to check")
            }
            // "No answer from the alarm" goes once this reading, asked for after its send, shows what was asked for.
            if let operation = merged.alarmOperation, result.errors[operation.entityID] == nil,
               let reading = result.readings[operation.entityID] {
                _ = try store.settleAlarmStep(expectedScope: merged.scope, operationID: operation.id, reading: reading, requestedAt: now)
            }
            // Only a reading that came now: after a failed one the kept one may be from before a Disarm.
            if let id = merged.config?.entityId, result.errors[id] == nil, let reading = result.readings[id] {
                await ArmNotices.keeper.settle(store)
                GoodnightStore.alarmRead(reading, entityID: id)
            } else {
                ArmNotices.keeper.clean(store)
            }
            GoodnightStore.doorsRead(result.readings.filter { result.errors[$0.key] == nil })
            // A Lock's deferred "Can't confirm", decided by this fresh reading if it answers.
            if let config = merged.config { LockConfirmSafety.settle(store: store, scope: merged.scope, name: lockName(config)) }
            return alarmStoredSnapshot(closeFollowUp(HaConfigStore.context() ?? merged, now: now), now: now)
        } catch { return cached(now: now, error: "Can't save readings · Refresh to retry") }
    }

    /// The card's entries from `now` while one of its steps runs or is held, each drawn from the
    /// same record at its own date (`alarmProgressTimeline`), and when to read again.
    static func progressEntries(after snapshot: AlarmSnapshot, now: Date = .now) -> (entries: [(Date, AlarmSnapshot)], reloadAt: Date?) {
        guard let context = HaConfigStore.context() else { return ([(now, snapshot)], nil) }
        let handed = max(now, .now)     // `now` is from before the read
        var cards = alarmWidgetCards(snapshot, context, now: now, handedOver: handed)
        do {
            let holds = try HaConfigStore.store?.noteAlarmKeys(cards, now: handed) ?? AlarmKeyHolds()
            cards = alarmWidgetCards(snapshot, context, holds: holds, now: now, handedOver: handed)
        } catch { logger.error("Alarm keys not kept: \(error.localizedDescription, privacy: .public)") }
        return (cards.map { ($0.at, $0.card) }, alarmProgressTimeline(context, now: now).reloadAt)
    }

    /// A garage Close's deferred safety follow-up, from this read when the extension's own ended.
    private static func closeFollowUp(_ context: HaStoreSnapshot, now: Date) -> HaStoreSnapshot {
        guard let store = HaConfigStore.store, let operation = context.doorOperation,
              let result = garageCloseFollowUp(operation, reading: context.readings[operation.entityID], now: now),
              result != .waiting,
              GarageCloseSafety.apply(result, store: store, scope: context.scope, operationID: operation.id,
                                      reading: context.readings[operation.entityID], reload: false),
              let settled = HaConfigStore.context() else { return context }
        return settled
    }

    /// A step younger than this is its own tap's completion reload: drawn from the record at once.
    private static let settleAfter: TimeInterval = 5

    private static func settleStep(_ context: HaStoreSnapshot, now: Date) async -> HaStoreSnapshot? {
        guard let store = HaConfigStore.store, let config = context.config else { return nil }
        let client = HaClient(config)
        do {
            if let door = context.doorOperation, door.pending, door.stepAction != nil,
               now.timeIntervalSince(door.startedAt) >= settleAfter {
                let entityID = door.entityID
                guard let json = try await garageStateForRunningStep(door, now: now, settleAfter: settleAfter,
                                                                     read: { try await client.stateJson(entityID) }) else { return nil }
                let settled = try store.settleGarageStep(expectedScope: context.scope, operationID: door.id,
                    reading: HaStateReading(entityID: door.entityID, json: json, checkedAt: .now), now: now)
                // A Close confirmed by this read: its bound's scheduled alert goes.
                if let ended = settled?.doorOperation, ended.id == door.id, !ended.pending, ended.outcome == nil {
                    GarageCloseSafety.cancelUnconfirmed(door.id)
                }
                return settled
            }
            if let lock = context.alarmOperation, lock.pending, lock.stepAction != nil {
                let entityID = lock.entityID
                guard let json = try await lockStateForRunningStep(lock, now: now, settleAfter: settleAfter,
                                                                   read: { try await client.stateJson(entityID) }) else { return nil }
                let settled = try store.settleLockStep(expectedScope: context.scope, operationID: lock.id,
                    reading: HaStateReading(entityID: entityID, json: json, checkedAt: .now), now: now)
                // Done by this reading: what the step itself would have noted.
                if let settled, settled.alarmOperation == nil {
                    LockConfirmSafety.cancel(lock.id)
                    LockStepRuntime.note(lock)
                }
                return settled
            }
        } catch {
            // Unreachable now: the step's deadline entry and the store's expiry still end it.
            return nil
        }
        return nil
    }

    /// The same for a pending Arm or Disarm: iOS may have stopped the task that looks for its answer. Once its request has left
    /// also right after the tap: the card at the action's return is the only one iOS draws for sure.
    private static func settleAlarm(_ context: HaStoreSnapshot, now: Date) async {
        guard let store = HaConfigStore.store, let config = context.config, let operation = context.alarmOperation,
              operation.pending, operation.stepAction == nil else { return }
        let requestedAt = Date.now, client = HaClient(config), entityID = operation.entityID
        do {
            guard let json = try await alarmStateForRunningStep(operation, now: now, settleAfter: settleAfter,
                                                                read: { try await client.stateJson(entityID) }) else { return }
            let ended = try store.settleAlarmStep(expectedScope: context.scope, operationID: operation.id,
                reading: HaStateReading(entityID: operation.entityID, json: json, checkedAt: .now), requestedAt: requestedAt)
            if ended != nil {
                if let action = AlarmAction(rawValue: operation.action), let state = AlarmState.fromJson(json)?.state,
                   state == action.target || (action.isArm && state == "arming") {
                    AlarmActionRuntime.note(operation)
                }
                await ArmNotices.keeper.settle(store)
            }
        } catch {
            // Unreachable now: the next reading or the record's limit ends it.
            logger.notice("Alarm step not settled: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// When the alarm's stored reading was checked.
    static func lastCheck() -> Date? {
        guard let context = HaConfigStore.context(), let config = context.config else { return nil }
        return context.readings[config.entityId]?.checkedAt
    }

    /// Returns when none of the card's own steps runs any more (`fetch` asks nothing meanwhile). The
    /// step may run in the widget's process, so the shared store is looked at, never the house; the
    /// store itself ends a step nothing settled. The very record that showed none is returned, so a
    /// command begun just after it counts as newer (`HomeAlarmReads.readsAgain`).
    static func stepsEnded() async -> AlarmStepLook {
        await alarmStepsEnded(look: {
            guard let context = try? HaConfigStore.alarmContext() else { return .unreadable }
            return context.alarmOperation?.pending == true || garageCommandPending(context) ? .running : .ended(context)
        }, sleep: { try await Task.sleep(for: .seconds(1)) })
    }

    /// The last known alarm while a new read runs, never as current.
    static func awaitingRead(now: Date = .now) -> AlarmSnapshot {
        guard let context = HaConfigStore.context() else { return storageUnavailable(now: now) }
        return alarmAwaitingRead(context, now: now)
    }

    static func currentFeedback(_ snapshot: AlarmSnapshot, now: Date = .now) -> AlarmSnapshot {
        guard let context = try? HaConfigStore.alarmContext(now: now) else { return storageUnavailable(now: now) }
        return alarmCurrentFeedback(snapshot, context: context, now: now)
    }
    private static func garageCommandPending(_ context: HaStoreSnapshot) -> Bool {
        guard let operation = context.doorOperation, operation.pending else { return false }
        return operation.entityID == context.config.flatMap(garageSelectedID)
    }
    private static func cached(now: Date, error: String) -> AlarmSnapshot {
        guard let context = HaConfigStore.context() else { return storageUnavailable(now: now) }
        return alarmStoredSnapshot(context, now: now, transientError: error)
    }
    private static func storageUnavailable(now: Date) -> AlarmSnapshot {
        var result = AlarmFetchResult(setup: true).snapshot(now: now)
        result.stateWord = "Can't read settings"
        result.detail = "Reopen Hearth"
        result.error = "Shared storage is unavailable. Please reopen Hearth."
        return result
    }
}
