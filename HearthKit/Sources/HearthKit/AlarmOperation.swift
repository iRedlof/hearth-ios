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
    /// "Still locking" and refuses taps until it ends.
    public var retrying: Bool?
    /// The Safety retry's last sign of life (its start, each attempt, each claimed send): it holds
    /// the card at most `widgetSafetyRetryStaleAfter` after it, unless it ends itself first.
    public var retryAliveAt: Date?
    /// Its dispatch deadline stopped it before it was sent (F-62): "Arm wasn't sent · Check again".
    public var notSent: Bool?
    /// An Arm that changed nothing, as the panel was going off or armed another way (someone else's): the state it
    /// was left in. The card says so for as long as it reads that.
    public var left: String?
    /// A failed Arm after which the panel read as armed another way: the card says nothing of it any more. The
    /// record stays, as a late alert may still be owed (`beginFirstArmCheck`).
    var seenArmed: Bool?
    /// Something else speaks for it, such as Goodnight's notice: it owes no safety alert any more.
    var alertOver: Bool?
    /// A Disarm that got no answer or never left, and a later reading shows the alarm still on: its key sends again
    /// (QA-500). Decided anew by each reading (`disarmShown`).
    var stillOn: Bool?
    public var pending: Bool { error == nil }
    /// Its key only reads ("Check again"): the command may have arrived, or it never left.
    public var onlyChecks: Bool { !pending && (sendUncertain == true || notSent == true) && stillOn != true }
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

/// The panel has moved on from what an unchanged Arm said (`left`): its line is over, also if the panel is
/// that way again later.
func armLeftPassed(_ operation: AlarmOperation, reading: HaStateReading?) -> Bool {
    guard let left = operation.left, let endedAt = operation.endedAt, let reading, reading.checkedAt > endedAt,
          let state = alarmObservation(reading, entityID: operation.entityID)?.state,
          !["unknown", "unavailable"].contains(state) else { return false }
    return state != left
}

/// What a reading that began after a Disarm was over says about one with no answer, or never sent (QA-500).
enum DisarmShown: Equatable { case off, stillOn }

/// nil: nothing yet. "disarmed" isn't believed while an Arm of Hearth's own may still reach the panel.
func disarmShown(_ operation: AlarmOperation, reading: HaStateReading?, hearthArm: HearthArm?) -> DisarmShown? {
    guard !operation.pending, operation.action == AlarmAction.disarm.rawValue,
          operation.sendUncertain == true || operation.notSent == true,
          let reading, reading.checkedAt > operation.endedAt ?? operation.startedAt.addingTimeInterval(alarmCommandOver),
          let state = alarmObservation(reading, entityID: operation.entityID)?.state else { return nil }
    guard state == AlarmAction.disarm.target else { return actionsFor(state).contains(.disarm) ? .stillOn : nil }
    return hearthArm?.entityID == operation.entityID && hearthArm?.mayLand(now: reading.checkedAt) == true ? nil : .off
}

/// The card's words while Disarm is back after one that may have been sent (main, 2026-12-25).
private let disarmNoAnswerYet = "No answer yet"

/// An alarm command stops by itself so long after its tap, and sends nothing any more.
let alarmCommandLimit: TimeInterval = 90
/// A record without its end, as TestFlight 101 wrote it: by then it was over, with the 10 s of its last request.
private let alarmCommandOver = alarmCommandLimit + 10

/// How a failed Arm ended after all, by a reading that began after it was sent: armed, as asked or another way, or
/// still arming. nil: its words stand (QA-174).
func armShown(_ operation: AlarmOperation, reading: HaStateReading?) -> ArmRetryEnding? {
    guard !operation.pending, operation.left == nil, let arm = AlarmAction(rawValue: operation.action), arm.isArm,
          let reading, reading.checkedAt > operation.dispatchedAt ?? operation.startedAt else { return nil }
    let ending = armEnding(alarmObservation(reading, entityID: operation.entityID)?.state, target: arm.target)
    return switch ending {
    case .armed, .otherMode, .stillArming: ending
    case .notArmed, .triggered, .unknown: nil
    }
}

