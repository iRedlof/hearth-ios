import Foundation

/// How a front-door Lock / Unlock widget step ended.
public enum LockStepResult: Equatable, Sendable {
    /// Home Assistant reports the target (locked, unlocked).
    case confirmed
    /// The card's binding moved on: nothing more is said.
    case obsolete
    /// The lock could not take the command at the pre-send read.
    case rejected
    /// Held in place with why (`WidgetHeldOutcome`), and HA's own last_changed at the end, so the
    /// hold stands until HA reports the lock changed after it (HA clock against HA clock).
    /// `uncertain`: the send's delivery was unknown, so no Safety retry may follow.
    case held(WidgetHeldOutcome, baseline: Date?, uncertain: Bool)
}

/// The front door's step from a widget key (roadmap "Lock failure copy", Android `LockProgress`):
/// a live pre-send read, exactly one send, `sent` right after it, then a read every 1.2 s across
/// the 30 s window from the tap and one at its end. Only the target confirms; a jam mid-window
/// does not end it early. At the end: refused (after one re-read that may still find the
/// target), jammed, the wrong end after it moved, or no answer.
///
/// `jammedRetry`: the store accepted this Unlock as the door's own gated retry of a failed
/// Unlock that left it jammed (`unlockRetryWindow`), so Unlock may go to a jammed lock; nothing
/// else differs.
public func runLockStep(entityID: String, action: String, startedAt: Date, jammedRetry: Bool = false,
                        isCurrent: @Sendable () -> Bool,
                        claimDispatch: @Sendable (_ preflightEnded: Date) throws -> WidgetDispatchClaim = { _ in .claimed },
                        read: @Sendable () async throws -> HaStateReading,
                        send: @Sendable (AlarmCommand) async throws -> Void,
                        sent: @Sendable () async -> Void = {},
                        deliveryUnknown: @Sendable () async -> Void = {},
                        observe: @Sendable (HaStateReading) async throws -> Void = { _ in },
                        sleep: @Sendable (TimeInterval) async throws -> Void,
                        now: @Sendable () -> Date = { .now }) async throws -> LockStepResult {
    guard let step = WidgetProgressAction(lock: action), let lockAction = LockAction(rawValue: action),
          entityID.hasPrefix("lock."), entityID.count > "lock.".count else { return .rejected }
    let command = AlarmCommand(domain: "lock", service: lockAction.service, entityID: entityID, target: lockAction.target)
    guard isCurrent() else { return .obsolete }
    try Task.checkCancellation()
    let initial = try await read()
    let preflightDone = now()
    guard isCurrent() else { return .obsolete }
    guard let start = alarmObservation(initial, entityID: entityID) else { throw HaError("Couldn't read the selected device") }
    try await observe(initial)
    guard isCurrent() else { return .obsolete }
    if start.state == command.target { return .confirmed }
    let allowed = lockActionFor(start.state) == lockAction || (jammedRetry && lockAction == .unlock && start.state == "jammed")
    guard allowed else { return .rejected }
    try Task.checkCancellation()
    guard isCurrent() else { return .obsolete }
    // The store's claim, at send time: past the dispatch deadline (or a jammed Unlock's window) the
    // command is never sent, and the step reads no answer.
    switch try claimDispatch(preflightDone) {
    case .claimed: break
    case .late: return .held(.notSent, baseline: start.lastChanged, uncertain: false)
    case .notCurrent: return .obsolete
    }
    var uncertain = false
    var refused = false
    var last = start
    var moved = false
    do {
        try await send(command)
        await sent()
    } catch let error as CancellationError {
        throw error
    } catch {
        // A send cut off by the step's own cancellation (iOS took the time back) is not HA's refusal.
        if Task.isCancelled { throw CancellationError() }
        switch widgetSendFailure(error) {
        case .notSent: return .held(.notSent, baseline: start.lastChanged, uncertain: false)
        case .refusedNotSent:
            // A 401 can come after the lock already started (a permission missing inside its template).
            let reading = try? await read()
            let after = reading.flatMap { alarmObservation($0, entityID: entityID) }
            switch refusedReading(after?.state, from: start.state, done: after?.state == command.target,
                                  moving: after.map { alarmMoving($0.state, from: start.state, to: command.target) } ?? false) {
            case .done:
                if let reading { try await observe(reading) }
                return .confirmed
            case _ where after?.state == "jammed":
                if let reading { try await observe(reading) }
                return .held(.jammed, baseline: after?.lastChanged, uncertain: false)
            case .unchanged: return .held(.refusedNotSent, baseline: after?.lastChanged, uncertain: false)
            case .unknown: return .held(.refusedUnconfirmed, baseline: after?.lastChanged, uncertain: false)
            case .moving:
                if let reading { try await observe(reading) }
                // It moves: read on, as after any send. A move that comes back is a failure.
                refused = true
                moved = true
                last = after ?? start
            }
        case .refused:
            // One re-read: a refusal that went through anyway is no failure.
            let after: HaStateReading?
            do { after = try await read() } catch { after = nil }
            if let after, let state = alarmObservation(after, entityID: entityID), state.state == command.target {
                try await observe(after)
                return .confirmed
            }
            return .held(.refused, baseline: after.flatMap { alarmObservation($0, entityID: entityID)?.lastChanged },
                         uncertain: false)
        case .deliveryUnknown:
            // It may have reached HA: keep reading, end on HA's own state or no answer.
            uncertain = true
            await deliveryUnknown()
        }
    }
    let deadline = startedAt.addingTimeInterval(step.timing.deadline)
    // HA's lock call returns once the lock has acted, so the first read comes at once, not a poll later.
    var first = true
    while true {
        try Task.checkCancellation()
        guard isCurrent() else { return .obsolete }
        let left = deadline.timeIntervalSince(now())
        guard left > widgetStepClockSlack else { break }
        if first { first = false } else { try await sleep(min(step.pollInterval, left)) }
        try Task.checkCancellation()
        guard isCurrent() else { return .obsolete }
        guard let reading = try? await read(), let observed = alarmObservation(reading, entityID: entityID) else { continue }
        guard isCurrent() else { return .obsolete }
        try await observe(reading)
        if observed.state == command.target { return .confirmed }
        if observed.state != start.state { moved = true }
        last = observed
    }
    if last.state == "jammed" { return .held(.jammed, baseline: last.lastChanged, uncertain: uncertain) }
    if moved, lockActionFor(last.state) == lockAction {
        return .held(.wrongEnd, baseline: last.lastChanged, uncertain: uncertain)
    }
    return .held(refused ? .refusedUnconfirmed : .noAnswer, baseline: last.lastChanged, uncertain: uncertain)
}

