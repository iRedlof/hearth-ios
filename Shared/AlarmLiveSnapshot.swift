import Foundation
import HearthKit
import os

enum AlarmLiveSnapshot {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "AlarmCard")

    static func fetch(now: Date = .now) async -> AlarmSnapshot {
        // A step whose own wait may have ended with the extension: one read-only check first, so a
        // fresh reading (taken after its send) settles it before the store's expiry could (#222
        // review I1). Never on the tap's own completion reload, which must draw the ring at once.
        if let raw = HaConfigStore.context(), raw.alarmOperation?.pending == true || garageCommandPending(raw) {
            _ = await settleStep(raw, now: now)
        }
        guard let context = try? HaConfigStore.alarmContext(now: now) else { return storageUnavailable(now: now) }
        if let store = HaConfigStore.store {
            GarageCloseSafety.postOwedAlert(store: store, scope: context.scope)
            if let config = context.config { await LockSafety.notifier.settle(context.readings[config.lockId], scope: context.scope, store: store) }
        }
        // While one of the card's own commands is in flight, only that command's validated replies
        // update the card; an ordinary refresh waits for it (the Doors card did the same). What a "Check
        // again" there asked for is read all the same, and nothing else (QA-593).
        let running = context.alarmOperation?.pending == true || garageCommandPending(context)
        let asked = running ? alarmAskedMeanwhile(context, now: now, settleAfter: settleAfter) : nil
        if asked?.isEmpty == true { return alarmStoredSnapshot(context, now: now) }
        let result = await fetchAlarmReadings(context.config, previous: context.readings, now: now, only: asked)
        do {
            guard let store = HaConfigStore.store,
                  let merged = try store.merge(result.readings, expectedScope: context.scope,
                    expectedAlarmRevision: context.alarmRevision, failures: result.errors, checkedAt: now),
                  context.config?.entityId == merged.config?.entityId,
                  context.config?.lockId == merged.config?.lockId,
                  context.config.flatMap(garageSelectedID) == merged.config.flatMap(garageSelectedID) else {
                return cached(now: now, error: "Configuration changed · Refresh to check")
            }
            // A Lock's or an Arm's owed alert, decided by this fresh reading if it answers.
            if let config = merged.config { await LockSafety.notifier.settle(merged.readings[config.lockId], scope: merged.scope, store: store) }
            if let config = merged.config { await ArmSafety.notifier.settle(merged.readings[config.entityId], scope: merged.scope, store: store) }
            await GoodnightShared.settle(merged)
            return alarmStoredSnapshot(closeFollowUp(HaConfigStore.context() ?? merged, now: now), now: now)
        } catch { return cached(now: now, error: "Can't save readings · Refresh to retry") }
    }

    /// The card's entries from `now` while one of its steps runs or is held, each drawn from the
    /// same record at its own date (`alarmProgressTimeline`), and when to read again.
    /// `handedOver`: now, after the read that began at `now`.
    static func progressEntries(after snapshot: AlarmSnapshot, now: Date = .now, handedOver: Date = .now) -> (entries: [(Date, AlarmSnapshot)], reloadAt: Date?) {
        guard let context = HaConfigStore.context() else { return ([(now, snapshot)], nil) }
        let timeline = alarmProgressTimeline(context, now: now)
        return (alarmWidgetCards(snapshot, context, now: now, handedOver: handedOver).map { ($0.at, $0.card) }, timeline.reloadAt)
    }

    /// This timeline is about to be drawn: a key that takes another's place waits a second (`AlarmDrawnKeys`).
    static func noteKeys(_ cards: [(at: Date, card: AlarmSnapshot)]) {
        guard let store = HaConfigStore.store else { return }
        do { try store.noteAlarmKeys(cards) } catch {
            logger.error("Keys' drawing time not kept: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// A key in `place` was tapped: kept for the next tap there. When the one before it was; nil: not known,
    /// a failed write too, and then Disarm and Stop go through. `checks`: "Check again", after which Arm is held (QA-532).
    @discardableResult
    static func noteTap(in place: AlarmKeyPlace, at tapped: Date, checks: Bool = false) -> Date? {
        guard let store = HaConfigStore.store else { return nil }
        do { return try store.noteAlarmTap(in: place, at: tapped, checks: checks) } catch {
            logger.error("Tap's time not kept: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    /// The store refused this tap because its key had only just appeared: nothing is sent and the card
    /// stays as it is. Logged, so a tap test can tell it from a tap on the old key.
    static func refusedAsNew(_ action: String, in place: AlarmKeyPlace, tapped: Date, lastTap: Date?) -> Bool {
        guard let context = HaConfigStore.context(),
              context.drawnKeys?.refuses(action, in: place, tapped: tapped, lastTap: lastTap,
                                         goingOff: alarmGoingOff(context.config.flatMap { context.readings[$0.entityId] })) == true
        else { return false }
        StepTiming.mark("key.double-tap", action)
        return true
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
                let json = try await client.stateJson(door.entityID)
                let settled = try store.settleGarageStep(expectedScope: context.scope, operationID: door.id,
                    reading: HaStateReading(entityID: door.entityID, json: json, checkedAt: .now), now: now)
                // A Close confirmed by this read: its bound's scheduled alert goes.
                if let ended = settled?.doorOperation, ended.id == door.id, !ended.pending, ended.outcome == nil {
                    GarageCloseSafety.cancelUnconfirmed(door.id)
                }
                return settled
            }
            if let lock = context.alarmOperation, lock.pending, lock.stepAction != nil,
               now.timeIntervalSince(lock.startedAt) >= settleAfter {
                let json = try await client.stateJson(lock.entityID)
                return try store.settleLockStep(expectedScope: context.scope, operationID: lock.id,
                    reading: HaStateReading(entityID: lock.entityID, json: json, checkedAt: .now), now: now)
            }
            // An Arm that was sent goes on in the background (`ArmHandoff`), where iOS may stop it.
            if let arm = context.alarmOperation, arm.pending, AlarmAction(rawValue: arm.action)?.isArm == true, arm.dispatchedAt != nil,
               now.timeIntervalSince(arm.startedAt) >= settleAfter {
                let json = try await client.stateJson(arm.entityID)
                return try store.settleArm(expectedScope: context.scope, operationID: arm.id,
                    reading: HaStateReading(entityID: arm.entityID, json: json, checkedAt: .now))
            }
        } catch {
            // Unreachable now: the step's deadline entry and the store's expiry still end it.
            return nil
        }
        return nil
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
