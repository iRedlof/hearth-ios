import Foundation

// The Alarm card's Arm and Disarm. The key's action ends once the end of its one command is written, or 4 s after the request
// left. The wait for the alarm's answer runs in a task of its own, which goes on after that, and the card's own readings
// end the record if iOS stops that task.

/// A command nothing settled ends this long after its tap.
public let alarmStepLimit: TimeInterval = 90
/// The card reads the panel again this long after the tap while a command is pending, and once just after the limit.
let alarmStepReads: [TimeInterval] = [6, 41, alarmStepLimit + 2]
/// While a command is pending its card is drawn again so long after the tap: entries of the one timeline, no read.
let alarmStepRedraws: [TimeInterval] = [2, 4, 7, 10, 30, 60]
/// So long after its tap the card says that a sent Arm or Disarm isn't confirmed yet. An entry of the card iOS already has, so it
/// needs no reading and no reload.
let alarmUnconfirmedAfter: TimeInterval = 12
/// So long after an Arm's or Disarm's end its card is drawn again too: the same card, entries of the one timeline, no reading. iOS doesn't
/// draw every entry, above all not one due soon after the key was tapped; so there is always another one shortly.
let alarmEndRedraws: [TimeInterval] = (1...8).map(TimeInterval.init)
/// The same while it runs, so long after its request left: from the latest return of its action on (`alarmEndWait`).
let alarmWaitRedraws: [TimeInterval] = alarmEndRedraws.map { $0 + TimeInterval(alarmEndWait.components.seconds) }
/// While a command is pending, "triggered" settles it only in a reading begun this long after its send: before, the request may still
/// be on its way.
let alarmArmingSettlesAfter: TimeInterval = 25
/// How soon the card reads again while the panel is arming, if it isn't known when its exit delay ends.
let alarmArmingReadAgain: TimeInterval = 60
/// So long after the exit delay's end the card reads it, so that "Arming…" becomes "Armed". iOS may bring the reading later.
let alarmArmedReadAfter: TimeInterval = 2
/// Only while the panel's last change is less than this away, before or after now: the home's clock may be wrong, and a
/// panel that stays on arming must not be read every minute without an end.
let alarmArmingReadsFor: TimeInterval = 5 * 60
/// "Arming…" stands this long past the panel's exit delay, and for at least as long after a reading that says it.
let alarmArmingGrace: TimeInterval = 30
/// How long "Arming…" stands after the panel's last change if it reports no exit delay.
let alarmArmingUnreported: TimeInterval = 120
/// The action waits at most this long for the home's answer once its request is on its way.
public let alarmAnswerWait: Duration = .seconds(1)

/// The action stays until the step's end is written, at most this long once its request is on its way: iOS draws a card for
/// sure only when the action returns, so that card has to show the end.
public let alarmEndWait: Duration = .seconds(4)
/// The looks at the panel after the home's answer, each so long after the one before: the first at once, then every 2 s, for
/// about 20 s in all.
public let alarmStepPauses: [TimeInterval] = [0, 0.3, 0.5, 1, 1] + Array(repeating: 2, count: 9)
/// So long after the home's answer a look that fails ends nothing. Then it does, as before: a home that can't be reached is
/// told before the action returns, and a look that hangs isn't followed by others.
let alarmFailedLooksPass: TimeInterval = 2.5

/// The points of a command the key's action waits for. Either ends the wait at most once.
public struct AlarmStepSignals: Sendable {
    /// Hearth's last check passed and the request goes out.
    public let handedOver: @Sendable () -> Void
    /// The home has answered it, or nothing will be sent any more.
    public let answered: @Sendable () -> Void
    /// The step's end is written: the card can show it.
    public let ended: @Sendable () -> Void
    public init(handedOver: @escaping @Sendable () -> Void, answered: @escaping @Sendable () -> Void,
                ended: @escaping @Sendable () -> Void = {}) {
        self.handedOver = handedOver; self.answered = answered; self.ended = ended
    }
}