/// What a held lock line becomes once HA reports the lock changed after it (or a deliberate
/// Check again read it): Android `lockHeldAfterReading`.
public enum LockHeldDecision: Equatable, Sendable {
    /// At the target (or Unlock found the door open): the held words go.
    case clear
    /// Nothing to go on (unknown, unavailable): the held line stays.
    case keep
    /// The new held line; `title` names its words ("Still locking" after either command).
    case held(WidgetHeldOutcome, title: WidgetProgressAction)
}

public func lockHeldDecision(sent: WidgetProgressAction, state: String) -> LockHeldDecision {
    let target = sent == .lock ? "locked" : "unlocked"
    switch state {
    case target: return .clear
    case "open" where sent == .unlock: return .clear
    case "locking": return .held(.stillMoving, title: .lock)
    case "unlocking", "opening": return .held(.stillMoving, title: .unlock)
    case "jammed": return .held(.jammed, title: sent)
    case "unknown", "unavailable": return .keep
    default: return .held(.wrongEnd, title: sent)
    }
}

/// The held ending a lock step reaches at its window's end, from the newest reading kept for it
/// (the deadline entry, the store's expiry, a reload's check: the step's own wait may have ended
/// with the extension): jammed is jammed; the wrong end, changed during the step, is Didn't lock;
/// anything else, or no reading since the tap, is no answer.
/// Only a reading taken after the send decides (#222 review I1): never sent, or nothing read
/// since, is no answer.
public func lockWindowOutcome(_ step: WidgetProgressAction, reading: HaStateReading?, entityID: String,
                              dispatchedAt: Date?) -> WidgetHeldOutcome {
    guard let dispatchedAt, let reading, reading.checkedAt > dispatchedAt,
          let observed = alarmObservation(reading, entityID: entityID) else { return .noAnswer }
    if observed.state == "jammed" { return .jammed }
    let wrongEnd = step == .lock ? ["unlocked", "open"] : ["locked"]
    if wrongEnd.contains(observed.state), let changed = observed.lastChanged, changed > dispatchedAt { return .wrongEnd }
    return .noAnswer
}
