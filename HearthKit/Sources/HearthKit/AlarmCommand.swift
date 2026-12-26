import Foundation

public struct AlarmCommand: Sendable, Equatable {
    public let domain: String
    public let service: String
    public let entityID: String
    public let target: String
}

private func alarmTarget(entityID: String, action: String) -> AlarmCommand? {
    if entityID.hasPrefix("alarm_control_panel."), entityID.count > "alarm_control_panel.".count,
       let action = AlarmAction(rawValue: action) {
        return AlarmCommand(domain: "alarm_control_panel", service: action.service,
            entityID: entityID, target: action.target)
    }
    if entityID.hasPrefix("lock."), entityID.count > "lock.".count, let action = LockAction(rawValue: action) {
        return AlarmCommand(domain: "lock", service: action.service, entityID: entityID, target: action.target)
    }
    return nil
}

/// A response's envelope and raw entity identity must both match the rendered command target.
public func alarmObservation(_ reading: HaStateReading, entityID: String) -> AlarmState? {
    guard reading.entityID == entityID, let state = AlarmState.fromJson(reading.json),
          state.entityID == entityID else { return nil }
    return state
}

/// Capability checks apply to arming modes; basic lock/unlock and disarm have no feature bit.
/// HA's server-side default code is deliberately left to HA rather than guessed from code_format.
public func alarmCommand(_ reading: HaStateReading, entityID: String, action: String) -> AlarmCommand? {
    guard let command = alarmTarget(entityID: entityID, action: action),
          let state = alarmObservation(reading, entityID: entityID) else { return nil }
    if command.domain == "alarm_control_panel" {
        guard let action = AlarmAction(rawValue: action),
              alarmAvailableActions(state).contains(action) || (action == .armNight && canArmNight(state)) else { return nil }
    } else {
        guard lockActionFor(state.state)?.rawValue == action else { return nil }
    }
    return command
}

/// Night has no key on the alarm card, so `alarmAvailableActions` never lists it; Goodnight sends it.
private func canArmNight(_ state: AlarmState) -> Bool {
    state.state == "disarmed" && state.supportedFeatures.map { $0 & 4 != 0 } ?? false
}

public enum AlarmActionResult: Sendable, Equatable {
    case confirmed, obsolete, rejected, unconfirmed
    /// Home Assistant answered 401 (QA-193) and no read says how it ended: it started and never got there, or the
    /// read told nothing. Nothing may send it again (`alarmSafetyRetryApplies`).
    case refusedUnconfirmed
    /// An Arm Home Assistant refused, and the panel is armed another way or going off: this state. Someone else's.
    case refusedLeft(String)
}

/// When the card looks at the panel after its Arm: seconds before each look. The first come early, so a quick home's
/// "Armed" is there before the key's action ends (`ArmHandoff.quick`). About 20 s in all, as with ten looks 2 s apart.
public let armCardLooks: [TimeInterval] = [0.3, 0.5, 1.2] + Array(repeating: 2, count: 9)

