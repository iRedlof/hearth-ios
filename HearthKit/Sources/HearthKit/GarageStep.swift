import Foundation

/// Less than this left of a window is its end (a sum of 1.2 s polls lands a hair short of 30 s).
let widgetStepClockSlack: TimeInterval = 0.001

/// How a garage widget step ended.
public enum GarageStepResult: Equatable, Sendable {
    /// Home Assistant reports the target (open, closed, or a resting state after Stop).
    case confirmed
    /// The card's binding moved on (a new selection, another command): nothing more is said.
    case obsolete
    /// The door could not take the command at the pre-send read (moving, unsupported).
    case rejected
    /// The one send was refused or errored, with why: "Didn't open", with Try again.
    case refused(String)
    /// The window ended with no target from HA: "No answer from the garage", with Check again.
    case noAnswer
    /// Its dispatch deadline passed before it was sent, so it never was (F-62): "Open wasn't sent".
    case notSent
    /// Home Assistant answered 401 while the sign-in is good, and the door hasn't moved (QA-193): "Open wasn't
    /// sent", and for a Close's alert a refusal like any other.
    case refusedNotSent
    /// The same 401, and the read after it told nothing: "No answer from the garage", and for a Close's alert a
    /// refusal like any other.
    case refusedUnconfirmed
    /// A Close whose final read at the window's end found the door open (or stopped, or
    /// unchanged): a definite failure, "Garage didn't close", with Try again (roadmap "Garage
    /// Close at the 60 s window"). An Open never ends this way: it keeps its own no answer.
    case didntClose
}

/// The garage's step from a widget key (roadmap "Garage failure copy", Android `GarageProgress`):
/// a live pre-send read, exactly one send, `sent` right after it (the intent returns there, so
/// WidgetKit draws the ring at once), then a read every 2 s across the 60 s window from the tap
/// (`startedAt`) and one last read at its end. Only HA's target state confirms, read after the
/// send; a failed or unreadable poll is skipped, never a reason to stop or to send again.
///
/// It never sends twice: a re-send is only ever a new step from a deliberate Try again.
public func runGarageStep(entityID: String, action: String, startedAt: Date,
                          ownedStopTakeover: Bool = false,
                          isCurrent: @Sendable () -> Bool,
                          claimDispatch: @Sendable (_ preflightEnded: Date) throws -> WidgetDispatchClaim,
                          read: @Sendable () async throws -> HaStateReading,
                          send: @Sendable (DoorCommand) async throws -> Void,
                          sent: @Sendable () async -> Void = {},
                          deliveryUnknown: @Sendable () async -> Void = {},
                          observe: @Sendable (HaStateReading) async throws -> Void = { _ in },
                          sleep: @Sendable (TimeInterval) async throws -> Void,
                          now: @Sendable () -> Date = { .now }) async throws -> GarageStepResult {
    guard let target = doorTarget(entityID: entityID, action: action) else { return .rejected }
    guard isCurrent() else { return .obsolete }
    try Task.checkCancellation()
    let initial = try await read()
    let preflightDone = now()
    guard isCurrent() else { return .obsolete }
    let stopTakeover = ownedStopTakeover && target.action == .stop
    guard validatedDoorObservation(initial, entityID: entityID, now: now(),
            allowUnknownGarageState: stopTakeover) != nil else {
        throw HaError("Couldn't read the selected door")
    }
    try await observe(initial)
    try Task.checkCancellation()
    guard isCurrent() else { return .obsolete }
    if target.action != .stop, let door = doorFromState(initial.json), target.action.done(door.state) {
        return .confirmed
    }
    guard let command = validatedDoorCommand(initial, entityID: entityID, action: action,
            now: now(), ownedStopTakeover: stopTakeover) else { return .rejected }
    // The store's claim, at send time: past the dispatch deadline the command is never sent.
    switch try claimDispatch(preflightDone) {
    case .claimed: break
    case .late: return .notSent
    case .notCurrent: return .obsolete
    }
    let dispatchedAt = now()
    try Task.checkCancellation()
    var uncertain = false
    do {
        try await send(command)
        await sent()
    } catch let error as CancellationError {
        throw error
    } catch {
        // A send cut off by the step's own cancellation (iOS took the time back) is not HA's refusal.
        if Task.isCancelled { throw CancellationError() }
        switch widgetSendFailure(error) {
        case .notSent: return .notSent
        case .refused(let message): return .refused(message)
        case .refusedNotSent:
            // A 401 can come after the door already started (a permission missing inside its template).
            let reading = try? await read()
            let door = reading.flatMap { doorCommandObservation($0, entityID: entityID, now: now()) }
            switch refusedReading(door?.state, from: doorFromState(initial.json)?.state,
                                  done: door.map { command.action.done($0.state) } ?? false, moving: command.action.moving(door?.state)) {
            case .done:
                if let reading { try await observe(reading) }
                return .confirmed
            case .unchanged: return .refusedNotSent
            case .unknown: return .refusedUnconfirmed
            case .moving:
                if let reading { try await observe(reading) }   // then read on, as after any send
            }
        case .deliveryUnknown:
            // It may have reached HA: keep reading, end as no answer, never Try again.
            uncertain = true
            await deliveryUnknown()
        }
    }
    let timing = WidgetProgressAction(garage: action)?.timing ?? WidgetProgressAction.garageOpen.timing
    let deadline = startedAt.addingTimeInterval(timing.deadline)
    let poll = WidgetProgressAction.garageOpen.pollInterval
    // The last poll's state (nil: it got no answer): a Close's final read decides its ending.
    var finalState: String?
    while true {
        try Task.checkCancellation()
        guard isCurrent() else { return .obsolete }
        let left = deadline.timeIntervalSince(now())
        guard left > widgetStepClockSlack else {
            // Close at the window: open (stopped, unchanged) is a definite failure; closing or no
            // answer to the read is no answer, its safety follow-up deferred (`garageCloseFollowUp`).
            // (M1: `opening` at the window is not closed either.) After a send of unknown
            // delivery it is always no answer: a Try again could reverse a moving door.
            let notClosed = ["open", "opening"].contains(finalState ?? "")
            return command.action == .close && notClosed && !uncertain ? .didntClose : .noAnswer
        }
        // The last poll lands on the window's end, so a door that gets there late still counts.
        try await sleep(min(poll, left))
        try Task.checkCancellation()
        guard isCurrent() else { return .obsolete }
        finalState = nil
        guard let reading = try? await read() else { continue }
        guard isCurrent() else { return .obsolete }
        guard reading.checkedAt >= dispatchedAt,
              let observed = doorCommandObservation(reading, entityID: entityID, now: now()) else { continue }
        finalState = observed.state
        try await observe(reading)
        if command.action.done(observed.state) { return .confirmed }
    }
}

