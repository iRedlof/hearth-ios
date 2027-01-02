import Foundation

/// Pending feedback is persisted independently of the device's actual reported state.
public struct AlarmOperation: Codable, Sendable, Equatable {
    public var id: String
    public var entityID: String
    public var action: String
    public var startedAt: Date
    public var error: String?
    /// A lock step's held ending (`WidgetHeldOutcome`), when, and HA's own last_changed for the
    /// lock then: the held line stands until HA reports the lock changed after it, a deliberate
    /// Check again (`recheckAt`), or a new command.
    public var outcome: WidgetHeldOutcome?
    public var endedAt: Date?
    public var heldSince: Date?
    public var recheckAt: Date?
    /// The store accepted this Unlock as the door's own gated retry of a failed Unlock that left
    /// it jammed, within `unlockRetryWindow`.
    public var jammedRetry: Bool?
    /// The jammed Unlock retry may send until then (the failure's end + `unlockRetryWindow`),
    /// checked again at send time by the dispatch claim.
    public var jammedRetryUntil: Date?
    /// When the store let the step send its one command; nil: never sent.
    public var dispatchedAt: Date?
    /// The send's delivery is unknown (a timeout, a lost connection, a 5xx): no Safety retry.
    public var sendUncertain: Bool?
    /// Safety alerts' background Lock retry (F-59) is running for this held step: the card reads
    /// "Still locking" and takes no tap but a Disarm until it ends.
    public var retrying: Bool?
    /// The Safety retry's last sign of life (its start, each attempt, each claimed send): it holds
    /// the card at most `widgetSafetyRetryStaleAfter` after it, unless it ends itself first.
    public var retryAliveAt: Date?
    /// Its dispatch deadline stopped it before it was sent (F-62): "Arm wasn't sent · Check again".
    public var notSent: Bool?
    /// A Lock whose send's delivery was unknown and that no read after it answered: its "Can't
    /// confirm" notice waits until then (`lockConfirmFollowUp`); done once a reading decided it.
    public var confirmFollowUpUntil: Date?
    public var confirmFollowUpDone: Bool?
    /// A Disarm after one that had no answer: that one may have worked, so the home can refuse this one because the alarm is off
    /// already. A reading that says disarmed then ends it as done (`settleAlarmStep`).
    var afterUnanswered: Bool?
    /// A Disarm that the card had again only because the alarm went off (`AlarmSnapshot.disarmAgain`): it leaves only while it still does.
    var onlyGoingOff: Bool?
    public var pending: Bool { error == nil }
    public init(entityID: String, action: String, startedAt: Date, id: String = UUID().uuidString,
                error: String? = nil) {
        self.id = id; self.entityID = entityID; self.action = action
        self.startedAt = startedAt; self.error = error
    }

    /// The widget step this command draws (the front door's Lock / Unlock); nil for the alarm's.
    public var stepAction: WidgetProgressAction? { WidgetProgressAction(lock: action) }

    /// A failed Unlock's Try again is still open at `now` (`unlockRetryWindow`).
    public func unlockRetryOpen(now: Date) -> Bool {
        guard stepAction == .unlock, let endedAt else { return false }
        let age = now.timeIntervalSince(endedAt)
        return age >= 0 && age <= unlockRetryWindow
    }
}

public func alarmApplyingOperation(_ snapshot: AlarmSnapshot, _ operation: AlarmOperation?,
                                   lockReading: HaStateReading? = nil, now: Date = .now,
                                   zone: TimeZone = .current, locale: Locale = .current) -> AlarmSnapshot {
    guard let operation = operation?.drawn(at: now),
          operation.entityID == snapshot.entityID || operation.entityID == snapshot.lockID else { return snapshot }
    if let step = operation.stepAction, operation.entityID == snapshot.lockID,
       operation.pending || operation.outcome != nil {
        return alarmApplyingLockStep(snapshot, operation, step: step, reading: lockReading, now: now, zone: zone, locale: locale)
    }
    var result = snapshot
    result.operation = operation
    result.commandPending = operation.pending
    result.commandError = operation.error
    if operation.pending {
        switch operation.action {
        case "armHome": result.commandFeedback = "Arming home…"
        case "armAway": result.commandFeedback = "Arming away…"
        case "disarm": result.commandFeedback = "Disarming…"
        case "lock": result.commandFeedback = "Locking door…"
        case "unlock": result.commandFeedback = "Unlocking door…"
        default: result.commandFeedback = "Updating…"
        }
        // For an Arm only while the alarm reads off or can't be read: once it is arming, or its siren or entry delay runs, the card says that.
        if operation.isUnconfirmed(at: now), operation.action == AlarmAction.disarm.rawValue || [.blue, .offline].contains(snapshot.tone) {
            result.commandFeedback = alarmNotConfirmedYet
            result.unconfirmed = true
        }
        result.actions = []
        result.doorAction = nil
    } else if operation.notSent == true {
        // Never sent (its dispatch deadline): Check again, then the normal keys return.
        result.commandFeedback = operation.error ?? alarmNotSentTitle(operation.action)
    } else if operation.sendUncertain == true {
        // Its send's delivery is unknown: it may have gone through; Check again, never Try again.
        result.commandFeedback = alarmNoAnswer
    } else {
        result.commandFeedback = alarmFailureWord(operation.action)
    }
    if operation.isUnsentDisarm || operation.isUnansweredDisarm, snapshot.tone == .triggered, snapshot.actions.contains(.disarm) {
        // Every Disarm reads the alarm before it sends, so a tap on it does all that "Check again" would.
        result.disarmAgain = true
        if operation.notSent == true {
            result.commandFeedback = alarmNotSentTitle(operation.action)
            result.commandError = result.commandFeedback
        }
    }
    return result
}

