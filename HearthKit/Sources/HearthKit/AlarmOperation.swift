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

    /// The rail's detail: the alarm's own line ("at 8:36 AM", `alarmRailTimeLine`) while an
    /// action runs, since its progress shows on the pressed key; what failed ("Didn't arm") after
    /// a failure. With house doors, Android's lines: a failed arm says its cause under it
    /// ("Didn't arm" then "Deck open"), and a trigger names the door that opened ("Deck · 8:36 AM").
    /// A line that only repeats the answer ("Entry delay" under "Entry delay") is not drawn;
    /// VoiceOver still reads it (`railDetailSpoken`).
    public var railDetail: String {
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
        houseDetailLines?.joined(separator: ", ") ?? commandError ?? commandFeedback ?? detail
    }

    private var houseDetailLines: [String]? {
        if operationFailed, let operation, AlarmAction(rawValue: operation.action)?.isArm == true,
           let doors = house?.openDoorsLine {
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