/// While a failed Arm's panel reads as arming: when that must be over, so its words may stand again. Counted from
/// when it began, so a panel stuck on arming doesn't hide them for good.
func armArmingUntil(_ operation: AlarmOperation, reading: HaStateReading?) -> Date? {
    guard let reading, armShown(operation, reading: reading) == .stillArming else { return nil }
    let changed = alarmObservation(reading, entityID: operation.entityID)?.lastChanged ?? reading.checkedAt
    let began = min(max(changed, operation.dispatchedAt ?? operation.startedAt), reading.checkedAt)
    return began.addingTimeInterval(alarmExitDelay(reading.json).map { $0 + ArmSafetyCheck.slack } ?? ArmSafetyCheck.unknownDelay)
}

/// `panelReading`: takes a failed Arm's words off the card while it shows the alarm armed or arming.
public func alarmApplyingOperation(_ snapshot: AlarmSnapshot, _ operation: AlarmOperation?, panelReading: HaStateReading? = nil,
                                   lockReading: HaStateReading? = nil, now: Date = .now) -> AlarmSnapshot {
    guard let operation, operation.entityID == snapshot.entityID || operation.entityID == snapshot.lockID else { return snapshot }
    if let step = operation.stepAction, operation.entityID == snapshot.lockID,
       operation.pending || operation.outcome != nil {
        return alarmApplyingLockStep(snapshot, operation, step: step, reading: lockReading, now: now)
    }
    if let left = operation.left, !operation.pending, statusFor(left).title != snapshot.stateWord { return snapshot }
    if operation.seenArmed == true, !operation.pending { return snapshot }
    if snapshot.error == nil, armShown(operation, reading: panelReading) != nil,
       armArmingUntil(operation, reading: panelReading).map({ now < $0 }) ?? true { return snapshot }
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
        result.actions = []
        result.doorAction = nil
    } else if operation.notSent == true {
        // Never sent (its dispatch deadline): Check again, then the normal keys return.
        result.commandFeedback = operation.stillOn == true ? alarmNotSentTitle(operation.action)
            : operation.error ?? alarmNotSentTitle(operation.action)
    } else if let left = operation.left {
        result.commandFeedback = armLeftWords(left, action: operation.action)
    } else if operation.sendUncertain == true {
        // Its send's delivery is unknown: it may have gone through; Check again, never Try again.
        // Beside the returned Disarm: a second one may meet the first.
        result.commandFeedback = operation.stillOn == true && snapshot.actions.contains(.disarm) ? disarmNoAnswerYet : alarmNoAnswer
    } else {
        result.commandFeedback = alarmFailureWord(operation.action)
    }
    // Beside its own key again nothing says "Check again" or "Refresh to check", for VoiceOver neither.
    if operation.stillOn == true {
        result.commandError = result.commandFeedback == disarmNoAnswerYet ? "\(alarmNoAnswer) yet." : result.commandFeedback
    }
    return result
}