/// The front door's Lock / Unlock step on the card: working (the ring and the line), or held in
/// place (roadmap "Lock failure copy"). A held line stands until HA reports the lock changed after
/// it, or a reading after a deliberate Check again; then HA's state decides (`lockHeldDecision`).
private func alarmApplyingLockStep(_ snapshot: AlarmSnapshot, _ operation: AlarmOperation,
                                   step: WidgetProgressAction, reading: HaStateReading?, now: Date,
                                   zone: TimeZone, locale: Locale) -> AlarmSnapshot {
    /// The card sends people to the door, which may be open by now: a "Locked" while the Unlock isn't confirmed is drawn as last known, also
    /// one that the home has said again since the tap.
    func lockedIsLastKnown(_ card: inout AlarmSnapshot) {
        guard step == .unlock, card.doorLocked == true, now >= operation.startedAt.addingTimeInterval(lockUnconfirmedAfter) else { return }
        card.doorStale = true
        card.doorSince = sinceLabel(reading?.checkedAt, now: now, zone: zone, locale: locale)?
            .replacingOccurrences(of: GarageText.sincePrefix, with: GarageText.lastCheckedPrefix)
    }
    var result = snapshot
    result.operation = operation
    if operation.pending {
        let progress = WidgetProgress(action: step, startedAt: operation.startedAt, name: snapshot.doorName)
        if progress.phase(now: now) == .working {
            let drawn = progress.drawnTime(now: now)
            result.commandPending = true
            result.commandFeedback = progress.line(now: drawn).spoken      // only read out: the rail draws the step itself
            result.lockProgress = progress
            result.lockProgressDrawnAt = drawn
            result.disarmStays = snapshot.actions.contains(.disarm) ? true : nil
            result.actions = []
            result.doorAction = nil
            lockedIsLastKnown(&result)
            return result
        }
    }
    if alarmRetryActive(operation, now: now) {
        // Safety alerts' Lock retry (F-59) runs: the card says so and takes no tap but a Disarm until it ends.
        let line = WidgetHeldLine(forms: [WidgetProgressAction.lock.stillMovingTitle], key: .busy)
        result.commandPending = false
        result.commandError = line.forms[0]
        result.commandFeedback = line.forms[0]
        result.lockHeld = line
        result.lockHeldOperation = operation.id
        result.actions = snapshot.actions.filter { $0 == .disarm }
        result.doorAction = nil
        return result
    }
    let observed = reading.flatMap { alarmObservation($0, entityID: operation.entityID) }
    var outcome = operation.pending
        ? lockWindowOutcome(step, reading: reading, entityID: operation.entityID, dispatchedAt: operation.dispatchedAt)
        : operation.outcome ?? .noAnswer
    if operation.pending, outcome == .noAnswer { lockedIsLastKnown(&result) }
    var title = step
    if !operation.pending, let reading, let observed, reading.checkedAt >= (operation.endedAt ?? .distantFuture),
       operation.recheckAt.map({ reading.checkedAt >= $0 }) == true
        || observed.lastChanged.map({ $0 > (operation.heldSince ?? operation.endedAt ?? .distantFuture) }) == true {
        // Never sent: after the re-read (or a change from HA) the card's normal keys come back.
        if outcome == .notSent {
            var cleared = snapshot
            cleared.operation = nil
            cleared.lockHeldOperation = step == .unlock ? operation.id : nil     // an Unlock that failed (`KeyHold`)
            return cleared
        }
        switch lockHeldDecision(sent: step, state: observed.state) {
        case .clear:
            var cleared = snapshot
            cleared.operation = nil
            return cleared
        case .keep: break
        case .held(let decided, let named): outcome = decided; title = named
        }
    }
    let retryOpen = step == .lock || operation.unlockRetryOpen(now: now)
    var line = widgetHeldLine(title, outcome, retryOpen: retryOpen)
    let state = observed?.state
    let jammedUnlock = step == .unlock && state == "jammed"
    if line.key == .tryAgain {
        // Try again re-sends the command that was sent, only while the lock can take it: a key
        // never says Try again while it would do something different.
        let allowed = jammedUnlock ? lockJammedUnlockRetryAllowed(operation, entityID: operation.entityID, now: now)
            : lockActionFor(state)?.rawValue == operation.action
        if !allowed { line = WidgetHeldLine(forms: [line.forms.last ?? step.failedTitle], key: .rowAction) }
    }
    result.commandPending = false
    result.commandError = line.forms[0]
    result.commandFeedback = line.forms[0]
    result.lockHeld = line
    result.lockHeldOperation = operation.id
    result.lockRetry = line.key == .tryAgain ? operation.action : nil
    result.lockRetryJammed = line.key == .tryAgain && jammedUnlock
    return result
}

