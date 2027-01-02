import Foundation

/// One row of the Alarm rail's door table (the owner's layout B): a house door and what it is
/// doing, status only ("Main · Shut", "Deck · Open 3m", "Others · 2 open"). Ported from Android
/// `AlarmHouse.kt`.
public struct AlarmHouseRow: Codable, Sendable, Equatable {
    public var name: String
    public var value: String
    /// Open: the value is set heavier and underlined.
    public var open: Bool
    /// Last known: this door could not be read just now. The value says so ("Was shut") and is set lighter.
    public var old: Bool
    /// What VoiceOver says: "Deck, open 3 minutes", "Deck, was open".
    public var spoken: String

    public init(name: String, value: String, open: Bool = false, old: Bool = false, spoken: String? = nil) {
        self.name = name; self.value = value; self.open = open; self.old = old
        self.spoken = spoken ?? "\(name), \(value.lowercased())"
    }

    /// A row saved before `old` existed still decodes.
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        self.init(name: try values.decode(String.self, forKey: .name),
                  value: try values.decode(String.self, forKey: .value),
                  open: try values.decode(Bool.self, forKey: .open),
                  old: try values.decodeIfPresent(Bool.self, forKey: .old) ?? false,
                  spoken: try values.decode(String.self, forKey: .spoken))
    }
}

/// The rail's door table: the house doors that have no row in the body.
public struct AlarmHouseTable: Codable, Sendable, Equatable {
    public var rows: [AlarmHouseRow]
    /// The open doors in a few words, for a rail with no room for the table: "Deck open", "2 open";
    /// last known "Deck was open", "2 were open"; some of each "1 open, 1 was open", never one sum.
    public var openLine: String?
    /// Why an arm failed, as Android says it under "Didn't arm": "Deck open", "2 doors open"
    /// (last known: "Deck was open", "2 doors were open"; some of each as in `openLine`).
    public var openDoorsLine: String?
    /// What VoiceOver says for either line when it speaks of both kinds: "1 door open, 1 was open when
    /// last checked". nil: the line itself.
    public var openSpoken: String?
    /// The door that opened as the alarm went off ("Deck"); nil when no house door is the cause.
    public var triggerCause: String?
    /// The open doors besides that one, for the rail's line below its name (`AlarmRailMessage.others`); nil without that one.
    public var otherOpen: [AlarmOpenDoor]?

    public init(rows: [AlarmHouseRow], openLine: String?, openDoorsLine: String? = nil,
                openSpoken: String? = nil, triggerCause: String? = nil, otherOpen: [AlarmOpenDoor]? = nil) {
        self.rows = rows; self.openLine = openLine; self.otherOpen = otherOpen
        self.openDoorsLine = openDoorsLine; self.openSpoken = openSpoken; self.triggerCause = triggerCause
    }
}

public enum AlarmHouseText {
    public static let shut = "Shut"
    public static let open = "Open"
    public static let noSignal = "No signal"
    public static let others = "Others"
    public static let allShut = "All shut"
    /// Last known, without how long: the door may have changed since.
    public static let wasShut = "Was shut"
    public static let wasOpen = "Was open"
    /// Several doors in one row, at least one of them last known.
    public static let wereShut = "Were shut"
    static let unnamed = "Door"

    /// "2 open"; "1 was open" and "2 were open" when they are last known.
    static func openCount(_ count: Int, old: Bool) -> String { "\(count)" + openSuffix(count, old: old) }
    /// "2 doors open", "2 doors were open".
    static func openDoors(_ count: Int, old: Bool) -> String { "\(count) doors" + openSuffix(count, old: old) }
    /// "Deck open", "Deck was open".
    static func openDoor(_ label: String, old: Bool) -> String { label + openSuffix(1, old: old) }

    /// Doors that are open now and doors that were: "1 open, 1 was open". Two facts, the sure one first; a line that
    /// has to break breaks between them.
    static func openMix(now: Int, old: Int) -> String { hold(openCount(now, old: false)) + ", " + hold(openCount(old, old: true)) }
    /// "1 door open, 1 was open when last checked".
    static func openMixSpoken(now: Int, old: Int) -> String {
        "\(now) \(now == 1 ? "door" : "doors") open, " + openOldSpoken(old)
    }
    static func openOldSpoken(_ count: Int) -> String { openCount(count, old: true) + " when last checked" }
    private static func hold(_ fact: String) -> String { fact.replacingOccurrences(of: " ", with: "\u{00A0}") }