extension DoorAction {
    /// The door is on its way to this action's end.
    func moving(_ state: String?) -> Bool { self == .open ? state == "opening" : self == .close && state == "closing" }
}

/// Whether a Close's scheduled "Can't confirm the garage closed" goes with this ending: it closed, or nothing
/// was sent. A refusal keeps it until "Garage didn't close" replaces it.
public func garageCloseCancelsUnconfirmed(_ result: GarageStepResult) -> Bool { result == .confirmed || result == .notSent }

/// After a Close's no answer (its final read found it still closing, or got no answer), the safety
/// follow-up is deferred, not dropped (roadmap "Garage Close at the 60 s window"): a later read that
/// finds the door open is "Garage didn't close"; one that finds it closed ends it; if the state is
/// still unknown `garageCloseFollowUpFor` after the window, the owner is told anyway.
public enum GarageCloseFollowUp: Equatable, Sendable {
    /// Nothing yet: keep waiting for a read.
    case waiting
    /// A later read found the door open: "Garage didn't close · Try again", and the notification.
    case didntClose
    /// A later read found it closed: the follow-up ends, nothing to say.
    case closed
    /// Still unknown at the bound: "Can't confirm the garage closed · Check again".
    case unconfirmed
}

/// How long after the window a Close's deferred follow-up waits for a known state.
public let garageCloseFollowUpFor: TimeInterval = 120

/// The deferred follow-up of a Close that ended as no answer, given the newest garage reading.
/// Nil: this operation has none (an Open, another ending, or it already ran).
public func garageCloseFollowUp(_ operation: DoorOperation, reading: HaStateReading?, now: Date) -> GarageCloseFollowUp? {
    guard operation.stepAction == .garageClose, operation.outcome == .noAnswer, operation.followUpDone != true,
          let until = operation.followUpUntil, let ended = operation.endedAt else { return nil }
    if let reading, reading.entityID == operation.entityID, reading.checkedAt > ended,
       let door = doorFromState(reading.json), door.id == operation.entityID {
        // Open, stopped (a stopped cover reports open) or going up again: not closed.
        if ["open", "opening"].contains(door.state) { return .didntClose }
        if door.state == "closed" { return .closed }
    }
    return now >= until ? .unconfirmed : .waiting
}

/// The notification the safety follow-up posts, when Safety alerts is on.
/// When a Close's "Can't confirm the garage closed" is due: the window + `garageCloseFollowUpFor`
/// from the tap, scheduled with the system at the step's start (#222 review I4); nil for any other.
public func garageCloseUnconfirmedAt(_ operation: DoorOperation) -> Date? {
    guard operation.stepAction == .garageClose else { return nil }
    return operation.startedAt.addingTimeInterval(WidgetProgressAction.garageClose.timing.deadline + garageCloseFollowUpFor)
}

public enum GarageSafetyText {
    /// One identifier for the posted "Garage didn't close", so a later one replaces it.
    public static let didntCloseID = "safety-garage-close"
    public static let didntClose = "Garage didn't close"
    public static let didntCloseBody = "Tap to check"
    public static let unconfirmed = "Can't confirm the garage closed"
    public static let unconfirmedBody = "Check again"
    /// Then the Close's id.
    public static let unconfirmedPrefix = "safety-garage-close-unconfirmed-"
}

/// The held ending a garage step reaches at its window's end from the newest reading kept for it
/// (see `lockWindowOutcome`): a Close whose door reads open is Garage didn't close; else no answer.
/// Only a reading taken after the send decides (#222 review I1); with none, or after a send of
/// unknown delivery, it is no answer.
public func garageWindowOutcome(_ step: WidgetProgressAction, reading: HaStateReading?, entityID: String,
                                dispatchedAt: Date?, sendUncertain: Bool = false) -> WidgetHeldOutcome {
    guard step == .garageClose, !sendUncertain, let dispatchedAt, let reading, reading.checkedAt > dispatchedAt,
          let door = doorFromState(reading.json), door.id == entityID,
          ["open", "opening"].contains(door.state) else { return .noAnswer }
    return .wrongEnd
}
