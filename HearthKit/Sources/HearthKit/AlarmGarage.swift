import Foundation

/// The Alarm card's second door row, the garage, already formatted. It mirrors the front-door
/// fields on `AlarmSnapshot` and carries its own door-command origin.
public struct AlarmGarageRow: Codable, Sendable, Equatable {
    public var entityID: String
    public var name: String             // the cover's friendly name, e.g. "Garage"
    public var state: String            // "Shut" / "Open" / "Opening…" / "Closing…" / "Unavailable" / "—"
    public var since: String?           // "since 9:50 AM"; "Last checked 9:41 AM" when last known
    public var open: Bool?              // false closed, true open or moving, nil unknown
    public var moving: Bool             // opening / closing, or its own command in flight
    public var action: DoorAction?      // nil: unavailable, last known, or another command owns the door
    public var stale: Bool              // a last-known state shown because the latest read failed
    public var error: String?
    public var supportsStop: Bool?      // as reported: nil is a missing feature mask
    public var pending: Bool            // this garage's own command is in flight
    public var actionRevision: String   // the door-command origin rendered with the button
    public var replacingOperation: String   // the pending Open/Close a Stop tap takes over
    public var commandNotice: String?   // "Didn't open · try again": why its last command failed
    /// Its own Open / Close while it runs (progress transparency): the row's line and the key's
    /// ring. Nil once its deadline passes (then `held` reads no answer).
    public var progress: WidgetProgress?
    /// The time the step is drawn at (`WidgetProgress.drawnTime`), for its line.
    public var progressDrawnAt: Date?
    /// A held step line ("No answer from the garage · Check again", "Didn't open · Try again"),
    /// kept until HA reports the door changed after it, a Check again, or a new command.
    public var held: WidgetHeldLine?
    /// The operation a held line's Check again re-reads, or the last Open that failed (`KeyHold`).
    public var heldOperation: String?
    /// A second tap while the door moved sent nothing: "Still moving · wait", for a few seconds.
    public var duplicateTap: Bool?
    /// Open takes no tap yet (`KeyHold`) and is drawn dimmed.
    public var openDimmed: Bool?
    /// Close, the same.
    public var closeDimmed: Bool?
    /// A shut door while its own Open isn't confirmed, also one that the home has said again since the tap: the sign of a last-known state
    /// stands in its place.
    public var lastKnown: Bool?

    public init(entityID: String, name: String, state: String, since: String? = nil, open: Bool? = nil,
                moving: Bool = false, action: DoorAction? = nil, stale: Bool = false, error: String? = nil,
                supportsStop: Bool? = nil, pending: Bool = false, actionRevision: String = "",
                replacingOperation: String = "", commandNotice: String? = nil) {
        self.entityID = entityID; self.name = name; self.state = state; self.since = since
        self.open = open; self.moving = moving; self.action = action; self.stale = stale; self.error = error
        self.supportsStop = supportsStop; self.pending = pending
        self.actionRevision = actionRevision; self.replacingOperation = replacingOperation
        self.commandNotice = commandNotice
    }

    /// What the row shows as its name (`alarmGarageTitle`); `name` stays whole for VoiceOver.
    public var title: String { alarmGarageTitle(friendlyName: name, entityID: entityID) }
}

/// This garage's last Open/Close/Stop, ended in failure and not yet replaced by a newer reading.
public struct GarageCommandFailure: Sendable, Equatable {
    public let action: DoorAction?
    public let error: String

    public init(action: DoorAction?, error: String) {
        self.action = action; self.error = error
    }
}

/// A reply that is not the selected garage/gate cover, at fetch time or from the cache.
let garageUnreadableMessage = "Couldn't read garage data"

enum GarageText {
    static let title = "Garage"
    static let unavailable = "Unavailable"
    static let noReading = "—"
    static let sincePrefix = "since "
    static let lastCheckedPrefix = "Last checked "
    static let separator = " · "
    static let commandFailed = "Couldn't update"
    static let signIn = "sign in"
    static let checkSettings = "check Settings"
    static let tryAgain = "try again"
    static let refresh = "refresh to check"
}

private func garageWording(_ state: String?) -> (word: String, open: Bool?, action: DoorAction?) {
    switch state {
    // "Shut", the door table's word (and Android's), so the garage and the doors read alike.
    case "closed": (AlarmHouseText.shut, false, .open)
    case "open": ("Open", true, .close)
    case "opening": (DoorAction.open.pending, true, .stop)
    case "closing": (DoorAction.close.pending, true, .stop)
    case nil: (GarageText.noReading, nil, nil)
    default: (GarageText.unavailable, nil, nil)
    }
}

/// The garage row's title. The row is the garage row, so a name that says garage in any case
/// ("Wyze Garage Door Garage Door"), no name, or only the entity id reads simply "Garage"; a name
/// of its own ("Side gate") is kept.
public func alarmGarageTitle(friendlyName: String, entityID: String) -> String {
    let name = friendlyName.trimmingCharacters(in: .whitespacesAndNewlines)
    let unnamed = name.isEmpty || name == entityID
    let saysGarage = name.range(of: GarageText.title, options: .caseInsensitive) != nil
    return unnamed || saysGarage ? GarageText.title : name
}

