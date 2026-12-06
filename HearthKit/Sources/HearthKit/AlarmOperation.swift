import Foundation

/// Pending feedback is persisted independently of the device's actual reported state.
public struct AlarmOperation: Codable, Sendable, Equatable {
    public var id: String
    public var entityID: String
    public var action: String
    public var startedAt: Date
    public var error: String?
    public var pending: Bool { error == nil }
    public init(entityID: String, action: String, startedAt: Date, id: String = UUID().uuidString,
                error: String? = nil) {
        self.id = id; self.entityID = entityID; self.action = action
        self.startedAt = startedAt; self.error = error
    }
}

public func alarmApplyingOperation(_ snapshot: AlarmSnapshot, _ operation: AlarmOperation?) -> AlarmSnapshot {
    guard let operation, operation.entityID == snapshot.entityID || operation.entityID == snapshot.lockID else { return snapshot }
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
    } else {
        result.commandFeedback = alarmFailureWord(operation.action)
    }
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
        return operation.pending ? AlarmKeyText.working : AlarmKeyText.tryAgain
    }

    /// The rail's detail: the alarm's own line ("Armed at 8:36 AM") while an action runs, since
    /// its progress shows on the pressed key; what failed ("Didn't arm") after a failure.
    /// With house doors, Android's lines: a failed arm says its cause under it ("Didn't arm" then
    /// "Deck open"), and a trigger names the door that opened ("Deck · 8:36 AM").
    public var railDetail: String {
        if let doorLines = houseDetailLines { return doorLines.joined(separator: "\n") }
        if let time = houseTimeLine { return time }
        return beaconRailDetail(operationFailed ? commandFeedback ?? detail : detail)
    }

    /// With the house's door table, the alarm's own time line drops the state word the hero
    /// already says ("Disarmed at 8:36 AM" → "at 8:36 AM"); the rail sets it right-aligned, on the
    /// table's value edge (owner, 2026-12-06). nil when a failure or a trigger has its own lines.
    public var houseTimeLine: String? {
        guard house != nil, houseDetailLines == nil, !operationFailed, !commandPending,
              let at = detail.range(of: " at ") else { return nil }
        return "at " + detail[at.upperBound...]
    }

    /// What VoiceOver reads for the rail's detail: the lines shown when a house door is the cause,
    /// else the failure in full or the alarm's own line.
    public var railDetailSpoken: String {
        houseDetailLines?.joined(separator: ", ") ?? commandError ?? commandFeedback ?? detail
    }

    private var houseDetailLines: [String]? {
        if operationFailed, let operation, AlarmAction(rawValue: operation.action)?.isArm == true,
           let doors = house?.openDoorsLine {
            return [alarmFailureWord(operation.action), doors]
        }
        guard !operationFailed, let cause = house?.triggerCause else { return nil }
        // "Triggered at 8:36 AM" → "8:36 AM"; "Triggered Mon 8:36 AM" → "Mon 8:36 AM".
        let word = eventWord("triggered") + " ", at = "at "
        var time = detail.hasPrefix(word) ? String(detail.dropFirst(word.count)) : detail
        if time.hasPrefix(at) { time = String(time.dropFirst(at.count)) }
        return [cause + GarageText.separator + time]
    }
}
