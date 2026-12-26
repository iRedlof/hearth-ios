import Foundation

/// Shows and takes away the one alert of an Arm that didn't arm (F-106x, QA-213, QA-233). `ArmSafetyCheck` in the
/// store says whose it is and when it is due.
public struct ArmSafetyNotifier: Sendable {
    /// Hands an alert to the system, for later, and returns once the system has it.
    let schedule: @Sendable (ArmSafetyAlert, Date) async -> Void
    /// Shows one now, in place of one showing, and runs `taken` once iOS has it, never if it refused. One still to come waits on (QA-478).
    let post: @Sendable (_ alert: ArmSafetyAlert, _ taken: @escaping @Sendable () -> Void) -> Void
    /// Takes away one still to come, never one already showing: that may be the told ending.
    let cancelScheduled: @Sendable () -> Void
    /// Takes it away, still to come or showing.
    let remove: @Sendable () -> Void
    let enabled: @Sendable () -> Bool
    public let failed: @Sendable (any Error) -> Void

    public init(schedule: @escaping @Sendable (ArmSafetyAlert, Date) async -> Void, post: @escaping @Sendable (_ alert: ArmSafetyAlert, _ taken: @escaping @Sendable () -> Void) -> Void,
                cancelScheduled: @escaping @Sendable () -> Void, remove: @escaping @Sendable () -> Void,
                enabled: @escaping @Sendable () -> Bool, failed: @escaping @Sendable (any Error) -> Void) {
        self.schedule = schedule; self.post = post; self.cancelScheduled = cancelScheduled; self.remove = remove
        self.enabled = enabled; self.failed = failed
    }

    /// Before the first Arm is sent (QA-233). The alert is with the system before its check is saved.
    @discardableResult
    public func first(_ operation: AlarmOperation, scope: String, store: HaStateStore, now: Date = .now) async -> Bool {
        guard AlarmAction(rawValue: operation.action)?.isArm == true, enabled() else { return false }
        let due = now.addingTimeInterval(ArmSafetyText.cantConfirmAfter)
        await schedule(ArmSafetyText.cantConfirm, due)
        do {
            let ours = try store.beginFirstArmCheck(expectedScope: scope, operationID: operation.id, now: now)
            try await leaveToTheCheck(operation.id, store, scheduled: due)
            return ours
        } catch {
            failed(error)   // the alert comes: one too many is better than silence
            return false
        }
    }

    /// The first Arm's own step ended. Without an answer the alert stays due, for a later reading to settle. Once
    /// the retry has begun this does nothing.
    public func firstEnded(_ ending: FirstArmEnding, _ operation: AlarmOperation, scope: String, store: HaStateStore, now: Date = .now) {
        do {
            guard let check = try store.endFirstArmCheck(expectedScope: scope, operationID: operation.id, ending, now: now) else {
                // A reading ended it already. An older Arm's alert may have been put back for this one meanwhile.
                if ending == .armed { try cancelIfNobodys(operation.id, store) }
                return
            }
            if ending == .refused, check.sent { tell(.notArmed, check, store) } else { remove() }
        } catch { failed(error) }   // the scheduled alert still comes
    }

    /// "Couldn't confirm" is with the system before its check is saved and before the retry starts: wherever iOS
    /// stops Hearth, there is never a check without its alert. An alert too many is better than silence.
    /// `sent`: the failed Arm left the phone. `first`: `first(_:)` saved its check. false: no retry.
    public func begin(_ operation: AlarmOperation, sent: Bool, scope: String, store: HaStateStore, first: Bool = false,
                      now: Date = .now) async -> Bool {
        let due = now.addingTimeInterval(ArmSafetyText.cantConfirmAfter)
        await schedule(ArmSafetyText.cantConfirm, due)
        do {
            let ours = try store.beginArmCheck(expectedScope: scope, operationID: operation.id, sent: sent, first: first, now: now)
            try await leaveToTheCheck(operation.id, store, scheduled: due)
            return ours && enabled()
        } catch {
            // Nothing could take the alert away again, but a silent failed Arm is worse.
            failed(error)
            return false
        }
    }

    /// The retry is about to send again.
    public func sends(_ operation: AlarmOperation, scope: String, store: HaStateStore, now: Date = .now) async {
        do {
            if let due = try store.armCheckSends(expectedScope: scope, operationID: operation.id, now: now) { await postpone(operation.id, to: due, store: store) }
        } catch { failed(error) }
    }

    /// The retry's ending. Without an answer the alert stays due, for a later reading to settle.
    public func ended(_ ending: ArmRetryEnding, _ operation: AlarmOperation, scope: String, store: HaStateStore) {
        do {
            let ours: Bool
            switch ending {
            case .unknown, .stillArming: ours = try store.armCheckRetryOver(expectedScope: scope, operationID: operation.id)
            case .armed, .otherMode, .notArmed, .triggered:
                let check = try store.endArmCheck(expectedScope: scope, operationID: operation.id, armed: ending == .armed)
                ours = check != nil
                if let check { tell(ending, check, store) }
            }
            if !ours { try cancelIfNobodys(operation.id, store) }
        } catch { failed(error) }   // the scheduled alert still comes
    }