/// The visible reason a failed command leaves in the status line: what failed, then what to do
/// about it. Sign-in and setup are told apart with the lock row's helpers.
private func garageCommandNotice(_ failure: GarageCommandFailure, readProblem: String?, canRetry: Bool) -> String {
    let errors = [failure.error, readProblem]
    let advice: String
    if errors.contains(where: beaconNeedsSignIn) {
        advice = GarageText.signIn
    } else if errors.contains(where: beaconNeedsSettings) {
        advice = GarageText.checkSettings
    } else if failure.error.hasPrefix("Couldn't confirm") || failure.error.hasPrefix("No answer") {
        // Unconfirmed: it may have gone through, so the advice is a re-read, never a retry.
        advice = GarageText.refresh
    } else {
        advice = canRetry ? GarageText.tryAgain : GarageText.refresh
    }
    return (failure.action?.failed ?? GarageText.commandFailed) + GarageText.separator + advice
}

/// The garage row for one reading. `error` is the read's own failure (or an old cache); a reading
/// that is not this garage is a failure too. A failed read never offers a button, and a missing or
/// failed reading never becomes a guessed state. A failed command (`commandFailure`) shows the row
/// last known with its reason, and keeps the button for a retry while the reading itself is good.
public func alarmGarageRow(entityID: String, reading: HaStateReading?, error: String?,
                           commandFailure: GarageCommandFailure? = nil, now: Date,
                           zone: TimeZone = .current, locale: Locale = .current) -> AlarmGarageRow {
    let door = reading.flatMap { $0.entityID == entityID ? doorFromState($0.json) : nil }
        .flatMap { $0.id == entityID && $0.kind == .garage ? $0 : nil }
    let readProblem = error ?? (reading != nil && door == nil ? garageUnreadableMessage : nil)
    let problem = readProblem ?? commandFailure?.error
    let wording = garageWording(door?.state ?? (problem == nil ? nil : "unavailable"))
    let stale = problem != nil && wording.open != nil
    let resting = door.map { ["closed", "open"].contains($0.state) } ?? false
    let since: String? = stale
        ? sinceLabel(reading?.checkedAt, now: now, zone: zone, locale: locale)?
            .replacingOccurrences(of: GarageText.sincePrefix, with: GarageText.lastCheckedPrefix)
        : resting ? sinceLabel(door?.since, now: now, zone: zone, locale: locale) : nil
    let stopBlocked = wording.action == .stop && door?.supportsStop == false
    let needsSetup = beaconNeedsSettings(commandFailure?.error)
    let action = readProblem != nil || stopBlocked || needsSetup ? nil : wording.action
    // A cover read with no name of its own is the garage; before any reading its id names it.
    let name = door.map { $0.name.isEmpty || $0.name == entityID ? GarageText.title : $0.name }
        ?? doorFallbackName(entityID)
    return AlarmGarageRow(entityID: entityID, name: name, state: wording.word, since: since,
        open: wording.open, moving: wording.action == .stop, action: action,
        stale: stale, error: problem, supportsStop: door?.supportsStop,
        commandNotice: commandFailure.map {
            garageCommandNotice($0, readProblem: readProblem, canRetry: action != nil)
        })
}

/// A failed garage command stays on its row, as last known, until a newer successful reading
/// replaces it (the rule the Doors card applied).
public func garageCommandFailure(_ operation: DoorOperation?, entityID: String, readings: [String: HaStateReading],
                                 failures: [String: HaStateFailure]) -> GarageCommandFailure? {
    // A widget step's held ending is drawn by its own rule (`alarmApplyingDoorOperation`).
    guard let operation, !operation.pending, operation.entityID == entityID, operation.outcome == nil,
          let error = operation.error else { return nil }
    if let ended = operation.endedAt, let read = readings[entityID], read.checkedAt > ended,
       failures[entityID] == nil { return nil }
    return GarageCommandFailure(action: DoorAction(rawValue: operation.action), error: error)
}