/// Runs `step` in a task of its own and returns when the home has answered its command, `answerWait` after the request
/// went out, or when the step has ended. Never before the request went out. `endWait`: the home's answer isn't enough, it
/// stays until the end is written, at most so long after the request went out. The step itself goes on after that as well.
public func alarmStepPerform(answerWait: Duration = alarmAnswerWait, endWait: Duration? = nil,
                             sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
                             handedOff: (Task<Void, Never>) -> Void = { _ in },
                             step: @escaping @Sendable (AlarmStepSignals) async -> Void) async {
    let (ended, end) = AsyncStream<Never>.makeStream()
    let signals = AlarmStepSignals(handedOver: {
        Task {
            do { try await sleep(endWait ?? answerWait) } catch { /* cancelled: the action just ends now */ }
            end.finish()
        }
    }, answered: { if endWait == nil { end.finish() } }, ended: { end.finish() })
    let task = Task.detached(priority: .userInitiated) {
        await step(signals)
        end.finish()
    }
    handedOff(task)
    for await _ in ended {}
}

/// What the step's own task alone knows about its command.
private final class AlarmStepFacts: @unchecked Sendable {
    private let lock = NSLock()
    /// Taken once: only the look before the send may be the tap's own.
    private var tapLook: AlarmTapLook?
    init(_ tapLook: AlarmTapLook?) { self.tapLook = tapLook }
    func takeTapLook() -> AlarmTapLook? { lock.withLock { defer { tapLook = nil }; return tapLook } }

    private var values = (handedOver: false, refused: false, clearNo: false, lastState: String?.none, sendOver: Date?.none)

    var handedOver: Bool { lock.withLock { values.handedOver } }
    var refused: Bool { lock.withLock { values.refused } }
    /// Refused, and certain that nothing landed (`armRefused`).
    var clearNo: Bool { lock.withLock { values.clearNo } }
    var lastState: String? { lock.withLock { values.lastState } }
    /// When the home had answered the request, or the wait for that was over.
    var sendOver: Date? { lock.withLock { values.sendOver } }
    func setSendOver(_ date: Date) { lock.withLock { values.sendOver = date } }
    func setHandedOver() { lock.withLock { values.handedOver = true } }
    func setRefused(clearNo: Bool) { lock.withLock { values.refused = true; values.clearNo = clearNo } }
    /// Whether this look brought another state than the one before it.
    func saw(_ state: String?) -> Bool {
        lock.withLock {
            defer { values.lastState = state }
            return values.lastState != nil && state != values.lastState
        }
    }
}

/// The Alarm card's one Arm or Disarm: reads the panel, claims its send in the store, sends once, looks until the panel
/// shows it, or for an Arm that it is arming, and writes the record's end. `redraw`: the card has something new to show. An Arm's notice is with iOS before
/// anything is sent, and follows the written end. Returns whether it did what it should. `tapLook`: the alarm as this very tap has read it.
public func runAlarmStep(store: HaStateStore, started: HaStoreSnapshot, operation: AlarmOperation, clock: WidgetDispatchClock,
                         notices: ArmNoticeKeeper, signals: AlarmStepSignals, tapLook: AlarmTapLook? = nil,
                         instant: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock().now }, looks: Int = 10, now: @escaping @Sendable () -> Date = { .now },
                         read: @escaping @Sendable () async throws -> HaStateReading,
                         send: @escaping @Sendable (AlarmCommand, _ isAuthorized: @escaping @Sendable () -> Bool) async throws -> Void,
                         wait: @escaping @Sendable () async throws -> Void,
                         redraw: @escaping @Sendable () async -> Void) async throws -> Bool {
    let facts = AlarmStepFacts(tapLook), scope = started.scope, id = operation.id
    let isCurrent: @Sendable () -> Bool = { alarmStepIsCurrent(store, started: started, operation: operation, now: now()) }
    await notices.began(id, store: store)
    let end: AlarmStepEnd
    do {
        let result = try await executeAlarmAction(entityID: operation.entityID, action: operation.action, isCurrent: isCurrent,
            read: {
                if let look = facts.takeTapLook() {
                    let now = instant()
                    // A store that can't be read at this moment: the alarm is asked, as without that answer.
                    if let known = try? store.snapshot(), look.counts(at: now, known) { return look.reading }
                }
                return try await read()
            },
            send: { command in
                defer { facts.setSendOver(now()); signals.answered() }
                try await sendAlarmStep(command, store: store, scope: scope, id: id, clock: clock, facts: facts, now: now,
                                        isCurrent: isCurrent, handedOver: signals.handedOver, send: send)
            },
            observe: { reading in
                let state = alarmObservation(reading, entityID: operation.entityID)?.state
                let armedAgain = operation.onlyGoingOff == true && !facts.handedOver && alarmIsArmedAgain(state)
                guard try store.observeAlarmOperation(expectedScope: scope, operationID: id, reading: reading) != nil else { return }
                if armedAgain { throw AlarmArmedAgain() }
                if facts.handedOver, AlarmAction(rawValue: operation.action)?.isArm == true {
                    if state == "arming" { throw AlarmIsArming() }
                    if state == "triggered" { throw AlarmGoesOff() }
                }
                guard facts.saw(state), state != AlarmAction(rawValue: operation.action)?.target else { return }
                await redraw()          // the state asked for is drawn with the record's end, just after this
            },
            wait: wait, confirmationAttempts: looks,
            passesFailedLook: {
                facts.sendOver.map { now().timeIntervalSince($0) < alarmFailedLooksPass } == true
            })
        end = alarmStepEnd(result, facts: facts)
    } catch is AlarmIsArming {
        end = .arming
    } catch is AlarmGoesOff {
        end = .goingOff
    } catch is AlarmArmedAgain {
        end = .armedAgain
    } catch {
        // iOS took the time back after the command went out: the record waits for the card's own readings, or the limit.
        if Task.isCancelled, facts.handedOver, !facts.refused { return false }
        end = alarmStepEnd(error, facts: facts)
    }
    let isWritten = try store.finishAlarmStep(expectedScope: scope, operationID: id, end: end, mayHaveLanded: facts.refused && !facts.clearNo,
                                              now: now()) != nil
    signals.ended()
    if isWritten { await redraw() }
    await notices.ended(id, armNoticeEnd(end, facts: facts), store: store)
    // One that the card's own reading ended meanwhile has been noted there.
    return [.confirmed, .arming].contains(end) && isWritten
}

