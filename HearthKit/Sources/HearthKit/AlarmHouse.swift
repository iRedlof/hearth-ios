import Foundation

/// One row of the Alarm rail's door table (the owner's layout B): a house door and what it is
/// doing, status only ("Main · Shut", "Deck · Open 3m", "Others · 2 open"). Ported from Android
/// `AlarmHouse.kt`.
public struct AlarmHouseRow: Codable, Sendable, Equatable {
    public var name: String
    public var value: String
    /// Open: the value is set heavier and underlined.
    public var open: Bool
    /// What VoiceOver says: "Deck, open 3 minutes".
    public var spoken: String

    public init(name: String, value: String, open: Bool = false, spoken: String? = nil) {
        self.name = name; self.value = value; self.open = open
        self.spoken = spoken ?? "\(name), \(value.lowercased())"
    }
}

/// The rail's door table: the house doors that have no row in the body.
public struct AlarmHouseTable: Codable, Sendable, Equatable {
    public var rows: [AlarmHouseRow]
    /// Last known: the panel or a door could not be read just now. The rows keep their values and dim.
    public var stale: Bool
    /// The open doors in a few words, for a rail with no room for the table: "Deck open", "2 open".
    public var openLine: String?
    /// Why an arm failed, as Android says it under "Didn't arm": "Deck open", "2 doors open".
    public var openDoorsLine: String?
    /// The door that opened as the alarm went off ("Deck"); nil when no house door is the cause.
    public var triggerCause: String?

    public init(rows: [AlarmHouseRow], stale: Bool, openLine: String?, openDoorsLine: String? = nil,
                triggerCause: String? = nil) {
        self.rows = rows; self.stale = stale; self.openLine = openLine
        self.openDoorsLine = openDoorsLine; self.triggerCause = triggerCause
    }
}

public enum AlarmHouseText {
    public static let shut = "Shut"
    public static let open = "Open"
    public static let noSignal = "No signal"
    public static let others = "Others"
    public static let allShut = "All shut"
    static let unnamed = "Door"
    static let openSuffix = " open"
    static let doorsOpenSuffix = " doors open"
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
        return houseEntry(reading.door, label: houseTableLabel(reading, garageLabel: garageLabel), now: now)
    }
    let merged = mergedByLabel(entries)
    guard !merged.isEmpty, limit > 0 else { return nil }
    let stale = panelStale || readings.contains(where: \.failed)
    let openLabels = merged.filter(\.open).map(\.label)
    let single = openLabels.count == 1 ? openLabels[0] + AlarmHouseText.openSuffix : nil
    let openLine = openLabels.isEmpty ? nil : single ?? "\(openLabels.count)" + AlarmHouseText.openSuffix
    let openDoorsLine = openLabels.isEmpty ? nil : single ?? "\(openLabels.count)" + AlarmHouseText.doorsOpenSuffix
    let cause = triggeredAt.flatMap { houseTriggerCause(entries, triggeredAt: $0) }
    func row(_ entry: HouseEntry) -> AlarmHouseRow {
        AlarmHouseRow(name: entry.label, value: entry.value, open: entry.open, spoken: entry.spoken)
    }
    func table(_ rows: [AlarmHouseRow]) -> AlarmHouseTable {
        AlarmHouseTable(rows: rows, stale: stale, openLine: openLine, openDoorsLine: openDoorsLine, triggerCause: cause)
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
    let shown = Array(ranked.prefix(limit - 1)), hidden = ranked.dropFirst(limit - 1)
    let openCount = hidden.filter(\.open).count
    let summary = openCount > 0 ? "\(openCount)" + AlarmHouseText.openSuffix
        : hidden.contains(where: \.silent) ? AlarmHouseText.noSignal : AlarmHouseText.allShut
    let others = AlarmHouseRow(name: AlarmHouseText.others, value: summary, open: openCount > 0)
    return table(shown.map(row) + [others])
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

private func houseEntry(_ door: Door?, label: String, now: Date) -> HouseEntry {
    func silent() -> HouseEntry {
        HouseEntry(label: label, open: false, silent: true, since: nil, value: AlarmHouseText.noSignal,
                   spoken: "\(label), no signal")
    }
    guard let door else { return silent() }
    switch (door.kind, door.state) {
    case (.sensor, "off"), (.garage, "closed"):
        return HouseEntry(label: label, open: false, silent: false, since: door.since,
                          value: AlarmHouseText.shut, spoken: "\(label), shut")
    case (.sensor, "on"), (.garage, "open"), (.garage, "opening"), (.garage, "closing"):
        let length = door.since.map { houseOpenLength(now.timeIntervalSince($0)) }
        return HouseEntry(label: label, open: true, silent: false, since: door.since,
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
/// longest; else the first that reports.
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
        let open = group.filter(\.open)
        if let longest = open.min(by: { ($0.since ?? .distantPast) < ($1.since ?? .distantPast) }) {
            return longest
        }
        return group.first { !$0.silent } ?? group.first
    }
}