    /// Any good reading of the alarm decides it, also after the alert showed.
    public func settle(_ reading: HaStateReading?, scope: String, store: HaStateStore, now: Date = .now) async {
        do {
            guard let reading else { return }
            let kept = try store.snapshot()
            // Armed after all: an alert that said otherwise goes.
            if kept.toldFailures[reading.entityID] != nil, try store.correctToldFailure(expectedScope: scope, reading: reading, now: now) { remove() }
            guard kept.armCheck != nil else { return }
            let settled = try store.settleArmCheck(expectedScope: scope, reading: reading, now: now)
            switch settled.result {
            case .waiting: break
            case .postponed(let due): await postpone(settled.check?.operationID, to: due, store: store)
            case .ended(let ending): if let check = settled.check { tell(ending, check, store) }
            }
        } catch { failed(error) }
    }

    /// A new Arm or Disarm began: the store ended the earlier Arm's check with it.
    public func replaced() { remove() }

    /// A Goodnight that arms was accepted: from here on nothing sends the earlier Arm again, and Goodnight's
    /// own notice speaks for the alarm.
    public func superseded(scope: String, store: HaStateStore) {
        do { try store.dropArmCheck(expectedScope: scope) } catch { failed(error) }
        remove()
    }

    /// Safety alerts were switched off: nothing more comes for an Arm that failed before, and nothing sends it again.
    public func switchedOff(scope: String, store: HaStateStore) {
        do { try store.dropArmCheck(expectedScope: scope) } catch { failed(error) }
        cancelScheduled()
    }

    /// The settings were saved. A check that went with another account or alarm panel takes its alert along.
    /// `before` nil: the record couldn't be read, so its check is gone too.
    public func saved(before: HaStoreSnapshot?, after: HaStoreSnapshot) {
        guard let before else { return after.armCheck == nil ? remove() : () }
        let panel = before.config?.entityId ?? ""
        if (before.armCheck != nil && after.armCheck == nil) || (before.toldFailures[panel] != nil && after.toldFailures[panel] == nil) { remove() }
    }

    private func tell(_ ending: ArmRetryEnding, _ check: ArmSafetyCheck, _ store: HaStateStore) {
        guard enabled(), let alert = ArmSafetyText.alert(ending, action: check.action, sent: check.sent) else { return remove() }
        // "Couldn't confirm" goes only once iOS has this one: no moment without one (QA-478).
        post(alert) {
            do { try store.ifNoArmAlertIsDue(besides: check.operationID, cancelScheduled) } catch { failed(error) }
        }
    }

    /// Its alert is with the system already, so this one only takes its place.
    private func postpone(_ operationID: String?, to due: Date, store: HaStateStore) async {
        await schedule(ArmSafetyText.cantConfirm, due)
        do { try await leaveToTheCheck(operationID, store, scheduled: due) } catch { failed(error) }
    }

    /// After scheduling: the check may have gone meanwhile, and its alert with it. Another command's check gets
    /// its own time back, also one that isn't saved yet. Switched off meanwhile, the check goes too.
    private func leaveToTheCheck(_ operationID: String?, _ store: HaStateStore, scheduled due: Date) async throws {
        let now = try store.snapshot()
        guard enabled() else { return switchedOff(scope: now.scope, store: store) }
        guard let check = now.armCheck else {
            guard let newer = newerArm(now, than: operationID) else { return cancelScheduled() }
            return await schedule(ArmSafetyText.cantConfirm, newer.startedAt.addingTimeInterval(ArmSafetyText.cantConfirmAfter))
        }
        if check.noticeAt != due { await schedule(ArmSafetyText.cantConfirm, check.noticeAt) }
    }

    /// With no check left the scheduled alert is nobody's. Another command's check keeps its own, and so does an Arm
    /// whose check isn't saved yet.
    private func cancelIfNobodys(_ operationID: String, _ store: HaStateStore) throws {
        let now = try store.snapshot()
        if now.armCheck == nil, newerArm(now, than: operationID) == nil { cancelScheduled() }
    }

    /// Another Arm whose check may still come: its alert is with the system before that is saved. Should it owe none
    /// after all, its own `first` takes the alert away.
    private func newerArm(_ now: HaStoreSnapshot, than operationID: String?) -> AlarmOperation? {
        now.alarmOperation.flatMap { $0.id != operationID && $0.mayBeginFirstCheck(told: now.toldFailures[$0.entityID]) ? $0 : nil }
    }
}