    private static func openSuffix(_ count: Int, old: Bool) -> String {
        guard old else { return " open" }
        return count == 1 ? " was open" : " were open"
    }
}

/// A door that opened from this long before the alarm went off to this long after it is its cause
/// (Android's trigger window).
enum AlarmHouseTriggerWindow {
    static let before: TimeInterval = 180
    static let after: TimeInterval = 5
}

public enum AlarmHouseMetrics {
    /// Beside the garage's row in the body the rail has room for three rows; without it, four.
    public static let rowsBesideGarage = 3
    public static let rowsWithoutGarage = 4
}

/// How many rows the table may show, the "Others" row included.
public func alarmHouseRowLimit(hasGarage: Bool) -> Int {
    hasGarage ? AlarmHouseMetrics.rowsBesideGarage : AlarmHouseMetrics.rowsWithoutGarage
}

/// The Doors selection's doors that have no row in the body, in saved order: no lock (the front
/// door has its row, and the table only says Shut or Open) and not the Alarm card's garage.
public func alarmHouseDoorIDs(_ config: HaConfig) -> [String] {
    let garage = garageSelectedID(config)
    var seen = Set<String>()
    return config.doorIds.filter { id in
        guard let kind = doorKindForID(id), kind != .lock, id != garage else { return false }
        return seen.insert(id).inserted
    }
}

/// A door's table label: its name without a trailing " door" ("Main Door" → "Main"); "Door" when
/// nothing is left.
public func alarmHouseLabel(_ name: String) -> String {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let suffix = " door"
    let stripped = trimmed.lowercased().hasSuffix(suffix) ? String(trimmed.dropLast(suffix.count)) : trimmed
    let label = stripped.trimmingCharacters(in: .whitespacesAndNewlines)
    return label.isEmpty ? AlarmHouseText.unnamed : label
}

/// One house door as read. `door` is nil when it was never read, or the reply is not this door;
/// `failed` means the latest read failed (or is old), so `door` is last known.
public struct AlarmHouseReading: Sendable, Equatable {
    public let id: String
    public let door: Door?
    public let failed: Bool

    public init(id: String, door: Door?, failed: Bool = false) {
        self.id = id; self.door = door; self.failed = failed
    }
}

private struct HouseEntry {
    let label: String
    let open: Bool
    let silent: Bool
    let old: Bool
    let since: Date?
    let value: String
    let spoken: String
}

