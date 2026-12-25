import Foundation

/// Shows and takes away the one alert of a Lock that wasn't confirmed (QA-234), as `ArmSafetyNotifier` does for an Arm.
public struct LockSafetyNotifier: Sendable {
    /// Hands an alert to the system, for later, and returns once the system has it.
    let schedule: @Sendable (LockSafetyAlert, Date) async -> Void
    /// Shows one now, in place of one showing, and runs `taken` once iOS has it, never if it refused. One still to come waits on (QA-478).
    let post: @Sendable (_ alert: LockSafetyAlert, _ taken: @escaping @Sendable () -> Void) -> Void
    /// Takes away one still to come, never one already showing.
    let cancelScheduled: @Sendable () -> Void
    /// Takes it away, still to come or showing.
    let remove: @Sendable () -> Void
    let enabled: @Sendable () -> Bool
    let failed: @Sendable (any Error) -> Void

    public init(schedule: @escaping @Sendable (LockSafetyAlert, Date) async -> Void, post: @escaping @Sendable (_ alert: LockSafetyAlert, _ taken: @escaping @Sendable () -> Void) -> Void,
                cancelScheduled: @escaping @Sendable () -> Void, remove: @escaping @Sendable () -> Void,
                enabled: @escaping @Sendable () -> Bool, failed: @escaping @Sendable (any Error) -> Void) {
        self.schedule = schedule; self.post = post; self.cancelScheduled = cancelScheduled; self.remove = remove
        self.enabled = enabled; self.failed = failed
    }

    /// Before the Lock is sent. The alert is with the system before its check is saved: wherever iOS stops Hearth,
    /// there is never a check without its alert.
    public func begin(_ operation: AlarmOperation, name: String, scope: String, store: HaStateStore, now: Date = .now) async {
        guard operation.stepAction == .lock, enabled() else { return }
        let due = now.addingTimeInterval(LockSafetyText.cantConfirmAfter)
        await schedule(LockSafetyText.cantConfirm(name), due)
        do {
            _ = try store.beginLockCheck(expectedScope: scope, operationID: operation.id, name: name, now: now)
            try await leaveToTheCheck(operation.id, store, scheduled: due)
        } catch { failed(error) }   // the alert comes: one too many is better than silence
    }

    /// The repeat began, so readings decide nothing any more. One just before it may have found the door locked for a
    /// moment and ended the check: the Lock owes its alert again.
    public func repeats(_ operation: AlarmOperation, name: String, scope: String, store: HaStateStore, now: Date = .now) async {
        do {
            guard try store.snapshot().lockCheck?.operationID != operation.id else { return }
            await begin(operation, name: name, scope: scope, store: store, now: now)
        } catch { failed(error) }
    }

    /// The repeat is about to send again.
    public func sends(_ operation: AlarmOperation, scope: String, store: HaStateStore, now: Date = .now) async {
        do {
            let before = try store.snapshot().lockCheck?.noticeAt
            guard let check = try store.lockCheckSends(expectedScope: scope, operationID: operation.id, now: now), check.noticeAt != before else { return }
            await schedule(LockSafetyText.cantConfirm(check.name), check.noticeAt)
            try await leaveToTheCheck(operation.id, store, scheduled: check.noticeAt)
        } catch { failed(error) }
    }

    /// The step or its repeat ended. Without an answer the alert stays due, for a later reading to settle.
    public func ended(_ ending: LockSafetyEnding, _ operation: AlarmOperation, scope: String, store: HaStateStore) {
        do {
            if let check = try store.endLockCheck(expectedScope: scope, operationID: operation.id, ending) { tell(ending, check, store) }
        } catch { failed(error) }   // the scheduled alert still comes
    }

    /// Any good reading of the lock may decide it, also after the alert showed.
    public func settle(_ reading: HaStateReading?, scope: String, store: HaStateStore, now: Date = .now) async {
        do {
            guard let reading else { return }
            let kept = try store.snapshot()
            // Locked after all: an alert that said otherwise goes.
            if kept.toldFailures[reading.entityID] != nil, try store.correctToldFailure(expectedScope: scope, reading: reading, now: now) { remove() }
            guard kept.lockCheck != nil,
                  let (ending, check) = try store.settleLockCheck(expectedScope: scope, reading: reading, now: now) else { return }
            tell(ending, check, store)
        } catch { failed(error) }
    }

    /// A new Lock or Unlock began: the store ended the earlier Lock's check with it.
    public func replaced() { remove() }

    /// A Goodnight that locks was accepted: its own notice speaks for the lock.
    public func superseded(scope: String, store: HaStateStore) {
        do { try store.dropLockCheck(expectedScope: scope) } catch { failed(error) }
        remove()
    }

    public func switchedOff(scope: String, store: HaStateStore) {
        do { try store.dropLockCheck(expectedScope: scope) } catch { failed(error) }
        cancelScheduled()
    }

    /// The settings were saved. A check that went with another account or lock takes its alert along.
    /// `before` nil: the record couldn't be read, so its check is gone too.
    public func saved(before: HaStoreSnapshot?, after: HaStoreSnapshot) {
        guard let before else { return after.lockCheck == nil ? remove() : () }
        let lock = before.config?.lockId ?? ""
        if (before.lockCheck != nil && after.lockCheck == nil) || (before.toldFailures[lock] != nil && after.toldFailures[lock] == nil) { remove() }
    }

    private func tell(_ ending: LockSafetyEnding, _ check: LockSafetyCheck, _ store: HaStateStore) {
        guard enabled(), let alert = LockSafetyText.alert(ending, check.name) else { return remove() }
        // "Couldn't confirm" goes only once iOS has this one: no moment without one (QA-478).
        post(alert) {
            do { try store.ifNoLockAlertIsDue(besides: check.operationID, cancelScheduled) } catch { failed(error) }
        }
    }

    /// After scheduling: the check may have gone meanwhile, and its alert with it. Another Lock's gets its own time back.
    private func leaveToTheCheck(_ operationID: String, _ store: HaStateStore, scheduled due: Date) async throws {
        let now = try store.snapshot()
        guard enabled() else { return switchedOff(scope: now.scope, store: store) }
        guard let check = now.lockCheck else {
            // A newer Lock that is just beginning keeps its alert.
            if let newer = now.alarmOperation, newer.pending, newer.id != operationID, newer.stepAction == .lock { return }
            return cancelScheduled()
        }
        if check.noticeAt != due { await schedule(LockSafetyText.cantConfirm(check.name), check.noticeAt) }
    }
}
