import Foundation

/// Whether somebody disarmed since Goodnight began (QA-986). The card's Disarm leaves a mark in the store, seen at once also in
/// the middle of a step; one at the keypad, or from elsewhere, shows in the panel's own readings. Once seen it stays.
final class GoodnightDisarmWatch: @unchecked Sendable {
    enum Answer: Sendable { case no, yes, unknown }

    /// One look at the panel between two steps waits at most this long.
    static let lookLimit: TimeInterval = 3
    /// The phone's and the home's clocks may differ by this much: a change no older than this before Goodnight's start can be newer.
    static let clockMargin: TimeInterval = 5 * 60
    /// The home's log is asked from so long before the panel's last change on. Its answer covers one day from there, so surely that change.
    static let logReach: TimeInterval = 23 * 60 * 60

    /// nil: no alarm is set up, so there is nothing to disarm.
    private let entityID: String?
    private let store: HaStateStore?
    /// On the phone's clock.
    private let started: Date
    /// The store's mark when Goodnight began; nil: it couldn't be read.
    private let markThen: HaDisarmMark?
    private let lock = NSLock()
    /// The panel in its last reading; nil: none yet.
    private var panelLast: AlarmState?
    private var readingLast: HaStateReading?
    private var seen = false
    /// When the last reading came that said off.
    private var offAt: Date?
    /// Off, but nobody can say yet whether it was on meanwhile: the home's log is asked.
    private var doubt: Doubt?

    private enum Doubt: Equatable {
        /// Off in two readings, but changed in between, from this time of the home's on. Somebody may have armed and disarmed, or the
        /// panel was gone for a moment, or the home started again.
        case changed(since: Date?)
        /// Goodnight couldn't read the panel when it began, and its first reading shows a change that may be newer than that.
        case readLate
    }

    init(entityID: String, store: HaStateStore?, started: Date) {
        self.entityID = entityID.hasPrefix("alarm_control_panel.") ? entityID : nil
        self.store = store
        self.started = started
        markThen = try? store?.disarmMark()     // unreadable is an answer too: not known, so no Arm
    }

    /// The panel as Goodnight found it. Without it the first later reading has to say whether it is older than Goodnight.
    func began(_ reading: HaStateReading?) {
        guard let state = panel(in: reading) else { return }
        lock.withLock { panelLast = state; readingLast = reading }
    }

    /// A later reading of the panel: off now and on before is a Disarm. Off both times, but changed in between, can be one, or a
    /// panel that was gone for a moment: only the home's own times are compared. If this is the first reading, off is as Goodnight
    /// found it only when its last change is surely older than Goodnight.
    func saw(_ reading: HaStateReading?) {
        guard let now = panel(in: reading) else { return }
        lock.withLock {
            let before = panelLast
            panelLast = now; readingLast = reading
            guard Self.isOff(now) else { return }
            offAt = reading?.checkedAt
            guard let before else {
                if now.lastChanged.map({ $0 < started.addingTimeInterval(-Self.clockMargin) }) != true { doubt = .readLate }
                return
            }
            if !Self.isOff(before) { seen = true } else if before.lastChanged != now.lastChanged {
                doubt = doubt ?? .changed(since: before.lastChanged)
            }
        }
    }

    /// An "armed" that came later than this is a new one.
    var offSeenAt: Date? { lock.withLock { offAt } }

    /// The panel in the last reading that showed it; nil: none yet.
    var panel: AlarmState? { lock.withLock { panelLast } }
    var lastReading: HaStateReading? { lock.withLock { readingLast } }

    var answer: Answer {
        guard entityID != nil else { return .no }
        let (seen, certain) = lock.withLock { (self.seen, panelLast != nil && doubt == nil) }
        if seen { return .yes }
        guard let markThen, let markNow = try? store?.disarmMark() else { return .unknown }
        if markNow != markThen {
            lock.withLock { self.seen = true }
            return .yes
        }
        return certain ? .no : .unknown
    }