/// The one send, behind the store's claim and Hearth's last check right before the request.
private func sendAlarmStep(_ command: AlarmCommand, store: HaStateStore, scope: String, id: String, clock: WidgetDispatchClock,
                           facts: AlarmStepFacts, now: @Sendable () -> Date, isCurrent: @escaping @Sendable () -> Bool,
                           handedOver: @escaping @Sendable () -> Void,
                           send: @Sendable (AlarmCommand, _ isAuthorized: @escaping @Sendable () -> Bool) async throws -> Void) async throws {
    let preflight = now()
    guard clock.claimed(try store.claimLockStepDispatch(expectedScope: scope, operationID: id, now: preflight,
        preflightEnded: preflight, monotonicAge: clock.monotonicAge), preflight: preflight, id: id) == .claimed
    else { throw WidgetNotSent() }
    do {
        try await send(command, {
            guard isCurrent(), clock.inTime(id: id) else { return false }
            facts.setHandedOver()
            handedOver()
            return true
        })
    } catch {
        guard facts.handedOver else { throw clock.expiredAtBoundary ? WidgetNotSent() : error }     // nothing went out
        // Only the home's own 4xx is a refusal; anything else may have reached it, so the looks go on.
        if case .refused = widgetSendFailure(error) {
            facts.setRefused(clearNo: armRefused(error))
            throw error
        }
        try store.markLockSendUncertain(expectedScope: scope, operationID: id)
    }
}

private let alarmInterrupted = "Update interrupted · Refresh to check"

/// The panel's exit delay runs: the Arm did what it should, and the card says "Arming…" with a Disarm.
private struct AlarmIsArming: Error {}
/// The alarm goes off after this card's own Arm: the Arm's wait is over at once, as no Disarm can begin before. "pending" isn't
/// enough, some panels say it for their exit delay. The looks come after the Arm's request ended, so an Arm the home has
/// answered can't arrive after that Disarm; one that had no answer still can (`LateArm`).
private struct AlarmGoesOff: Error {}

/// A Disarm meant for an alarm that goes off finds it armed again: it must not turn that off.
private struct AlarmArmedAgain: Error {}
/// Armed, or on the way to it. "pending" after a siren is most often the exit delay of a new arming.
private func alarmIsArmedAgain(_ state: String?) -> Bool {
    state.map { $0.hasPrefix("armed_") || ["arming", "pending"].contains($0) } == true
}