/// The rail's table for the doors in `readings`, at most `limit` rows. A door that is the garage's
/// own sensor (`isGarageSensor`) is left out: the garage has its row. Doors that share
/// a label are one row, open if any is. With more doors than rows, the ones that matter most stay
/// (open longest first, then not reporting, then saved order) and the rest fold into "Others".
/// nil when no door is left for the table. `triggeredAt` is when a triggered alarm went off: the
/// latest door that opened in the trigger window is named as its cause.
public func alarmHouseTable(_ readings: [AlarmHouseReading], garageTitle: String?, limit: Int,
                            panelStale: Bool, now: Date, triggeredAt: Date? = nil) -> AlarmHouseTable? {
    let garageLabel = garageTitle.map(alarmHouseLabel)
    let entries = readings.compactMap { reading -> HouseEntry? in
        if isGarageSensor(reading, garageLabel: garageLabel) { return nil }
        return houseEntry(reading.door, label: houseTableLabel(reading, garageLabel: garageLabel),
                          old: panelStale || reading.failed, now: now)
    }
    let merged = mergedByLabel(entries)
    guard !merged.isEmpty, limit > 0 else { return nil }
    let open = merged.filter(\.open), oldCount = open.filter(\.old).count, sureCount = open.count - oldCount
    let openOld = oldCount > 0, mixed = openOld && sureCount > 0
    let single = open.count == 1 ? AlarmHouseText.openDoor(open[0].label, old: openOld) : nil
    let mix = mixed ? AlarmHouseText.openMix(now: sureCount, old: oldCount) : nil
    let openLine = open.isEmpty ? nil : mix ?? single ?? AlarmHouseText.openCount(open.count, old: openOld)
    let openDoorsLine = open.isEmpty ? nil : mix ?? single ?? AlarmHouseText.openDoors(open.count, old: openOld)
    let openSpoken = mixed ? AlarmHouseText.openMixSpoken(now: sureCount, old: oldCount) : nil
    let cause = triggeredAt.flatMap { houseTriggerCause(entries, triggeredAt: $0) }
    let otherOpen = cause.map { cause in
        open.filter { $0.label.caseInsensitiveCompare(cause) != .orderedSame }.map { AlarmOpenDoor(name: $0.label, old: $0.old) }
    }
    func row(_ entry: HouseEntry) -> AlarmHouseRow {
        AlarmHouseRow(name: entry.label, value: entry.value, open: entry.open, old: entry.old, spoken: entry.spoken)
    }
    func table(_ rows: [AlarmHouseRow]) -> AlarmHouseTable {
        AlarmHouseTable(rows: rows, openLine: openLine, openDoorsLine: openDoorsLine, openSpoken: openSpoken, triggerCause: cause,
                        otherOpen: otherOpen)
    }
    guard merged.count > limit else { return table(merged.map(row)) }
    let ranked = merged.enumerated().sorted { lhs, rhs in
        let left = houseRank(lhs.element), right = houseRank(rhs.element)
        if left != right { return left < right }
        if lhs.element.open, rhs.element.open {
            let l = lhs.element.since ?? .distantPast, r = rhs.element.since ?? .distantPast
            if l != r { return l < r }
        }
        return lhs.offset < rhs.offset
    }.map(\.element)
    func folded(_ named: Int) -> (rows: [AlarmHouseRow], others: [AlarmHouseRow]) {
        (ranked.prefix(named).map(row), othersRows(Array(ranked.dropFirst(named))))
    }
    // Others takes two rows when it speaks of doors open now and doors that were: one named door less.
    let one = folded(limit - 1), fits = one.rows.count + one.others.count <= limit
    let chosen = fits || limit < 2 ? one : folded(limit - 2)
    return table(Array((chosen.rows + chosen.others).prefix(limit)))
}

/// The doors folded into "Others": the open ones counted, else one without a signal, else all shut.
/// Last known when one of the doors it speaks of is. Doors open now and doors that were get a row each, the
/// sure ones first.
private func othersRows(_ hidden: [HouseEntry]) -> [AlarmHouseRow] {
    let old = hidden.filter { $0.open && $0.old }.count, now = hidden.filter(\.open).count - old
    guard old > 0, now > 0 else { return [othersRow(hidden)] }
    return [AlarmHouseRow(name: AlarmHouseText.others, value: AlarmHouseText.openCount(now, old: false), open: true,
                          spoken: "\(AlarmHouseText.others), \(now) \(now == 1 ? "door" : "doors") open"),
            AlarmHouseRow(name: "", value: AlarmHouseText.openCount(old, old: true), open: true, old: true,
                          spoken: AlarmHouseText.openOldSpoken(old))]
}

private func othersRow(_ hidden: [HouseEntry]) -> AlarmHouseRow {
    let open = hidden.filter(\.open)
    if !open.isEmpty {
        let old = open.contains(where: \.old)
        return AlarmHouseRow(name: AlarmHouseText.others, value: AlarmHouseText.openCount(open.count, old: old), open: true, old: old)
    }
    if hidden.contains(where: \.silent) { return AlarmHouseRow(name: AlarmHouseText.others, value: AlarmHouseText.noSignal) }
    let old = hidden.contains(where: \.old)
    return AlarmHouseRow(name: AlarmHouseText.others, value: old ? AlarmHouseText.wereShut : AlarmHouseText.allShut, old: old)
}

/// The open door whose opening is closest before (or just after) the alarm went off.
private func houseTriggerCause(_ entries: [HouseEntry], triggeredAt: Date) -> String? {
    entries.filter { entry in
        guard entry.open, let since = entry.since else { return false }
        let before = triggeredAt.timeIntervalSince(since)
        return before <= AlarmHouseTriggerWindow.before && before >= -AlarmHouseTriggerWindow.after
    }
    .max { ($0.since ?? .distantPast) < ($1.since ?? .distantPast) }?.label
}