    /// For the garages, the lights and the lock: they go on unless somebody is known to have disarmed.
    var mayGoOn: Bool { answer != .yes }
    /// For the Arm: only when it is certain that nobody has.
    var mayArm: Bool { answer == .no }

    /// Looks at the panel once, between two steps, and asks the home's log if that leaves a doubt. No answer changes nothing.
    /// `log`: the panel's log since a time of the home's.
    func look(_ read: @escaping @Sendable () async -> HaStateReading?, log: @escaping @Sendable (Date) async -> String?) async {
        guard entityID != nil, mayGoOn else { return }
        saw(await withinTimeLimit(Self.lookLimit) { await read() })
        let (asked, until) = lock.withLock { (seen ? nil : doubt, panelLast?.lastChanged) }
        guard let asked, let until else { return }
        let from = until.addingTimeInterval(-Self.logReach)
        guard let body = await withinTimeLimit(Self.lookLimit, { await log(from) }) else { return }
        let after = if case .changed(let since?) = asked { max(since, from) } else { from }
        guard let changes = Self.changes(inLog: body, after: after, until: until) else { return }
        lock.withLock {
            guard panelLast?.lastChanged == until, doubt == asked else { return }       // it has changed again meanwhile
            switch asked {
            case .changed(nil): break
            case .changed: if changes.contains(where: Self.isOn) { seen = true } else { doubt = nil }
            case .readLate: if Self.wasOffBefore(started, in: changes) { doubt = nil }
            }
        }
    }

    typealias Change = (at: Date, state: String)

    /// The panel's changes between the two times; nil: the log doesn't say. The home writes its log a few seconds late, so it
    /// counts only once the panel's latest change is in it.
    static func changes(inLog body: String, after: Date, until: Date) -> [Change]? {
        guard let rows = (try? JSONSerialization.jsonObject(with: Data(body.utf8))) as? [[String: Any]] else { return nil }
        let changes = rows.compactMap { row -> Change? in
            guard let state = row["state"] as? String, let at = (row["when"] as? String).flatMap(parseOffsetDateTime) else { return nil }
            return (at, state)
        }.filter { $0.at > after && $0.at.timeIntervalSince(until) < logSlack }.sorted { $0.at < $1.at }
        guard let last = changes.last, last.state == "disarmed", abs(last.at.timeIntervalSince(until)) < logSlack else { return nil }
        return changes
    }

    /// Off already before Goodnight, and not on since. That it isn't on in the log since then isn't enough: armed long ago and
    /// disarmed just now looks the same there as gone for a moment. Disarmed twice with nothing between: the log may lack an arming.
    static func wasOffBefore(_ started: Date, in changes: [Change]) -> Bool {
        let known = changes.filter { isOn($0) || $0.state == "disarmed" }
        let sure = started.addingTimeInterval(-clockMargin)
        guard let then = known.last(where: { $0.at < sure }), !isOn(then) else { return false }
        let since = changes.filter { $0.at >= then.at }
        guard !zip(since, since.dropFirst()).contains(where: { $0.state == "disarmed" && $1.state == "disarmed" }) else { return false }
        return !known.contains { $0.at >= sure && isOn($0) }
    }

    private static func isOn(_ change: Change) -> Bool {
        ["arming", "pending", "triggered", "disarming"].contains(change.state) || change.state.hasPrefix("armed")
    }
    /// The same change can have two slightly different times in a state and in the log.
    private static let logSlack: TimeInterval = 0.5

    private static func isOff(_ panel: AlarmState) -> Bool { ["disarmed", "disarming"].contains(panel.state) }

    private func panel(in reading: HaStateReading?) -> AlarmState? {
        guard let entityID, let state = reading.flatMap({ alarmObservation($0, entityID: entityID) }),
              !["unavailable", "unknown"].contains(state.state) else { return nil }
        return state
    }
}

/// Changes with every Disarm the card's key began, whether it was sent or not.
struct HaDisarmMark: Equatable, Sendable { let operationID: String? }