/// How an Arm or Disarm ended.
public enum AlarmStepEnd: Sendable, Equatable {
    /// The panel shows it, or for an Arm that it is arming: the card is the panel's again.
    case confirmed, arming
    /// The alarm goes off after an Arm, or its entry delay runs: the card is the panel's again, without a word about the Arm.
    case goingOff
    /// A Disarm for the siren found the alarm armed again and never left: the card is the panel's again, with a Disarm that rests.
    case armedAgain
    /// Certain that it didn't happen: "Didn't arm", "Try again".
    case failed(String)
    /// It was too late to send it: "Arm wasn't sent", "Check again".
    case notSent
    /// It may have gone out: "No answer from the alarm", "Check again".
    case noAnswer
}

private func alarmStepEnd(_ result: AlarmActionResult, facts: AlarmStepFacts) -> AlarmStepEnd {
    switch result {
    case .confirmed: return .confirmed
    case .rejected: return .failed("Action no longer available · Refresh to check")
    case .obsolete: return facts.handedOver ? .noAnswer : .failed(alarmInterrupted)
    case .unconfirmed: return .failed("Couldn't confirm · Refresh to check")      // the store: no answer if the send's delivery was unknown
    }
}

private func alarmStepEnd(_ error: Error, facts: AlarmStepFacts) -> AlarmStepEnd {
    if facts.refused { return .failed(friendlyError(error)) }
    if facts.handedOver { return .noAnswer }
    if error is WidgetNotSent { return .notSent }
    return .failed(error is CancellationError || Task.isCancelled ? alarmInterrupted : friendlyError(error))
}

/// What the end means for an Arm's notice.
private func armNoticeEnd(_ end: AlarmStepEnd, facts: AlarmStepFacts) -> ArmNoticeEnd {
    switch end {
    case .confirmed: return .confirmed
    case .notSent, .armedAgain: return .notSent
    case .failed where facts.clearNo: return .refused
    case .failed where !facts.handedOver: return .notSent
    case .arming, .goingOff, .failed, .noAnswer: return .open
    }
}

/// Still this card's own command, for the same home, alarm and door, within its limit.
private func alarmStepIsCurrent(_ store: HaStateStore, started: HaStoreSnapshot, operation: AlarmOperation, now: Date) -> Bool {
    guard let current = try? store.snapshot(), current.scope == started.scope,      // unreadable: not known to be ours, so no send
          current.alarmRevision == started.alarmRevision, haSameConnection(current.config, started.config),
          current.config?.entityId == started.config?.entityId, current.config?.lockId == started.config?.lockId,
          let active = current.alarmOperation, active.id == operation.id, active.pending else { return false }
    return now.timeIntervalSince(active.startedAt) <= alarmStepLimit
}

extension AlarmOperation {
    /// The alarm's own Arm or Disarm, not a door's step.
    var isAlarmStep: Bool { AlarmAction(rawValue: action) != nil }
    var isUnsentDisarm: Bool { notSent == true && action == AlarmAction.disarm.rawValue }
    /// "No answer from the alarm": this Disarm went out and may have worked.
    var isUnansweredDisarm: Bool { !pending && notSent != true && sendUncertain == true && action == AlarmAction.disarm.rawValue }

    /// The panel's `state`, in a reading asked for at `requestedAt`, answers this command. A reading asked for before the
    /// send says nothing about it.
    func alarmAnswered(by state: String, requestedAt: Date) -> Bool {
        guard isAlarmStep, let sent = dispatchedAt, requestedAt >= sent, let action = AlarmAction(rawValue: action) else { return false }
        if state == action.target { return true }
        guard action.isArm else { return false }
        return state == "arming" || (state == "triggered" && (!pending || requestedAt.timeIntervalSince(sent) >= alarmArmingSettlesAfter))
    }

    /// Ends the record without an answer: it may have gone out (`sent`), or it was too late to send it. Where nothing else is
    /// known the claim tells it; without one nothing went out, and the key is "Try again".
    mutating func endUnanswered(sent: Bool? = nil) {
        if sent ?? (dispatchedAt != nil) {
            sendUncertain = true
            error = alarmNoAnswer
        } else if sent == nil {
            error = alarmInterrupted
        } else {
            notSent = true
            error = alarmNotSentTitle(action) + " · " + widgetCheckAgain
        }
    }

    /// A sent Arm or Disarm that nothing has confirmed by `date`. Only the card's words change: the command runs on, its key stays
    /// "Working…", and no second one can be sent.
    func isUnconfirmed(at date: Date) -> Bool {
        pending && isAlarmStep && dispatchedAt != nil
            && date.timeIntervalSince(startedAt) >= alarmUnconfirmedAfter
    }