/// Binds the garage button to the door-command origin and shows a command in flight. Stop takes
/// over only this garage's own unfinished Open/Close; while any other door command is pending the
/// button is inert, as the store accepts one door command at a time.
public func alarmApplyingDoorOperation(_ snapshot: AlarmSnapshot, _ operation: DoorOperation?,
                                       actionRevision: String, reading: HaStateReading? = nil,
                                       now: Date = .now) -> AlarmSnapshot {
    guard var garage = snapshot.garage else { return snapshot }
    garage.actionRevision = actionRevision
    if let operation, operation.pending, let action = DoorAction(rawValue: operation.action) {
        if operation.entityID == garage.entityID {
            let stoppable = [DoorAction.open, .close].contains(action) && garage.supportsStop != false
            garage.pending = true
            garage.moving = true
            garage.state = action.pending
            garage.since = nil
            garage.action = stoppable ? .stop : nil
            garage.replacingOperation = stoppable ? operation.id : ""
            if let step = operation.stepAction {
                let shutIsLastKnown = step == .garageOpen && garage.open == false && now >= operation.startedAt.addingTimeInterval(garageUnconfirmedAfter)
                let progress = WidgetProgress(action: step, startedAt: operation.startedAt, name: garage.title)
                if progress.phase(now: now) == .working {
                    garage.progress = progress
                    garage.progressDrawnAt = progress.drawnTime(now: now)
                    garage.lastKnown = shutIsLastKnown ? true : nil
                    garage.duplicateTap = operation.duplicateTapAt.map {
                        now >= $0 && now.timeIntervalSince($0) < garageDuplicateTapShownFor
                    } ?? false
                } else {
                    // Past its deadline with nothing settled yet: what the newest reading says
                    // (a Close still open: Garage didn't close), else no answer with Check again.
                    let outcome = garageWindowOutcome(step, reading: reading, entityID: operation.entityID,
                                                      dispatchedAt: operation.dispatchedAt, sendUncertain: operation.sendUncertain == true)
                    garage.held = widgetHeldLine(step, outcome)
                    garage.lastKnown = shutIsLastKnown && outcome == .noAnswer ? true : nil
                    garage.heldOperation = operation.id
                    // Try again re-sends the same command (the store ends this step at the tap).
                    garage.action = outcome == .noAnswer ? nil : action
                    garage.replacingOperation = ""
                    garage.moving = false
                }
            }
        } else {
            garage.action = nil
        }
    } else if let operation, operation.entityID == garage.entityID, let step = operation.stepAction,
              let outcome = operation.outcome, garageHoldStands(operation, reading: reading) {
        garage.held = widgetHeldLine(step, outcome)
        garage.heldOperation = operation.id
        garage.commandNotice = nil
        // Try again re-sends the same command only while the door can still take it.
        if garage.held?.key == .tryAgain && garage.action != DoorAction(rawValue: operation.action) {
            garage.held = WidgetHeldLine(forms: [step.failedTitle], key: .rowAction)
        }
    }
    if let operation, operation.entityID == garage.entityID, operation.action == DoorAction.open.rawValue, operation.error != nil {
        garage.heldOperation = operation.id
    }
    var result = snapshot
    result.garage = garage
    return result
}

/// How long a duplicate tap's "Still moving · wait" shows (Android 1.9.12).
public let garageDuplicateTapShownFor: TimeInterval = 4
public let garageStillMoving = "Still moving · wait"

/// Whether a garage step's held line still stands: until HA reports the door changed after it
/// (its last_changed past the one kept at the end, HA clock against HA clock), or a reading
/// after a deliberate Check again. A background read with no change keeps it.
public func garageHoldStands(_ operation: DoorOperation, reading: HaStateReading?) -> Bool {
    guard let ended = operation.endedAt else { return true }
    guard let reading, reading.entityID == operation.entityID, reading.checkedAt >= ended,
          let door = doorFromState(reading.json), door.id == operation.entityID else { return true }
    if let recheck = operation.recheckAt, reading.checkedAt >= recheck { return false }
    guard let since = door.since else { return true }
    return since <= (operation.heldSince ?? ended)
}

/// A compact door row's one-line status, longest first; the view shows the first that fits, so a
/// narrow card drops the whole "· since 8:36 AM" at once (owner's drop order, as Android) and
/// never cuts the state word.
public func alarmDoorStatusLines(state: String, since: String?, stale: Bool) -> [String] {
    guard let since, !since.isEmpty else { return [state] }
    let prefix = stale ? GarageText.lastCheckedPrefix : GarageText.sincePrefix
    let time = since.hasPrefix(prefix) ? String(since.dropFirst(prefix.count)) : since
    let joined = state + GarageText.separator
    // A last-known value says so beside its time, as the front door's single row does.
    let lines = stale ? [joined + AlarmDoorText.lastKnown + GarageText.separator + time, joined + AlarmDoorText.lastKnown, state]
        : [joined + since, state]
    var seen = Set<String>()
    return lines.filter { seen.insert($0).inserted }
}

/// The garage row's one-line status, longest first. A failed command's reason takes the line
/// ("Didn't open · try again", else "Didn't open") until a newer reading or a retry.
public func alarmGarageStatusLines(_ garage: AlarmGarageRow) -> [String] {
    if garage.duplicateTap == true { return [garageStillMoving, "Still moving"] }
    if let held = garage.held { return held.forms }
    if let progress = garage.progress {
        return widgetProgressForms(progress, now: garage.progressDrawnAt ?? progress.startedAt).map(\.words)
    }
    guard let notice = garage.commandNotice, !garage.pending else {
        return alarmDoorStatusLines(state: garage.state, since: garage.since, stale: garage.stale)
    }
    let short = notice.components(separatedBy: GarageText.separator).first ?? notice
    return notice == short ? [notice] : [notice, short]
}

/// What VoiceOver says for a row's key: the key's word and what it acts on ("Unlock Front Door",
/// "Open Garage"). On the widget the key shows only its word, which read as a bare "Open".
public func rowKeyAccessibilityLabel(_ key: String, on name: String) -> String {
    let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return name.isEmpty ? key : "\(key) \(name)"
}
