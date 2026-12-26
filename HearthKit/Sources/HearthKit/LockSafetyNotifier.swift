import Foundation

/// Shows and takes away the one alert of a Lock that wasn't confirmed (QA-234), as `ArmSafetyNotifier` does for an Arm.
/// While a new Lock hasn't left, an earlier one's stays beside it under its own id (QA-492): `id` in each of these.
public struct LockSafetyNotifier: Sendable {
    /// Hands an alert to the system, for later, and returns once the system has it. false: it didn't take it.
    let schedule: @Sendable (_ id: String, LockSafetyAlert, Date) async -> Bool
    /// Shows one now, in place of one showing, and runs `taken` once iOS has it, never if it refused. One still to come waits on (QA-478).
    let post: @Sendable (_ id: String, _ alert: LockSafetyAlert, _ taken: @escaping @Sendable () -> Void) -> Void
    /// Takes away one still to come, never one already showing.
    let cancelScheduled: @Sendable (_ id: String) -> Void
    /// Takes it away, still to come or showing.
    let remove: @Sendable (_ id: String) -> Void
    let enabled: @Sendable () -> Bool
    let failed: @Sendable (any Error) -> Void

    public init(schedule: @escaping @Sendable (_ id: String, LockSafetyAlert, Date) async -> Bool, post: @escaping @Sendable (_ id: String, _ alert: LockSafetyAlert, _ taken: @escaping @Sendable () -> Void) -> Void,
                cancelScheduled: @escaping @Sendable (_ id: String) -> Void, remove: @escaping @Sendable (_ id: String) -> Void,
                enabled: @escaping @Sendable () -> Bool, failed: @escaping @Sendable (any Error) -> Void) {
        self.schedule = schedule; self.post = post; self.cancelScheduled = cancelScheduled; self.remove = remove
        self.enabled = enabled; self.failed = failed
    }

    /// Before the Lock is sent. The alert is with the system before its check is saved: wherever iOS stops Hearth,
    /// there is never a check without its alert.
    public func begin(_ operation: AlarmOperation, name: String, scope: String, store: HaStateStore, now: Date = .now) async {
        guard operation.stepAction == .lock else { return }
        guard enabled() else { return replaced() }
        let due = now.addingTimeInterval(LockSafetyText.cantConfirmAfter)
        var id = LockSafetyText.alertID
        do {
            let kept = try store.snapshot()
            id = lockNoticeID(operation.id, kept.lockCheck, kept.toldFailures[operation.entityID])
        } catch { failed(error) }
        let taken = await schedule(id, LockSafetyText.cantConfirm(name), due)
        do {
            _ = try store.beginLockCheck(expectedScope: scope, operationID: operation.id, name: name, noticeID: id, taken: taken, now: now)
            try await leaveToTheCheck(operation.id, id, store, scheduled: due)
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
            _ = await schedule(check.noticeID, LockSafetyText.cantConfirm(check.name), check.noticeAt)
            try await leaveToTheCheck(operation.id, check.noticeID, store, scheduled: check.noticeAt)
        } catch { failed(error) }
    }

    /// The step or its repeat ended. Without an answer the alert stays due, for a later reading to settle, and takes the
    /// earlier Lock's place. If nothing left, only its own goes (QA-492).
    public func ended(_ ending: LockSafetyEnding, _ operation: AlarmOperation, scope: String, store: HaStateStore) {
        do {
            guard let check = try store.endLockCheck(expectedScope: scope, operationID: operation.id, ending) else { return }
            if check.waits(ending) { if check.taken { try takeAway(LockSafetyText.other(check.noticeID), after: check, store) } }
            else if check.nothingLeft(ending) { try takeAway(check.noticeID, after: check, store) }
            else { tell(ending, check, store) }
        } catch { failed(error) }   // the scheduled alert still comes
    }

    /// Any good reading of the lock may decide it, also after the alert showed.
    public func settle(_ reading: HaStateReading?, scope: String, store: HaStateStore, now: Date = .now) async {
        do {
            guard let reading else { return }
            let kept = try store.snapshot()
            // Locked after all: an alert that said otherwise goes.
            if let told = kept.toldFailures[reading.entityID], try store.correctToldFailure(expectedScope: scope, reading: reading, now: now) { remove(told.lockNoticeID) }
            guard kept.lockCheck != nil,
                  let (ending, check) = try store.settleLockCheck(expectedScope: scope, reading: reading, now: now) else { return }
            tell(ending, check, store)
        } catch { failed(error) }
    }

    /// A new Unlock began: the store ended the earlier Lock's check with it.
    public func replaced() { both(remove) }

    /// A Goodnight that locks was accepted: its own notice speaks for the lock.
    public func superseded(scope: String, store: HaStateStore) {
        do { try store.dropLockCheck(expectedScope: scope) } catch { failed(error) }
        both(remove)
    }

    public func switchedOff(scope: String, store: HaStateStore) {
        do { try store.dropLockCheck(expectedScope: scope) } catch { failed(error) }
        both(cancelScheduled)
    }

    /// The settings were saved. A check that went with another account or lock takes its alert along.
    /// `before` nil: the record couldn't be read, so its check is gone too.
    public func saved(before: HaStoreSnapshot?, after: HaStoreSnapshot) {
        guard let before else { return after.lockCheck == nil ? both(remove) : () }
        let lock = before.config?.lockId ?? ""
        if (before.lockCheck != nil && after.lockCheck == nil) || (before.toldFailures[lock] != nil && after.toldFailures[lock] == nil) { both(remove) }
    }

    private func tell(_ ending: LockSafetyEnding, _ check: LockSafetyCheck, _ store: HaStateStore) {
        let other = LockSafetyText.other(check.noticeID)
        guard enabled(), let alert = LockSafetyText.alert(ending, check.name) else {
            do { for id in [check.noticeID, other] { try takeAway(id, after: check, store) } } catch { failed(error) }
            return
        }
        // "Couldn't confirm" goes only once iOS has this one: no moment without one (QA-478). So does an earlier Lock's.
        post(check.noticeID, alert) {
            do {
                try store.ifNoLockAlertHas(check.noticeID, besides: check.operationID) { cancelScheduled(check.noticeID) }
                try takeAway(other, after: check, store)
            } catch { failed(error) }
        }
    }

    /// Still to come or showing, unless a newer Lock has its own there.
    private func takeAway(_ id: String, after check: LockSafetyCheck, _ store: HaStateStore) throws {
        try store.ifNoLockAlertHas(id, besides: check.operationID) { remove(id) }
    }

    private func both(_ take: (String) -> Void) { for id in [LockSafetyText.alertID, LockSafetyText.secondID] { take(id) } }

    /// After scheduling under `id`: the check may have gone meanwhile, and its alert with it. Another Lock's gets its own time back.
    private func leaveToTheCheck(_ operationID: String, _ id: String, _ store: HaStateStore, scheduled due: Date) async throws {
        let now = try store.snapshot()
        guard enabled() else { return switchedOff(scope: now.scope, store: store) }
        guard let check = now.lockCheck?.with(id) else {
            // A newer Lock that is just beginning keeps its alert.
            return try store.ifNoLockAlertHas(id, besides: operationID) { cancelScheduled(id) }
        }
        if check.noticeAt != due { _ = await schedule(id, LockSafetyText.cantConfirm(check.name), check.noticeAt) }
    }
}