    /// As the card draws it at `date`: past its limit a sent command has had no answer.
    func drawn(at date: Date) -> AlarmOperation {
        guard isAlarmStep, pending, dispatchedAt != nil, date.timeIntervalSince(startedAt) > alarmStepLimit else { return self }
        var next = self
        next.endUnanswered()
        return next
    }
}

/// Armed in any way, arming, in the entry delay or triggered. Not "disarming", and nothing Hearth doesn't know.
private func alarmReadsOn(_ state: String) -> Bool {
    state.hasPrefix("armed_") || ["arming", "pending", "triggered"].contains(state)
}

extension HaStateStore {
    /// Writes an Arm's or Disarm's end once, with a new card number, so a key of the card before it sends nothing.
    /// `mayHaveLanded`: the home said no, but not so that it is certain (`armRefused`).
    public func finishAlarmStep(expectedScope: String, operationID: String, end: AlarmStepEnd, mayHaveLanded: Bool = false,
                                now: Date = .now) throws -> HaStoreSnapshot? {
        let done = try transactCommands { state -> (changed: Bool, value: Bool) in
            guard state.scope == expectedScope, var operation = state.alarmOperation, operation.id == operationID,
                  operation.pending, operation.isAlarmStep else { return (false, false) }
            let answered = switch end {
            case .confirmed, .arming, .notSent, .armedAgain: true
            case .goingOff, .failed: operation.sendUncertain != true && !mayHaveLanded
            case .noAnswer: false
            }
            state.lateArm = LateArm.after(operation, answered: answered, at: now, state.lateArm)
            switch end {
            case .confirmed, .arming, .goingOff, .armedAgain:
                state.alarmOperation = nil
            case .failed(let message) where operation.sendUncertain != true:
                operation.error = message
                state.alarmOperation = operation
            case .failed, .noAnswer, .notSent:
                operation.endUnanswered(sent: end != .notSent)
                state.alarmOperation = operation
            }
            // Also if nothing was sent: the card was old, and the alarm is on in another mode or arming.
            let isOn = state.readings[operation.entityID].flatMap { alarmObservation($0, entityID: operation.entityID) }.map { alarmReadsOn($0.state) } == true
            if isOn || [.confirmed, .arming].contains(end) { state.restDisarm(after: operation, at: now) }
            // Somebody who taps on for the siren must not hit the new arming. "pending" ends that rest at once, a siren too (`disarmRests`).
            if end == .armedAgain { state.disarmHold = (state.disarmHold ?? KeyHold()).resting(from: now) }
            state.alarmEndedAt = now
            state.alarmRevision = UUID().uuidString
            return (true, true)
        }
        return done.value ? done.snapshot : nil
    }

    /// "Check again" after a Disarm that wasn't sent or had no answer: the first good reading asked for from `now` on shows the
    /// alarm's keys again. Sends nothing. Any other command stays as it is: the reading may still settle it as done.
    public func recheckDisarm(now: Date = .now) throws {
        _ = try transactCommands { state -> (changed: Bool, value: Bool) in
            guard var operation = state.alarmOperation, operation.action == AlarmAction.disarm.rawValue else { return (false, false) }
            // Past its limit the card already says "No answer", and nothing may have ended the record yet.
            if operation.pending, operation.dispatchedAt != nil, now.timeIntervalSince(operation.startedAt) > alarmStepLimit {
                state.lateArm = LateArm.after(operation, answered: false, at: now, state.lateArm)
                operation.endUnanswered()
                state.alarmEndedAt = now
                state.alarmRevision = UUID().uuidString
            }
            guard operation.isUnsentDisarm || operation.isUnansweredDisarm else { return (false, false) }
            // Without an answer the first check counts, so tapping again in a slow home doesn't throw its answer away.
            operation.recheckAt = operation.isUnansweredDisarm ? min(operation.recheckAt ?? now, now) : now
            state.alarmOperation = operation
            return (true, true)
        }
    }

