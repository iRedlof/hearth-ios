import Foundation

// The front door's Lock and Unlock stay until their end is written, as a Disarm does: iOS draws a card for sure only when the
// key's action returns, so that card has to show the end. What comes after it is only a bonus.

/// At most this long once the request is on its way. A lock is usually done by then (`WidgetProgressAction.timing`).
public let lockEndWait: Duration = .seconds(8)
/// So long after the step's end its card is drawn again: the same card, entries of the one timeline, no reading. The first leaves
/// iOS time to have the card itself.
let lockEndRedraws: [TimeInterval] = [doorStepRunningRedraw] + (1...8).map(TimeInterval.init)
/// The same while the step runs, so long after its request left: from the latest return of its action on.
let lockWaitRedraws: [TimeInterval] = (1...8).map { TimeInterval($0) + TimeInterval(lockEndWait.components.seconds) }

/// The front door's step ended just before `now`, so the card being made is the one at its action's return. Not an end that comes
/// later than an action stays, and not once somebody has tapped "Check again".
func lockEndIsNew(_ context: HaStoreSnapshot, now: Date) -> Bool {
    guard let ended = context.lockEndedAt, abs(now.timeIntervalSince(ended)) < 3 else { return false }
    guard let operation = context.alarmOperation else { return true }
    return operation.stepAction != nil && !operation.pending && operation.recheckAt == nil
        && ended.timeIntervalSince(operation.startedAt) < WidgetProgressAction.lock.timing.deadline
}

/// The lock's state for a running Lock or Unlock, as the card asks for it before it is drawn; nil: not asked, or no answer in time.
/// A step whose request left not long ago may be at its action's return, so it is waited for only shortly.
public func lockStateForRunningStep(_ operation: AlarmOperation, now: Date, settleAfter: TimeInterval, limit: TimeInterval = alarmReturnReadLimit,
                                    read: @escaping @Sendable () async throws -> String) async throws -> String? {
    guard now.timeIntervalSince(operation.startedAt) >= settleAfter else { return nil }
    guard let sent = operation.dispatchedAt,
          now.timeIntervalSince(sent) < TimeInterval(lockEndWait.components.seconds) + 4 else { return try await read() }
    return await withinTimeLimit(limit) { try? await read() }      // no answer yet: the card says so
}

/// What the card reads right after the front door's end: each device has only `limit` to answer, so none holds the card up. What came
/// is kept, and a silent one is asked for again (`lockReadsAgainAt`). A silent garage or house door is last known, as after any reading
/// that failed. The alarm and the lock keep their last reading with that reading's own time, so Disarm stays a key; without a reading,
/// and for any other error, they are an error too.
func alarmReadingsAfterLock(_ context: HaStoreSnapshot, config: HaConfig, now: Date, limit: TimeInterval,
                            request: (@Sendable (String) async throws -> String)?) async -> AlarmFetchResult {
    let result = await fetchAlarmReadings(config, previous: context.readings, now: now) { id in
        try await alarmAnswer(within: limit) {
            if let request { return try await request(id) }
            return try await HaClient(config).stateJson(id)
        }
    }
    let silent = friendlyError(URLError(.timedOut))
    let keepsReading = { (id: String) in
        [config.entityId, config.lockId].contains(id) && result.readings[id] != nil && context.failures[id] == nil
    }
    return AlarmFetchResult(entityID: result.entityID, lockID: result.lockID, lockName: result.lockName, garageID: result.garageID,
                            readings: result.readings,
                            errors: result.errors.filter { $0.value != silent || !keepsReading($0.key) },
                            houseIDs: result.houseIDs)
}

/// When that card's devices are asked for again, or nil: this card's own reading, begun at `now`, has them all.
func lockReadsAgainAt(_ context: HaStoreSnapshot, now: Date) -> Date? {
    guard lockEndIsNew(context, now: now), let config = context.config else { return nil }
    let ids = [config.entityId] + (config.hasLock ? [config.lockId] : []) + [garageSelectedID(config)].compactMap { $0 } + alarmHouseDoorIDs(config)
    let hasAll = ids.allSatisfy { id in context.readings[id].map { $0.checkedAt >= now } == true }
    return hasAll ? nil : now.addingTimeInterval(alarmArmingReadAgain)
}
