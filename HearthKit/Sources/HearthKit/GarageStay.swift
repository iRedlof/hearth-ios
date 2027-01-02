import Foundation

// The garage's Open and Close stay until the home has answered the command and the door has been looked at once: iOS draws a card for
// sure only when the key's action returns, so that card shows a refusal, or a door that is there already. While the door moves the card
// says so by itself. The end of the way asks for a card of its own, which iOS may bring later.

/// At most this long once the request is on its way.
public let garageEndWait: Duration = .seconds(4)
/// The first looks at the door after its request, each so long after the one before; then one every `pollInterval`.
public let garageStepPauses: [TimeInterval] = [0, 0.3, 0.5, 1, 1]
/// While the door moves its card is drawn again so long after the request left: entries of the one timeline, no reading. From the latest
/// return of its action on.
let garageWaitRedraws: [TimeInterval] = (1...8).map { TimeInterval($0) + TimeInterval(garageEndWait.components.seconds) }

/// Whether this look, taken after the request left, leaves the step running: the action has seen enough. A door that is there already ends
/// the step, and the action waits until that is written.
public func garageStepRunsOn(_ operation: DoorOperation, reading: HaStateReading) -> Bool {
    guard operation.stepAction != nil, let action = DoorAction(rawValue: operation.action), let sent = operation.dispatchedAt, reading.checkedAt >= sent,
          let door = doorFromState(reading.json), door.id == operation.entityID else { return false }
    return !action.done(door.state)
}

/// The door's state for a running Open or Close, as the card asks for it before it is drawn; nil: not asked, or no answer in time. A step
/// whose request left not long ago may be at its action's return, so it is waited for only shortly.
public func garageStateForRunningStep(_ operation: DoorOperation, now: Date, settleAfter: TimeInterval, limit: TimeInterval = alarmReturnReadLimit,
                                      read: @escaping @Sendable () async throws -> String) async throws -> String? {
    guard now.timeIntervalSince(operation.startedAt) >= settleAfter else { return nil }
    guard let sent = operation.dispatchedAt,
          now.timeIntervalSince(sent) < TimeInterval(garageEndWait.components.seconds) + 4 else { return try await read() }
    return await withinTimeLimit(limit) { try? await read() }      // no answer yet: the card says so
}