    /// The card's own reading of the panel, asked for at `requestedAt`: ends a pending Arm or Disarm, or an ended one without
    /// an answer, when it shows what was asked for. After "Check again" a Disarm without an answer also ends when the alarm is
    /// still on: Disarm is a key again, and only a new tap sends. Never a send.
    public func settleAlarmStep(expectedScope: String, operationID: String, reading: HaStateReading,
                                requestedAt: Date, now: Date = .now) throws -> HaStoreSnapshot? {
        let done = try transactCommands { state -> (changed: Bool, value: Bool) in
            if let operation = state.alarmOperation, operation.isUnsentDisarm {
                guard state.scope == expectedScope, operation.id == operationID, let recheck = operation.recheckAt, requestedAt >= recheck,
                      let observed = alarmObservation(reading, entityID: operation.entityID),
                      !["unavailable", "unknown"].contains(observed.state) else { return (false, false) }
                state.keep(reading)
                state.alarmOperation = nil      // the card's number stays: its other keys are right
                state.alarmEndedAt = now
                if alarmAvailableActions(observed).contains(.disarm) { state.disarmHold = (state.disarmHold ?? KeyHold()).resting(from: now) }
                return (true, true)
            }
            guard state.scope == expectedScope, let operation = state.alarmOperation, operation.id == operationID, operation.isAlarmStep,
                  operation.pending || operation.sendUncertain == true || operation.afterUnanswered == true, let sent = operation.dispatchedAt, requestedAt >= sent,
                  let observed = alarmObservation(reading, entityID: operation.entityID) else { return (false, false) }
            state.keep(reading)
            guard operation.alarmAnswered(by: observed.state, requestedAt: requestedAt) else {
                guard operation.isUnansweredDisarm, let recheck = operation.recheckAt, requestedAt >= recheck,
                      alarmReadsOn(observed.state) else { return (true, false) }
                state.alarmOperation = nil      // the card's number stays, as above
                state.alarmEndedAt = now
                state.disarmUnanswered = true
                state.disarmHold = (state.disarmHold ?? KeyHold()).resting(from: now)
                return (true, true)
            }
            // The siren says nothing about the Arm itself.
            state.lateArm = LateArm.after(operation, answered: observed.state != "triggered", at: now, state.lateArm)
            state.alarmOperation = nil
            if operation.pending { state.restDisarm(after: operation, at: now) }
            state.alarmEndedAt = reading.checkedAt
            // Beside an Arm without an answer the card may already have a working Disarm: tapped at this moment it still counts.
            // Only a Disarm does, and its wait goes on, so a second tap on Arm sends nothing. While the Arm ran the card's Disarm
            // was dimmed: that one sends nothing.
            if !operation.pending, AlarmAction(rawValue: operation.action)?.isArm == true { state.renumberKeepingDisarm() } else { state.alarmRevision = UUID().uuidString }
            return (true, true)
        }
        return done.value ? done.snapshot : nil
    }
}

/// The card at the action's return waits at most this long for the home.
public let alarmReturnReadLimit: TimeInterval = 1

extension HaCommandState {
    /// Disarm comes where Arm was tapped, now soon after the tap: a second tap there must not turn the alarm off again. Never in
    /// the entry delay or while it goes off (`disarmRests`).
    fileprivate mutating func restDisarm(after operation: AlarmOperation, at now: Date) {
        guard AlarmAction(rawValue: operation.action)?.isArm == true else { return }
        disarmHold = (disarmHold ?? KeyHold()).resting(from: now)
    }
}

/// The card's own Arm or Disarm ended just before `now`, so the card being made is the one at its action's return.
func alarmEndIsNew(_ context: HaStoreSnapshot, now: Date) -> Bool {
    guard let ended = context.alarmEndedAt, abs(now.timeIntervalSince(ended)) < 3 else { return false }
    // Not an end past the limit, which a later reading or "Check again" writes, and not once somebody has tapped "Check again": that
    // card comes after the action's return and waits as usual.
    if let operation = context.alarmOperation,
       operation.recheckAt != nil || ended.timeIntervalSince(operation.startedAt) > alarmStepLimit { return false }
    return lastEndIsAlarmStep(context)
}

/// What ended last on the card was its Arm or Disarm, and nothing runs since.
private func lastEndIsAlarmStep(_ context: HaStoreSnapshot) -> Bool {
    context.alarmOperation.map { $0.isAlarmStep && !$0.pending } ?? (context.alarmEndedAt != nil)
}

/// The card's last Arm or Disarm that ended was a Disarm, and nothing runs since.
func lastEndIsDisarm(_ context: HaStoreSnapshot) -> Bool {
    if let operation = context.alarmOperation { return operation.action == AlarmAction.disarm.rawValue && !operation.pending }
    guard let id = context.config?.entityId, let panel = context.readings[id].flatMap({ alarmObservation($0, entityID: id) }) else { return false }
    return panel.state == AlarmAction.disarm.target
}

