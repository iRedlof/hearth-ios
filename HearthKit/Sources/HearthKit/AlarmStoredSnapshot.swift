import Foundation

/// Telemetry, selected door and garage, both action origins and operation feedback come from one
/// locked store read.
public func alarmStoredSnapshot(_ context: HaStoreSnapshot, now: Date = .now,
                                transientError: String? = nil,
                                zone: TimeZone = .current, locale: Locale = .current) -> AlarmSnapshot {
    let result: AlarmFetchResult
    if let config = context.config, config.isComplete {
        let garageID = garageSelectedID(config) ?? ""
        let houseIDs = alarmHouseDoorIDs(config)
        var errors = context.failures.mapValues(\.message)
        let commandFailure = garageCommandFailure(context.doorOperation, entityID: garageID,
                                                  readings: context.readings, failures: context.failures)
        if let transientError {
            errors[config.entityId] = transientError
            if config.hasLock { errors[config.lockId] = transientError }
            if !garageID.isEmpty { errors[garageID] = transientError }
            for id in houseIDs { errors[id] = transientError }
        }
        result = AlarmFetchResult(entityID: config.entityId, lockID: config.hasLock ? config.lockId : "",
            lockName: config.lockName, garageID: garageID, readings: context.readings, errors: errors,
            garageCommandFailure: commandFailure, houseIDs: houseIDs)
    } else { result = AlarmFetchResult(setup: true) }
    var snapshot = result.snapshot(now: now, zone: zone, locale: locale)
    snapshot.haConnected = context.config?.carReady == true
    snapshot.requestScope = context.scope
    snapshot.alarmRevision = context.alarmRevision
    let lockReading = context.config.flatMap { $0.hasLock ? context.readings[$0.lockId] : nil }
    let garageReading = context.config.flatMap(garageSelectedID).flatMap { context.readings[$0] }
    return alarmApplyingDoorOperation(
        alarmApplyingOperation(snapshot, context.alarmOperation, panelReading: context.config.flatMap { context.readings[$0.entityId] },
                               lockReading: lockReading, now: now),
        context.doorOperation, actionRevision: context.doorActionRevision, reading: garageReading, now: now)
}

/// The widget's cards from `now`: `first`, then the same record at each date it is drawn again.
public func alarmWidgetCards(_ first: AlarmSnapshot, _ context: HaStoreSnapshot, now: Date) -> [(at: Date, card: AlarmSnapshot)] {
    [(at: now, card: first)] + alarmProgressTimeline(context, now: now).redraws.map { (at: $0, card: alarmStoredSnapshot(context, now: $0)) }
}

/// Readings can change without a command revision changing; always rebuild at the display sink.
public func alarmCurrentFeedback(_ snapshot: AlarmSnapshot, context: HaStoreSnapshot, now: Date = .now,
                                 zone: TimeZone = .current, locale: Locale = .current) -> AlarmSnapshot {
    let sameBinding = snapshot.requestScope == context.scope && snapshot.alarmRevision == context.alarmRevision
        && snapshot.entityID == context.config?.entityId && snapshot.lockID == (context.config?.hasLock == true ? context.config?.lockId : "")
        && snapshot.garage?.entityID == context.config.flatMap(garageSelectedID)
    let transientErrors = ["Can't save readings · Refresh to retry", "Configuration changed · Refresh to check"]
    let error = sameBinding && snapshot.error.map(transientErrors.contains) == true ? snapshot.error : nil
    return alarmStoredSnapshot(context, now: now, transientError: error, zone: zone, locale: locale)
}