/// An Arm or Disarm that isn't confirmed after a while. "Check", not "use": it may have worked already, and the code would undo it.
let alarmNotConfirmedYet = "Not confirmed yet. Check the keypad."
/// The same, longest first: where the whole sentence has no room the card says only what to do. VoiceOver reads the first.
public let alarmNotConfirmedYetForms = [alarmNotConfirmedYet, "Check the keypad."]

/// What the rail says after an action failed, in words ("Didn't arm", "Didn't unlock"). The
/// pressed key reads "Try again" (`alarmKeyTitle`), so the rail need not say how to recover.
public func alarmFailureWord(_ action: String) -> String {
    switch action {
    case "armHome", "armAway", "armNight": "Didn't arm"
    case "disarm": "Didn't disarm"
    case "lock": "Didn't lock"
    case "unlock": "Didn't unlock"
    default: "Didn't update"
    }
}

public enum AlarmKeyText {
    /// The pressed key while its action runs.
    public static let working = "Working…"
    /// The pressed key after its action failed; pressing it again retries.
    public static let tryAgain = "Try again"
    /// The one key while the panel can't be reached, its reading is old, or it is unavailable.
    public static let checkAgain = "Check again"
    /// In place of the arm keys when the panel supports no arm mode.
    public static let noArmModes = "No arm modes"
}

extension AlarmSnapshot {
    /// The last action failed (not still pending).
    public var operationFailed: Bool { operation.map { !$0.pending } == true }

    /// The label of the key for `action` (an `AlarmAction` or `LockAction` raw value) while an
    /// operation runs or after it failed: "Working…" on the pressed key while pending, "Try again"
    /// on it after a failure; nil for every other key, which keeps its own label, and for a Disarm that is a key again (`disarmAgain`).
    public func alarmKeyTitle(for action: String) -> String? {
        guard let operation, operation.action == action else { return nil }
        if let lockProgress, operation.pending { return lockProgress.action.keyWord }
        if let lockHeld, !operation.pending {
            switch lockHeld.key {
            case .checkAgain: return widgetCheckAgain
            case .tryAgain: return widgetTryAgain
            case .rowAction: return nil
            case .busy: return lockHeld.forms.first
            }
        }
        if disarmAgain == true { return nil }
        if !operation.pending, operation.sendUncertain == true || operation.notSent == true { return AlarmKeyText.checkAgain }
        return operation.pending ? AlarmKeyText.working : AlarmKeyText.tryAgain
    }

    /// The rail's detail: the alarm's own line ("at 8:36 AM", `alarmRailTimeLine`) while an
    /// action runs, since its progress shows on the pressed key; what failed ("Didn't arm") after
    /// a failure. With house doors, Android's lines: a failed arm says its cause under it
    /// ("Didn't arm" then "Deck open"), and a trigger names the door that opened ("Deck · 8:36 AM").
    /// A line that only repeats the answer ("Entry delay" under "Entry delay") is not drawn;
    /// VoiceOver still reads it (`railDetailSpoken`). A failed Disarm stands above a trigger's line, which the rail then draws from
    /// `railMessage`.
    public var railDetail: String {
        if let railMessage { return [railMessage.line, railMessage.door].compactMap { $0 }.joined(separator: "\n") }
        if let doorLines = houseDetailLines { return doorLines.joined(separator: "\n") }
        if operationFailed { return beaconRailDetail(commandFeedback ?? detail) }
        return alarmRailDroppingAnswer(alarmRailTimeLine(beaconRailDetail(detail)), answer: stateWord)
    }

