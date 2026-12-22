import Foundation

/// Shows and takes away the one alert of an Arm that didn't arm (F-106x, QA-213). `ArmSafetyCheck` in the
/// store says whose it is and when it is due.
public struct ArmSafetyNotifier: Sendable {
    /// Hands an alert to the system, for later.
    let schedule: @Sendable (ArmSafetyAlert, Date) -> Void
    /// Shows one now.
    let post: @Sendable (ArmSafetyAlert) -> Void
    /// Takes away one still to come, never one already showing: that may be the told ending.
    let cancelScheduled: @Sendable () -> Void
    /// Takes it away, still to come or showing.
    let remove: @Sendable () -> Void
    let enabled: @Sendable () -> Bool
    let failed: @Sendable (any Error) -> Void

    public init(schedule: @escaping @Sendable (ArmSafetyAlert, Date) -> Void, post: @escaping @Sendable (ArmSafetyAlert) -> Void,
                cancelScheduled: @escaping @Sendable () -> Void, remove: @escaping @Sendable () -> Void,
                enabled: @escaping @Sendable () -> Bool, failed: @escaping @Sendable (any Error) -> Void) {
        self.schedule = schedule; self.post = post; self.cancelScheduled = cancelScheduled; self.remove = remove
        self.enabled = enabled; self.failed = failed
    }

    /// "Couldn't confirm" is with the system before the retry starts: if iOS stops Hearth, it still comes.
    /// false: no retry.
    public func begin(_ operation: AlarmOperation, scope: String, store: HaStateStore, now: Date = .now) -> Bool {
        let due = now.addingTimeInterval(ArmSafetyText.cantConfirmAfter)
        do {
            guard try store.beginArmCheck(expectedScope: scope, operationID: operation.id, now: now) else { return false }
        } catch {
            // Nothing could take the alert away again, but a silent failed Arm is worse.
            failed(error)
            schedule(ArmSafetyText.cantConfirm, due)
            return false
        }
        postpone(to: due, store: store)
        return true
    }

    /// The retry is about to send again.
    public func sends(_ operation: AlarmOperation, scope: String, store: HaStateStore, now: Date = .now) {
        do {
            if let due = try store.armCheckSends(expectedScope: scope, operationID: operation.id, now: now) { postpone(to: due, store: store) }
        } catch { failed(error) }
    }

    /// The retry's ending. Without an answer the alert stays due, for a later reading to settle.
    public func ended(_ ending: ArmRetryEnding, _ operation: AlarmOperation, scope: String, store: HaStateStore) {
        do {
            let ours: Bool
            switch ending {
            case .unknown, .stillArming: ours = try store.armCheckRetryOver(expectedScope: scope, operationID: operation.id)
            case .armed, .otherMode, .notArmed, .triggered:
                ours = try store.endArmCheck(expectedScope: scope, operationID: operation.id, armed: ending == .armed)
                if ours { tell(ending, action: operation.action) }
            }
            if !ours { try cancelIfNobodys(store) }
        } catch { failed(error) }   // the scheduled alert still comes
    }

    /// Any good reading of the alarm decides it, also after the alert showed.
    public func settle(_ reading: HaStateReading?, scope: String, store: HaStateStore, now: Date = .now) {
        do {
            guard let reading, let check = try store.snapshot().armCheck else { return }
            switch try store.settleArmCheck(expectedScope: scope, reading: reading, now: now) {
            case .waiting: break
            case .postponed(let due): postpone(to: due, store: store)
            case .ended(let ending): tell(ending, action: check.action)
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

    /// The settings were saved. A check that went with another account or alarm panel takes its alert along.
    /// `before` nil: the record couldn't be read, so its check is gone too.
    public func saved(before: HaStoreSnapshot?, after: HaStoreSnapshot) {
        if after.armCheck == nil, before.map({ $0.armCheck != nil }) ?? true { remove() }
    }

    private func tell(_ ending: ArmRetryEnding, action: String) {
        remove()
        if enabled(), let alert = ArmSafetyText.alert(ending, action: action) { post(alert) }
    }

    private func postpone(to due: Date, store: HaStateStore) {
        schedule(ArmSafetyText.cantConfirm, due)
        do { try cancelIfNobodys(store) } catch { failed(error) }   // the check may have gone in between
    }

    /// With no check left the scheduled alert is nobody's. Another command's check keeps its own.
    private func cancelIfNobodys(_ store: HaStateStore) throws {
        if try store.snapshot().armCheck == nil { cancelScheduled() }
    }
}