/// When that card's devices are asked for again, or nil: this card's own reading, begun at `now`, has them all.
func alarmReadsAgainAt(_ context: HaStoreSnapshot, now: Date) -> Date? {
    guard alarmEndIsNew(context, now: now), let config = context.config else { return nil }
    let others = (config.hasLock ? [config.lockId] : []) + [garageSelectedID(config)].compactMap { $0 } + alarmHouseDoorIDs(config)
    let hasAll = ([config.entityId] + others).allSatisfy { id in context.readings[id].map { $0.checkedAt >= now } == true }
    return hasAll ? nil : now.addingTimeInterval(alarmArmingReadAgain)
}

/// The alarm's state for a running Arm or Disarm, as the card asks for it before it is drawn; nil: not asked, or no answer in
/// time. One whose request left not long ago may be at its action's return: it is asked at once, and waited for only
/// shortly, however long the way to the request took. Later it is asked from `settleAfter` on, with the usual patience.
public func alarmStateForRunningStep(_ operation: AlarmOperation, now: Date, settleAfter: TimeInterval, limit: TimeInterval = alarmReturnReadLimit,
                                     read: @escaping @Sendable () async throws -> String) async throws -> String? {
    if let sent = operation.dispatchedAt, now.timeIntervalSince(sent) < 10 {
        return await withinTimeLimit(limit) { try? await read() }      // no answer yet: the card says so
    }
    guard now.timeIntervalSince(operation.startedAt) >= settleAfter else { return nil }
    return try await read()
}

/// What the card reads before it is drawn. Right after an Arm's or Disarm's end that card is the only one iOS draws for sure, so each
/// device has only `limit` to answer. What came is kept; a silent one is last known, as after any reading that failed.
public func alarmReadingsForCard(_ context: HaStoreSnapshot, now: Date, limit: TimeInterval = alarmReturnReadLimit,
                                 request: (@Sendable (String) async throws -> String)? = nil) async -> AlarmFetchResult {
    if !alarmEndIsNew(context, now: now), lockEndIsNew(context, now: now), let config = context.config {
        return await alarmReadingsAfterLock(context, config: config, now: now, limit: limit, request: request)
    }
    guard alarmEndIsNew(context, now: now), let config = context.config else {
        return await fetchAlarmReadings(context.config, previous: context.readings, now: now, request: request)
    }
    let result = await fetchAlarmReadings(config, previous: context.readings, now: now) { id in
        try await alarmAnswer(within: limit) {
            if let request { return try await request(id) }
            return try await HaClient(config).stateJson(id)
        }
    }
    // The look that ended it has just read the alarm: that it can't be reached so soon after (silent, refused or a
    // broken connection: one message for all) puts nothing in doubt. Any other error stands.
    guard context.alarmOperation == nil, result.errors[config.entityId] == friendlyError(URLError(.timedOut)) else { return result }
    return AlarmFetchResult(entityID: result.entityID, lockID: result.lockID, lockName: result.lockName, garageID: result.garageID,
                            readings: result.readings, errors: result.errors.filter { $0.key != config.entityId },
                            houseIDs: result.houseIDs)
}

/// The home's answer; after `limit` it counts as one that never came.
func alarmAnswer(within limit: TimeInterval, _ read: @escaping @Sendable () async throws -> String) async throws -> String {
    let answer = await withinTimeLimit(limit) { () async -> Result<String, any Error>? in
        do { return Result.success(try await read()) } catch { return Result.failure(error) }
    }
    try Task.checkCancellation()
    guard let answer else { throw URLError(.timedOut) }
    return try answer.get()
}

extension HaStoreSnapshot {
    /// The newest reading says entry delay or triggered: Disarm is live at once. "pending" may also be what a panel says for its exit
    /// delay: it ends no rest right after this phone's own Arm (`KeyHold.restsAfterOwnArm`), begins none and makes none longer.
    var disarmUrgent: Bool { disarmUrgent(in: disarmHold) }

    /// The same for the wait a card is drawn with (`alarmWidgetCards`): it may have begun after this was read from the store.
    func disarmUrgent(in hold: KeyHold?) -> Bool {
        guard let id = config?.entityId, let panel = readings[id].flatMap({ alarmObservation($0, entityID: id) }) else { return false }
        return panel.state == "triggered" || (panel.state == "pending" && hold?.restsAfterOwnArm != true)
    }