    /// Every line under the answer is set right, on the edge of the door table's values, with or
    /// without the table (owner, 2026-12-06). Not set up reads the same on every card, so no.
    public var railDetailTrailing: Bool { !setup }

    /// The part of the rail's first line drawn as the door table's open value (heavier,
    /// underlined): the door a trigger names ("Deck" in "Deck · 8:36 AM"); nil otherwise.
    public var railDetailHighlight: String? {
        guard houseTriggerLine != nil else { return nil }
        return house?.triggerCause
    }

    /// What VoiceOver reads for the rail's detail: the lines shown when a house door is the cause,
    /// else the failure in full or the alarm's own line.
    public var railDetailSpoken: String {
        if let railMessage { return [railMessage.spoken, railMessage.door].compactMap { $0 }.joined(separator: ", ") }
        return houseSpokenLines?.joined(separator: ", ") ?? commandError ?? commandFeedback ?? detail
    }

    /// `houseDetailLines` as VoiceOver says them: the open doors in full words (`AlarmHouseTable.openSpoken`).
    private var houseSpokenLines: [String]? {
        houseDetailLines?.map { $0 == house?.openDoorsLine ? house?.openSpoken ?? $0 : $0 }
    }

    private var houseDetailLines: [String]? {
        if operationFailed, let operation, operation.sendUncertain != true,
           AlarmAction(rawValue: operation.action)?.isArm == true, let doors = house?.openDoorsLine {
            return [alarmFailureWord(operation.action), doors]
        }
        return houseTriggerLine.map { [$0] }
    }

    /// "Deck · 8:36 AM": the door that opened as the alarm went off, and when. It outranks a failed
    /// door command, whose own key already says "Try again" (Android's fold rule: a failure takes
    /// only the plain time line). A failed arm keeps its "Didn't arm" lines, checked first; a failed Disarm stands above it (`railMessage`).
    var houseTriggerLine: String? {
        guard let cause = house?.triggerCause else { return nil }
        if operationFailed, let operation, AlarmAction(rawValue: operation.action)?.isArm == true { return nil }
        // "Triggered at 8:36 AM" → "8:36 AM"; "Triggered Mon 8:36 AM" → "Mon 8:36 AM".
        let word = eventWord("triggered") + " ", at = "at "
        var time = detail.hasPrefix(word) ? String(detail.dropFirst(word.count)) : detail
        if time.hasPrefix(at) { time = String(time.dropFirst(at.count)) }
        return cause + GarageText.separator + time
    }
}

/// The hero already says the state, so a line saying when it began drops its word ("Disarmed at
/// 8:36 AM" → "at 8:36 AM", "Armed at …", "Triggered at …"); every other line stays as it is
/// ("Armed Mon 8:36 AM", "Exit delay", "Can't reach home"). A time line is one word, " at ",
/// then the time. VoiceOver keeps the full line (`railDetailSpoken`).
public func alarmRailTimeLine(_ detail: String) -> String {
    detail.split(separator: "\n", omittingEmptySubsequences: false).map { line in
        guard let at = line.range(of: alarmTimeLineInfix),
              line[..<at.lowerBound].allSatisfy(\.isLetter),
              line[at.upperBound...].first?.isNumber == true else { return String(line) }
        return "at " + line[at.upperBound...]
    }.joined(separator: "\n")
}

private let alarmTimeLineInfix = " at "

/// `detail` without the lines that say only `answer` (case aside, and a trailing "…" aside):
/// "Entry delay" under "Entry delay" goes, "Exit delay" under "Arming…" stays.
public func alarmRailDroppingAnswer(_ detail: String, answer: String) -> String {
    func plain(_ text: some StringProtocol) -> String {
        var trimmed = text.trimmingCharacters(in: .whitespaces)
        while trimmed.hasSuffix("…") || trimmed.hasSuffix("...") {
            trimmed = String(trimmed.dropLast(trimmed.hasSuffix("…") ? 1 : 3))
        }
        return trimmed.lowercased()
    }
    let said = plain(answer)
    return detail.split(separator: "\n", omittingEmptySubsequences: false)
        .filter { plain($0) != said }
        .joined(separator: "\n")
}
