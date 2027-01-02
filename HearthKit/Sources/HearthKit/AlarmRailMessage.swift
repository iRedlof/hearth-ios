import Foundation

/// The words of a failed Arm or Disarm that the rail draws whole: never cut, never dropped. The rail draws only from this, and VoiceOver's
/// words are kept apart from the drawn ones, as the key below can say something else.
public struct AlarmRailMessage: Equatable, Sendable {
    /// On one row: "Disarm wasn't sent". The key says how to go on, so "Check again" isn't repeated.
    public let line: String
    /// On two: "Disarm", "wasn't sent".
    public let rows: [String]
    public let spoken: String
    /// The door that set the alarm off, drawn below: "Deck · 8:36 AM", or only "Deck" where the time has no room.
    public let door: String?
    public let doorName: String?
    /// For a rail with no room for the table, the open doors: beside `door` the others ("Side open", "Others · 2 open"), an open garage among
    /// them whatever its own row says; without it `AlarmHouseTable.openLine`.
    public let others: String?
    public let othersSpoken: String?
}

extension AlarmSnapshot {
    /// A Disarm that failed while a house door is named as the alarm's cause, whatever way it failed; and any Arm or Disarm that wasn't
    /// sent. A failed Arm with a door open keeps its own two lines ("Didn't arm", "Deck open").
    public var railMessage: AlarmRailMessage? {
        guard operationFailed, let operation, let action = AlarmAction(rawValue: operation.action) else { return nil }
        let door = action == .disarm ? houseTriggerLine : nil
        let armedDoor = action.isArm && house?.openDoorsLine != nil
        guard door != nil || (operation.notSent == true && !armedDoor) else { return nil }
        let words = commandFeedback ?? alarmFailureWord(operation.action)
        let line = words.components(separatedBy: GarageText.separator).first ?? words
        let error = commandError ?? line
        let others = door == nil ? nil : alarmOthersOpen((house?.otherOpen ?? []) + openGarage)
        return AlarmRailMessage(line: line, rows: alarmRailRows(line),
                                spoken: error.hasPrefix(line) ? error : line + ", " + error,
                                door: door, doorName: door == nil ? nil : house?.triggerCause,
                                others: door == nil ? house?.openLine : others?.line,
                                othersSpoken: door == nil ? house?.openSpoken : others?.spoken)
    }

    /// The garage, if it is open or was when last read. Its row can say something else in place of "Open" ("Garage didn't close"), and the
    /// rail can't know how much of that row is drawn: so it is counted always.
    private var openGarage: [AlarmOpenDoor] {
        guard let garage, garage.open == true else { return [] }
        return [AlarmOpenDoor(name: garage.title, old: garage.stale)]
    }
}

/// An open door; `old`: last known.
public struct AlarmOpenDoor: Codable, Sendable, Equatable {
    public var name: String
    public var old: Bool
}

/// The open doors besides the one that set the alarm off, in one line and for VoiceOver; nil without any.
private func alarmOthersOpen(_ open: [AlarmOpenDoor]) -> (line: String, spoken: String)? {
    guard let first = open.first else { return nil }
    if open.count == 1 {
        let line = AlarmHouseText.openDoor(first.name, old: first.old)
        return (line, line)
    }
    let old = open.filter(\.old).count, now = open.count - old
    let line = old > 0 && now > 0 ? AlarmHouseText.openMix(now: now, old: old) : AlarmHouseText.openCount(open.count, old: old > 0)
    let spoken = now == 0 ? AlarmHouseText.openOldSpoken(old) : old == 0 ? AlarmHouseText.openDoors(now, old: false)
        : AlarmHouseText.openMixSpoken(now: now, old: old)
    return (AlarmHouseText.others + GarageText.separator + line, AlarmHouseText.others + ", " + spoken)
}

/// "Disarm" / "wasn't sent", "No answer" / "from the alarm", "Didn't" / "disarm".
private func alarmRailRows(_ line: String) -> [String] {
    for end in [" wasn't sent", String(alarmNoAnswer.dropFirst(widgetNoAnswer.count))] where line.hasSuffix(end) {
        return [String(line.dropLast(end.count)), String(end.dropFirst())]
    }
    return line.split(separator: " ", maxSplits: 1).map(String.init)
}

/// A size to try: a share of the card's own text, or points that don't grow with iOS's text size.
public enum AlarmRailSize: Equatable, Sendable {
    case share(Double)
    case points(Double)
}

/// The words on their rows at one size.
public struct AlarmRailTry: Equatable, Sendable {
    public let rows: [String]
    public let size: AlarmRailSize
}

/// Nothing `AlarmRailMessage` draws is smaller. "from the alarm" needs it on the narrowest card.
public let alarmRailLeastSize = 11.5

/// Where iOS's text size makes even the smallest share too wide.
private let alarmRailSteps: [Double] = [40, 36, 32, 28, 24, 22, 20, 18, 17, 16, 15, 14, 13, 12, alarmRailLeastSize]

/// `shares` of `full` (the size of the card's text now, in points), none under `alarmRailLeastSize`: that size takes their place.
public func alarmRailSizes(_ shares: [Double], full: Double) -> [AlarmRailSize] {
    let kept = shares.filter { $0 * full >= alarmRailLeastSize }
    return kept.map(AlarmRailSize.share) + (kept.count == shares.count ? [] : [.points(alarmRailLeastSize)])
}

/// `alarmRailSizes`, then every smaller step down to `alarmRailLeastSize`; none is larger than the card's text.
public func alarmRailSizesToLeast(_ shares: [Double], full: Double) -> [AlarmRailSize] {
    alarmRailSizes(shares, full: full) + alarmRailSteps.filter { $0 <= max(full, alarmRailLeastSize) }.map(AlarmRailSize.points)
}

/// The words in the order tried: on one row, then on two. Always all of them: there is no short form.
public func alarmRailMessageTries(_ message: AlarmRailMessage, oneRow: [Double], twoRows: [Double], full: Double) -> [AlarmRailTry] {
    alarmRailSizes(oneRow, full: full).map { AlarmRailTry(rows: [message.line], size: $0) }
        + alarmRailSizesToLeast(twoRows, full: full).map { AlarmRailTry(rows: message.rows, size: $0) }
}