/// Reads live state, posts at most once, then observes the bound entity until its exact target.
/// Transition states and HTTP acknowledgement never stand in for confirmed security telemetry.
/// `lateArm`: an Arm from before may still arm the panel (`CardDisarm`). The command then goes whatever the
/// panel reads, once. "disarmed" confirms it only after a reading that showed the Arm, or once it can't arm
/// the panel any more: before that the panel may only be behind.
/// `endsWhileArming`: a look that shows the panel arming ends it as unconfirmed, not only the last look.
/// `waitForLook`: the wait before look 0, 1, … after the command, instead of `wait`. The reads after a refusal keep `wait`.
@discardableResult
public func executeAlarmAction(entityID: String, action: String,
                              isCurrent: @Sendable () -> Bool,
                              read: @Sendable () async throws -> HaStateReading,
                              send: @Sendable (AlarmCommand) async throws -> Void,
                              observe: @Sendable (HaStateReading) async throws -> Void = { _ in },
                              wait: @Sendable () async throws -> Void,
                              waitForLook: (@Sendable (Int) async throws -> Void)? = nil,
                              endsWhileArming: Bool = false,
                              confirmationAttempts: Int = 10, lateArm: LateArm? = nil) async throws -> AlarmActionResult {
    guard let target = alarmTarget(entityID: entityID, action: action) else { return .rejected }
    guard isCurrent() else { return .obsolete }
    try Task.checkCancellation()
    let initial = try await read()
    guard isCurrent() else { return .obsolete }
    guard let state = alarmObservation(initial, entityID: entityID) else { throw HaError("Couldn't read the selected device") }
    try await observe(initial)
    try Task.checkCancellation()
    guard isCurrent() else { return .obsolete }
    if state.state == target.target, lateArm == nil { return .confirmed }
    guard let command = lateArm == nil ? alarmCommand(initial, entityID: entityID, action: action) : target else { return .rejected }
    var refused = false
    do { try await send(command) } catch where widgetSendFailure(error) == .refusedNotSent {
        // A 401 can come after the change already started (a permission missing inside its template): one read decides.
        // For the alarm up to three, as Home Assistant can be behind the panel.
        // Not with an Arm still to land: "disarmed" may be from before it, so the readings below decide.
        let alarm = AlarmAction(rawValue: action)
        let reading: HaStateReading? = if lateArm != nil { nil } else if let alarm {
            try await readAfterRefusal(entityID, of: alarm, isCurrent: isCurrent, read: read, observe: observe, wait: wait)
        } else { try? await read() }
        let after = reading.flatMap { alarmObservation($0, entityID: entityID) }
        guard isCurrent() else { return .obsolete }
        if lateArm != nil { refused = true } else { switch refusedReading(after?.state, from: state.state, done: after?.state == command.target,
                              moving: after.map { alarmMoving($0.state, from: state.state, to: command.target) } ?? false) {
        case .unchanged:
            // For the alarm it is never told as not sent: the 401 may have come after it began.
            guard let alarm else { throw WidgetNotSent() }
            if alarm.isArm { return .refusedUnconfirmed }
            // Its card and Goodnight's notice both tell the last reading: it is still on.
            throw HaError(alarmFailureWord(action))
        case .unknown: return .refusedUnconfirmed
        case .done:
            if alarm == nil, let reading { try await observe(reading) }
            return .confirmed
        case .moving:
            if alarm == nil, let reading { try await observe(reading) }
            refused = true
        } }
    } catch {
        guard case .refused = widgetSendFailure(error) else { throw error }
        // A panel that is off may refuse a late Arm's Disarm: the readings say how it is.
        if lateArm == nil {
            guard let arm = AlarmAction(rawValue: action), arm.isArm else { throw error }
            // It may have been armed a moment before: its state decides, and the Arm isn't sent again.
            guard let last = try await readAfterRefusal(entityID, of: arm, isCurrent: isCurrent, read: read, observe: observe, wait: wait),
                  let left = alarmObservation(last, entityID: entityID)?.state
            else { return .refusedUnconfirmed }
            guard isCurrent() else { return .obsolete }
            switch left {
            case command.target: return .confirmed
            case "disarmed", "disarming": throw error
            case "arming", "pending": refused = true
            default: return .refusedLeft(left)
            }
        }
    }
    var shown = isArmOn(state.state)
    for look in 0..<max(0, confirmationAttempts) {
        // After a refusal a cancel is no answer: the command may have worked, so it isn't offered again.
        do {
            try Task.checkCancellation()
            guard isCurrent() else { return .obsolete }
            if let waitForLook { try await waitForLook(look) } else { try await wait() }
            try Task.checkCancellation()
        } catch where refused { return .refusedUnconfirmed }
        guard isCurrent() else { return .obsolete }
        let settled = lateArm?.mayLand() != true
        let reading: HaStateReading
        do { reading = try await read() } catch where refused { return .refusedUnconfirmed }
        guard isCurrent() else { return .obsolete }
        guard let observed = alarmObservation(reading, entityID: entityID) else { throw HaError("Couldn't read the selected device") }
        try await observe(reading)
        guard isCurrent() else { return .obsolete }
        if observed.state == command.target, settled || shown { return .confirmed }
        // It has arrived: nothing is on its way any more that a Disarm could overtake.
        if endsWhileArming, observed.state == "arming" { return refused ? .refusedUnconfirmed : .unconfirmed }
        if isArmOn(observed.state) { shown = true }
    }
    return refused ? .refusedUnconfirmed : .unconfirmed
}

private let refusedReads = 3

/// The panel after Home Assistant refused `action`, read a few times as it can be behind the panel, and observed.
/// The first reading that shows more than the state before ends it. A cancel ends it with what was read so far.
/// nil: nothing readable.
private func readAfterRefusal(_ entityID: String, of action: AlarmAction, isCurrent: @Sendable () -> Bool,
                              read: @Sendable () async throws -> HaStateReading,
                              observe: @Sendable (HaStateReading) async throws -> Void,
                              wait: @Sendable () async throws -> Void) async throws -> HaStateReading? {
    var last: HaStateReading?
    for number in 0..<refusedReads {
        if number > 0 { do { try await wait() } catch { return last } }
        guard isCurrent() else { return last }
        guard let reading = try? await read(), let state = alarmObservation(reading, entityID: entityID)?.state,
              !["unknown", "unavailable"].contains(state) else { continue }
        try await observe(reading)
        last = reading
        if ["disarmed", "disarming"].contains(state) != action.isArm { return reading }
    }
    return last
}

/// What the one read after a command answered 401 says (QA-193): Home Assistant can refuse after the change
/// already started (a permission missing inside its template).
enum RefusedReading: Equatable {
    case done, moving
    /// As before the command: it wasn't sent.
    case unchanged
    /// No answer, no known state, or another change: nothing says whether it went.
    case unknown
}

func refusedReading(_ after: String?, from start: String?, done: Bool, moving: Bool) -> RefusedReading {
    if done { return .done }
    if moving { return .moving }
    guard let after, after == start, !["unknown", "unavailable"].contains(after) else { return .unknown }
    return .unchanged
}

/// Whether `state` shows the panel or lock on its way to `target` since `start`.
func alarmMoving(_ state: String, from start: String, to target: String) -> Bool {
    guard state != start else { return false }
    switch target {
    case "locked": return state == "locking"
    case "unlocked": return ["unlocking", "opening"].contains(state)
    case "disarmed": return state == "disarming"
    default: return target.hasPrefix("armed") && state == "arming"
    }
}

private func isArmOn(_ state: String) -> Bool { state == "arming" || state.hasPrefix("armed_") }