/// The front door's Lock / Unlock step on the card: working (the ring and the line), or held in
/// place (roadmap "Lock failure copy"). A held line stands until HA reports the lock changed after
/// it, or a reading after a deliberate Check again; then HA's state decides (`lockHeldDecision`).
private func alarmApplyingLockStep(_ snapshot: AlarmSnapshot, _ operation: AlarmOperation,
                                   step: WidgetProgressAction, reading: HaStateReading?, now: Date) -> AlarmSnapshot {
    var result = snapshot
    result.operation = operation
    if operation.pending {
        let progress = WidgetProgress(action: step, startedAt: operation.startedAt, name: snapshot.doorName)
        if progress.phase(now: now) == .working {
            let drawn = progress.drawnTime(now: now)
            result.commandPending = true
            result.commandFeedback = progress.line(now: drawn).words
            result.lockProgress = progress
            result.lockProgressDrawnAt = drawn
            result.actions = []
            result.doorAction = nil
            return result
        }
    }
    if alarmRetryActive(operation, now: now) {
        // Safety alerts' Lock retry (F-59) runs: the card says so and refuses taps until it ends.
        let line = WidgetHeldLine(forms: [WidgetProgressAction.lock.stillMovingTitle], key: .busy)
        result.commandPending = false
        result.commandError = line.forms[0]
        result.commandFeedback = line.forms[0]
        result.lockHeld = line
        result.lockHeldOperation = operation.id
        result.actions = []
        result.doorAction = nil
        return result
    }
    let observed = reading.flatMap { alarmObservation($0, entityID: operation.entityID) }
    var outcome = operation.pending
        ? lockWindowOutcome(step, reading: reading, entityID: operation.entityID, dispatchedAt: operation.dispatchedAt)
        : operation.outcome ?? .noAnswer
    var title = step
    if !operation.pending, let reading, let observed, reading.checkedAt >= (operation.endedAt ?? .distantFuture),
       operation.recheckAt.map({ reading.checkedAt >= $0 }) == true
        || observed.lastChanged.map({ $0 > (operation.heldSince ?? operation.endedAt ?? .distantFuture) }) == true {
        // Never sent: after the re-read (or a change from HA) the card's normal keys come back.
        if outcome.saysNotSent {
            var cleared = snapshot
            cleared.operation = nil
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

/// Why an Arm changed nothing (coordinator's wording for a single Arm, 2026-12-22; the second as Goodnight says it).
public func armLeftWords(_ state: String, action: String) -> String {
    guard state != "triggered" else { return "The alarm is going off, so it wasn't changed." }
    let mode = switch AlarmAction(rawValue: action) {
    case .armHome: "Home"
    case .armAway: "Away"
    default: "Night"
    }
    let now = ["armed_home": " Home", "armed_away": " Away", "armed_night": " Night", "armed_vacation": " Vacation"][state] ?? ""
    return "The alarm was already armed\(now), so it wasn't changed to \(mode)."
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
    /// on it after a failure; nil for every other key, which keeps its own label.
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
        if !operation.pending, operation.left != nil { return nil }
        if operation.onlyChecks { return AlarmKeyText.checkAgain }
        if operation.stillOn == true { return nil }
        return operation.pending ? AlarmKeyText.working : AlarmKeyText.tryAgain
    }

    /// The rail's detail: the alarm's own line ("at 8:36 AM", `alarmRailTimeLine`) while an
    /// action runs, since its progress shows on the pressed key; what failed ("Didn't arm") after
    /// a failure. With house doors, Android's lines: a failed arm says its cause under it
    /// ("Didn't arm" then "Deck open"), and a trigger names the door that opened ("Deck · 8:36 AM").
    /// A line that only repeats the answer ("Entry delay" under "Entry delay") is not drawn;
    /// VoiceOver still reads it (`railDetailSpoken`).
    public var railDetail: String {
        if let doorLines = houseDetailLines { return doorLines.joined(separator: "\n") }
        if operationFailed { return beaconRailDetail(commandFeedback ?? detail) }
        if let armFromLine { return armFromLine }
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
        houseDetailLines?.joined(separator: ", ") ?? commandError ?? commandFeedback ?? armFromLine ?? detail
    }

    private var houseDetailLines: [String]? {
        if operationFailed, let operation, operation.sendUncertain != true, operation.notSent != true, operation.left == nil,
           AlarmAction(rawValue: operation.action)?.isArm == true, let doors = house?.openDoorsLine,
           let opened = house?.openDoorsSince, opened <= operation.startedAt {
            return [alarmFailureWord(operation.action), doors]
        }
        return houseTriggerLine.map { [$0] }
    }

    /// "Deck · 8:36 AM": the door that opened as the alarm went off, and when. It outranks a failed
    /// door command, whose own key already says "Try again" (Android's fold rule: a failure takes
    /// only the plain time line). A failed arm keeps its "Didn't arm" lines, checked first.
    private var houseTriggerLine: String? {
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