    /// Disarm just took the place of another key (`AlarmKeyHolds.disarm`) and takes no tap yet.
    public func disarmRests(at date: Date) -> Bool { disarmHold?.holds(at: date) == true && !disarmUrgent }

    /// From when on the card says "Was arming": the panel's exit delay has passed, and no newer reading came. Counted from its
    /// last change, but never sooner than `alarmArmingGrace` after the reading, nor later than one full count after it (the
    /// home's clock may be wrong). nil: it wasn't arming, or an Arm or Disarm of the card's own still has the word.
    var alarmWasArmingAt: Date? {
        guard alarmOperation.map({ $0.pending || $0.isAlarmStep }) != true, let id = config?.entityId, let reading = readings[id],
              let panel = alarmObservation(reading, entityID: id), panel.state == "arming" else { return nil }
        let count = alarmExitDelay(reading.json).map { $0 + alarmArmingGrace } ?? alarmArmingUnreported
        let left = (panel.lastChanged ?? reading.checkedAt).addingTimeInterval(count).timeIntervalSince(reading.checkedAt)
        return reading.checkedAt.addingTimeInterval(max(alarmArmingGrace, min(count, left)))
    }
}

extension AlarmSnapshot {
    /// "Was arming", grey: only the word, its line and the colour. Disarm and every other key stay. A failed reading keeps its line.
    func wasArming() -> AlarmSnapshot {
        var next = self
        next.stateWord = "Was arming"
        next.tone = .offline
        if error == nil { next.detail = railOldDataLine }
        return next
    }
}

extension AlarmProgressTimeline {
    /// With what an Arm or Disarm needs: the same card a few times while it runs, no answer drawn just after the limit once
    /// it was sent, and the next reading. While the panel is arming, a reading when its exit delay ends, otherwise a minute later,
    /// also after a failed one, for 5 minutes at most, and "Was arming" planned for when the exit delay has passed. After its end the same card a few times
    /// more, the last after 2 minutes, and each second at first. So the new card doesn't depend on the end of the key's action alone.
    func addingAlarmStep(_ context: HaStoreSnapshot, now: Date) -> AlarmProgressTimeline {
        var dates = redraws + [context.alarmWasArmingAt].compactMap { $0 }, reload = reloadAt
        if let ended = context.alarmEndedAt, context.alarmOperation?.pending != true {
            dates += (KeyHold.redraws + (lastEndIsAlarmStep(context) ? alarmEndRedraws : [])).map(ended.addingTimeInterval)
        }
        for read in [context.lateArmRead(after: now), context.disarmedRead(after: now)].compactMap({ $0 }) { reload = min(reload ?? read, read) }
        if let old = context.lateArmOldAt { dates.append(old) }
        if let read = context.entryDelayRead(after: now) { reload = min(reload ?? read, read) }
        if let operation = context.alarmOperation, operation.isAlarmStep, operation.pending {
            let after = { (seconds: TimeInterval) in operation.startedAt.addingTimeInterval(seconds) }
            dates += alarmStepRedraws.map(after)
            if operation.dispatchedAt != nil { dates.append(after(alarmStepLimit + 1)) }
            if let sent = operation.dispatchedAt {
                dates.append(after(alarmUnconfirmedAfter))
                dates += alarmWaitRedraws.map(sent.addingTimeInterval)
            }
            if let next = alarmStepReads.map(after).first(where: { $0 > now }) { reload = min(reload ?? next, next) }
        } else if let id = context.config?.entityId, let reading = context.readings[id],
                  let panel = alarmObservation(reading, entityID: id), panel.state == "arming",
                  let changed = panel.lastChanged, abs(now.timeIntervalSince(changed)) < alarmArmingReadsFor {
            let over = alarmExitDelay(reading.json).map { changed.addingTimeInterval($0 + alarmArmedReadAfter) }
            let next = [over, now.addingTimeInterval(alarmArmingReadAgain)].compactMap { $0 }.filter { $0 > now }.min()
            reload = [reload, next].compactMap { $0 }.min()
        }
        if let again = alarmReadsAgainAt(context, now: now) { reload = min(reload ?? again, again) }
        return AlarmProgressTimeline(redraws: Set(dates.filter { $0 > now }).sorted(), reloadAt: reload.map { max($0, now.addingTimeInterval(1)) })
    }
}
