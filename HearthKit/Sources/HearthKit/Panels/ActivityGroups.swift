import CoreGraphics
import Foundation

/// How a device's last event leaves it. The first kinds stand above the rest, in this order.
public enum ActivityStanding: Int, Sendable, Equatable {
    /// The alarm went off, or a lock jammed, and nothing has happened to it since: drawn in red.
    case goingOff, jammed
    /// Its last event was "opened".
    case open
    /// A lock whose last event was "unlocked".
    case unlocked
    case rest

    /// The word the count uses for a hidden row like this; nil for one the bare number may hide.
    var hiddenWord: String? {
        switch self {
        case .goingOff: "going off"
        case .jammed: "jammed"
        case .open: "open"
        case .unlocked: "unlocked"
        case .rest: nil
        }
    }

    /// In the order they stand in, the most serious first.
    static let named: [ActivityStanding] = [.goingOff, .jammed, .open, .unlocked]
}

/// One device's last 24 hours in one row.
public struct ActivityGroupRow: Sendable, Equatable, Identifiable {
    public let id: String
    /// SF Symbol name.
    public let icon: String
    public let name: String
    /// What happened, most complete first; each line is true on its own ("Opened 4 times · shut 11:13 AM").
    public let lines: [String]
    /// Its last event alone ("Shut 11:13 AM"), where no line has room. A jam that was solved stays in it.
    public let shortest: String
    public let standing: ActivityStanding

    public var urgent: Bool { standing == .goingOff || standing == .jammed }
}

/// The events of the last 24 hours as one row per device: what still goes off or is jammed, then what was opened
/// or unlocked last, then the newest. The device of the newest event is left out when its row would only repeat the rail; it
/// stays in red, with a count, or with what went off or jammed before. A door that was opened once and shut again, with
/// nothing else beside it, still says that it was open.
public func activityGroups(_ items: [ActivityItem], now: Date, zone: TimeZone = .current,
                           locale: Locale = .current) -> [ActivityGroupRow] {
    let shown = activityInWindow(items, now: now)
    guard let newest = shown.first else { return [] }
    let newestKey = activityGroupKey(newest)
    let time: (Date) -> String = {
        activityTimeLabel($0, now: now, zone: zone, locale: locale).replacingOccurrences(of: "Yest ", with: "yesterday ")
    }
    let groups = Dictionary(grouping: shown, by: activityGroupKey).map { ActivityGroup(key: $0.key, events: $0.value) }
    let told = groups.filter { $0.key != newestKey || $0.tellsMoreThanTheRail }
    if told.isEmpty { return groups.compactMap { $0.openedAndShutRow(time: time) } }
    return told.sorted { $0.sortsBefore($1) }.map { $0.row(time: time) }
}

/// What stands under the rows, most complete first; empty when every row is shown. A row that goes off, is
/// jammed, or was opened or unlocked last never hides behind the bare number: "+3 more · 1 jammed, 1 open, 1 unlocked". Where
/// that has no room it gets shorter from the end: "+3 more · 1 jammed, 1 open", then "+3 more · 1 jammed".
public func activityMoreLabels(_ page: PanelPage<ActivityGroupRow>, all: [ActivityGroupRow]) -> [String] {
    guard let more = page.moreLabel else { return [] }
    let hidden = all.dropFirst(page.shown.count)
    let words = ActivityStanding.named.compactMap { (standing: ActivityStanding) -> String? in
        let count = hidden.filter { $0.standing == standing }.count
        guard count > 0, let word = standing.hiddenWord else { return nil }
        return "\(count) \(word)"
    }
    guard !words.isEmpty else { return [more] }
    return (1...words.count).reversed().map { "\(more) · \(words.prefix($0).joined(separator: ", "))" }
}

/// The line a row draws under its name in at most `lines` lines of `width`: the most complete one that fits on one line,
/// else the plainest one if it fits at all, else the last event alone.
public func activityEventLine(_ row: ActivityGroupRow, width: CGFloat, lines: Int, measure: (String) -> CGFloat) -> String {
    if let whole = row.lines.first(where: { measure($0) <= width }) { return whole }
    guard let plainest = row.lines.last,
          panelWrappedLines(plainest, width: width, lines: lines, measure: measure) != nil else { return row.shortest }
    return plainest
}