/// The garage's own contact sensor: Home Assistant calls it a garage door, and its name fits the garage's. Every other door, also
/// one whose class isn't known, is a door of its own.
private func isGarageSensor(_ reading: AlarmHouseReading, garageLabel: String?) -> Bool {
    guard let garageLabel, let door = reading.door, door.isGarageDoor else { return false }
    return houseLabel(alarmHouseLabel(door.name), belongsTo: garageLabel)
}

/// A door's label in the table. A door of its own that would read like the garage's row says its full name: "Garage Door".
private func houseTableLabel(_ reading: AlarmHouseReading, garageLabel: String?) -> String {
    let name = reading.door?.name ?? doorFallbackName(reading.id), label = alarmHouseLabel(name)
    guard let garageLabel, label.caseInsensitiveCompare(garageLabel) == .orderedSame,
          !isGarageSensor(reading, garageLabel: garageLabel) else { return label }
    let full = name.trimmingCharacters(in: .whitespacesAndNewlines)
    return full.isEmpty ? label : full
}

/// The name of the garage's own contact sensor: the same label, or the garage's label ending in it
/// ("Wyze Garage" and "Garage").
private func houseLabel(_ label: String, belongsTo garageLabel: String) -> Bool {
    label.caseInsensitiveCompare(garageLabel) == .orderedSame
        || garageLabel.lowercased().hasSuffix(" " + label.lowercased())
}

private func houseRank(_ entry: HouseEntry) -> Int { entry.open ? 0 : entry.silent ? 1 : 2 }

/// `old`: the door is last known, so its value says what it was, never for how long.
private func houseEntry(_ door: Door?, label: String, old: Bool, now: Date) -> HouseEntry {
    func silent() -> HouseEntry {
        HouseEntry(label: label, open: false, silent: true, old: false, since: nil, value: AlarmHouseText.noSignal,
                   spoken: "\(label), no signal")
    }
    guard let door else { return silent() }
    switch (door.kind, door.state) {
    case (.sensor, "off"), (.garage, "closed"):
        return HouseEntry(label: label, open: false, silent: false, old: old, since: door.since,
                          value: old ? AlarmHouseText.wasShut : AlarmHouseText.shut,
                          spoken: "\(label), " + (old ? "was shut" : "shut"))
    case (.sensor, "on"), (.garage, "open"), (.garage, "opening"), (.garage, "closing"):
        guard !old else {
            return HouseEntry(label: label, open: true, silent: false, old: true, since: door.since,
                              value: AlarmHouseText.wasOpen, spoken: "\(label), was open")
        }
        let length = door.since.map { houseOpenLength(now.timeIntervalSince($0)) }
        return HouseEntry(label: label, open: true, silent: false, old: false, since: door.since,
                          value: length.map { AlarmHouseText.open + " " + $0.short } ?? AlarmHouseText.open,
                          spoken: "\(label), open" + (length.map { " " + $0.spoken } ?? ""))
    default:
        return silent()
    }
}

/// "3m", "2h", "1d", and how VoiceOver says it. Never under a minute.
func houseOpenLength(_ seconds: TimeInterval) -> (short: String, spoken: String) {
    let minutes = max(1, Int(seconds / 60))
    let (value, short, unit): (Int, String, String) =
        minutes < 60 ? (minutes, "m", "minute")
        : minutes < 24 * 60 ? (minutes / 60, "h", "hour")
        : (minutes / (24 * 60), "d", "day")
    return ("\(value)\(short)", "\(value) \(unit)\(value == 1 ? "" : "s")")
}

/// Doors that share a label (any case) read as one row: open if any is, for as long as the
/// longest, one read just now before a last known one; else shut, last known if any of them is.
private func mergedByLabel(_ entries: [HouseEntry]) -> [HouseEntry] {
    var order: [String] = []
    var groups: [String: [HouseEntry]] = [:]
    for entry in entries {
        let key = entry.label.lowercased()
        if groups[key] == nil { order.append(key) }
        groups[key, default: []].append(entry)
    }
    return order.compactMap { key in
        guard let group = groups[key] else { return nil }
        let open = group.filter(\.open), read = open.filter { !$0.old }
        if let longest = (read.isEmpty ? open : read).min(by: { ($0.since ?? .distantPast) < ($1.since ?? .distantPast) }) {
            return longest
        }
        return group.first(where: \.old) ?? group.first { !$0.silent } ?? group.first
    }
}
