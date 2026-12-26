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

/// The widget's cards from `now`: `first`, then the same record at each date it is drawn again. After this card's own
/// Arm, Disarm is dimmed as long as it takes no tap, and drawn bright by an entry of its own. If iOS draws that one late,
/// the dimmed key works all the same. `handedOver`: when iOS gets the cards, after the read that began at `now`. Arm's hold
/// counts from there in the store, so its redraws and its bright entry do too.
public func alarmWidgetCards(_ first: AlarmSnapshot, _ context: HaStoreSnapshot, now: Date, handedOver: Date? = nil,
                             zone: TimeZone = .current, locale: Locale = .current) -> [(at: Date, card: AlarmSnapshot)] {
    let bright = context.drawnKeys?.ownArmAt?.addingTimeInterval(AlarmDrawnKeys.ownArmHolds)
    // What the store will hold once this timeline is noted: the hold may only begin with it.
    let handed = max(handedOver ?? now, now)
    let keys = (context.drawnKeys ?? AlarmDrawnKeys()).drawing([(at: now, card: first)], now: handed)
    let armFrom = keys.armHeldUntil.map { HearthTimeFormatter.shortTime(armSaidFrom($0), locale: locale, timeZone: zone) }
    func dimming(_ card: AlarmSnapshot, at date: Date) -> AlarmSnapshot {
        if keys.holdsArm(at: max(date, handed)), card.actions.contains(where: \.isArm) {
            var card = card
            card.armDimmed = true
            card.armFrom = armFrom
            return card
        }
        guard let bright, let tapped = context.drawnKeys?.ownArmAt, tapped <= date, date < bright, card.actions.contains(.disarm),
              !alarmGoingOff(context.config.flatMap { context.readings[$0.entityId] }) else { return card }
        var card = card
        card.disarmDimmed = true
        return card
    }
    let start = dimming(first, at: now)
    var held: [Date] = []
    if start.armDimmed == true, let from = keys.armHeldFrom, let until = keys.armHeldUntil {
        held = AlarmDrawnKeys.armHeldRedraws.map(from.addingTimeInterval).filter { $0 > now && $0 < until } + [until]
    } else if first.requestScope == context.scope, ownAlarmCommandEnded(context, at: handed) {
        // Not past an exit delay: only a new reading may say then that it didn't arm.
        let arming = context.alarmOperation.flatMap { armArmingUntil($0, reading: context.readings[$0.entityID]) } ?? .distantFuture
        held = AlarmDrawnKeys.armHeldRedraws.map(handed.addingTimeInterval).filter { $0 < arming }
    }
    let dates = Set(alarmProgressTimeline(context, now: now).redraws + held + (start.disarmDimmed == true ? [bright].compactMap { $0 } : []))
    return [(at: now, card: start)] + dates.sorted().map { (at: $0, card: dimming(alarmCurrentFeedback(first, context: context, now: $0, zone: zone, locale: locale), at: $0)) }
}

/// This card's own Disarm or Arm is over, whatever came of it: iOS can keep the old card over a failure (QA-532). The store
/// keeps a failed one; of an Arm that worked only its tap is known.
private func ownAlarmCommandEnded(_ context: HaStoreSnapshot, at date: Date) -> Bool {
    if let last = context.alarmOperation { return !last.pending && last.entityID == context.config?.entityId }
    return context.drawnKeys?.ownArmAt.map { (0..<alarmCommandLimit).contains(date.timeIntervalSince($0)) } ?? false
}

/// The time a card names for held Arm keys: the full minute after `until`, and a second is kept for writing the hold down.
/// So they are never still held at the time it promises.
func armSaidFrom(_ until: Date) -> Date {
    Date(timeIntervalSince1970: ((until.timeIntervalSince1970 + 1) / 60).rounded(.up) * 60)
}

extension AlarmSnapshot {
    /// What VoiceOver adds to the name of a held Arm key.
    public var armUnavailable: String { ", unavailable" + (armFrom.map { " until \($0)" } ?? "") }

    /// "Arm from 5:24 PM", in place of the line that says since when the alarm is off and of no other: a failure or a
    /// card without a reading keeps its words.
    var armFromLine: String? {
        guard armDimmed == true, let armFrom, detail.hasPrefix(eventWord("disarmed")) else { return nil }
        return "Arm from \(armFrom)"
    }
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