private func activityGroupKey(_ item: ActivityItem) -> String {
    item.entityId.isEmpty ? "\(item.kind.rawValue)|\(activityPanelParts(item).name)" : item.entityId
}

private struct ActivityGroup {
    let key: String
    /// Newest first, never empty.
    let events: [ActivityItem]

    private var last: ActivityItem { events[0] }
    private var urgentEvent: ActivityItem? {
        events.first { Self.goesOff(Self.verb($0)) || Self.verb($0) == "jammed" }
    }

    private var standing: ActivityStanding {
        let verb = Self.verb(last)
        if Self.goesOff(verb) { return .goingOff }
        if verb == "jammed" { return .jammed }
        if verb == "opened" || verb == "open" { return .open }
        return verb == "unlocked" ? .unlocked : .rest
    }

    /// It still goes off or is jammed (the rail is never red), it has a count, or it went off or jammed before.
    var tellsMoreThanTheRail: Bool { urgentEvent != nil || timesCounted > 1 }

    /// How often the event worth counting happened.
    private var timesCounted: Int {
        guard let counted = Self.countedVerb(last.kind) else { return 0 }
        return events.filter { Self.verb($0) == counted }.count
    }

    private static func verb(_ item: ActivityItem) -> String { activityPanelParts(item).action }
    private static func goesOff(_ verb: String) -> Bool { verb.contains("triggered") }

    /// The event worth counting: a door that opened, a lock that unlocked. Its opposite follows from it.
    private static func countedVerb(_ kind: ActivityKind) -> String? {
        switch kind {
        case .door, .garage: "opened"
        case .lock, .carLock: "unlocked"
        case .charge: "plugged in"
        case .alarm: nil
        }
    }

    func sortsBefore(_ other: ActivityGroup) -> Bool {
        if standing != other.standing { return standing.rawValue < other.standing.rawValue }
        return last.at != other.last.at ? last.at > other.last.at : key < other.key
    }

    func row(time: (Date) -> String) -> ActivityGroupRow {
        let parts = activityPanelParts(last), whole = lines(time: time)
        let solved = urgentEvent != nil && urgentEvent != last
        return ActivityGroupRow(id: key, icon: activityPanelIcon(last, verb: parts.action), name: parts.name, lines: whole,
                                shortest: solved ? whole.last ?? "" : Self.sentence(lastEvent(time: time)), standing: standing)
    }

    /// A door or garage that was opened once and shut again, both in the order they happened; nil for any other device.
    func openedAndShutRow(time: (Date) -> String) -> ActivityGroupRow? {
        guard [.door, .garage].contains(last.kind), Self.verb(last) == "shut",
              let opened = events.first(where: { Self.verb($0) == "opened" }) else { return nil }
        let parts = activityPanelParts(last), lastLine = lastEvent(time: time)
        return ActivityGroupRow(id: key, icon: activityPanelIcon(last, verb: parts.action), name: parts.name,
                                lines: [Self.sentence("opened \(time(opened.at)) · \(lastLine)")],
                                shortest: Self.sentence(lastLine), standing: standing)
    }

    private func lastEvent(time: (Date) -> String) -> String {
        let verb = Self.verb(last)
        return "\(verb.isEmpty ? "changed" : verb) \(time(last.at))"
    }

    private func lines(time: (Date) -> String) -> [String] {
        let lastLine = lastEvent(time: time)
        // What went off or jammed is never folded away behind what came after it, and never stands
        // without it: both, in the order they happened.
        if let urgentEvent, urgentEvent != last {
            return [Self.sentence("\(Self.verb(urgentEvent)) \(time(urgentEvent.at)) · \(lastLine)")]
        }
        if let counted = Self.countedVerb(last.kind), timesCounted > 1 {
            // The count never stands alone: it would leave open what happened last.
            let times = Self.sentence("\(counted) \(timesCounted) times")
            return ["\(times) · \(Self.verb(last) == counted ? "last \(time(last.at))" : lastLine)"]
        }
        let line = Self.sentence(lastLine)
        return [activityAttribution(last).map { "\(line) · \($0)" }, line].compactMap { $0 }
    }

    private static func sentence(_ text: String) -> String { text.prefix(1).uppercased() + text.dropFirst() }
}
