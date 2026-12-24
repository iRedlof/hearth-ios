import Foundation

/// The places on the Alarm card where a key that sends can stand.
public enum AlarmKeyPlace: String, Codable, Sendable, CaseIterable { case panel, door, garage }

/// What the Alarm card's keys do, and since when. A key that has just taken the place of one that did
/// something else, or sent nothing, takes no tap for `widgetDoubleTapWindow`: a second tap meant for the
/// old key lands on it (QA-252, QA-269, QA-273). Drawing the same key again never starts that second
/// again, so a waiting Disarm or Stop works 1 s after it first appeared at the latest. Those two are held
/// back only when their place was tapped less than a second before (`refuses`).
public struct AlarmDrawnKeys: Codable, Sendable, Equatable {
    /// What a key that sends nothing does ("Check again", "Working…", a running word, no key).
    static let sendsNothing = ""

    struct Key: Codable, Sendable, Equatable {
        /// The command it sends (`DoorAction`, `LockAction` or `AlarmAction` raw value), else `sendsNothing`.
        let does: String
        /// When it took its place; nil: it was there at the first drawing known.
        let since: Date?
    }
    /// A later entry of the same timeline, which WidgetKit draws by itself.
    struct Later: Codable, Sendable, Equatable {
        let at: Date
        let keys: [String: [String]]
    }

    private(set) var places: [String: [Key]] = [:]
    private(set) var later: [Later] = []

    public init() {}

    /// The keys after a timeline is handed over: `cards` in order, the first drawn at `now`.
    public func drawing(_ cards: [(at: Date, card: AlarmSnapshot)], now: Date) -> AlarmDrawnKeys {
        guard let first = cards.first else { return self }
        var next = at(now).showing(alarmKeyCommands(first.card), from: now)
        next.later = cards.dropFirst().map { Later(at: $0.at, keys: alarmKeyCommands($0.card)) }
        return next.withoutUnchangedLater()
    }

    /// Whether the key for `action` had been in its place for less than a second at `tapped`. A key that
    /// isn't there then, as this record knows it, is not judged here: its revision is.
    public func isNew(_ action: String, in place: AlarmKeyPlace, tapped: Date) -> Bool {
        guard let since = at(tapped).places[place.rawValue]?.first(where: { $0.does == action })?.since else { return false }
        // A time after the tap: the clock was set back. It never blocks.
        return (0..<widgetDoubleTapWindow).contains(tapped.timeIntervalSince(since))
    }

    /// Whether this tap is taken as a double tap's second half. Every new key refuses it, except Disarm and
    /// Stop: someone may be waiting for those, so they refuse only when the same place was tapped less than
    /// a second before (`lastTap`, from `noteAlarmTap`). No such tap known, or a clock set back: they go through.
    public func refuses(_ action: String, in place: AlarmKeyPlace, tapped: Date, lastTap: Date?) -> Bool {
        guard isNew(action, in: place, tapped: tapped) else { return false }
        guard action == AlarmAction.disarm.rawValue || action == DoorAction.stop.rawValue else { return true }
        return lastTap.map { (0..<widgetDoubleTapWindow).contains(tapped.timeIntervalSince($0)) } ?? false
    }

    /// With the entries drawn by `date` taken in.
    private func at(_ date: Date) -> AlarmDrawnKeys {
        let due = later.prefix { $0.at <= date }
        var next = due.reduce(self) { $0.showing($1.keys, from: $1.at) }
        next.later = Array(later.dropFirst(due.count))
        return next
    }

    private func showing(_ keys: [String: [String]], from date: Date) -> AlarmDrawnKeys {
        var next = self
        next.places = Dictionary(uniqueKeysWithValues: keys.map { place, commands in
            guard let old = places[place] else { return (place, commands.map { Key(does: $0, since: nil) }) }
            return (place, commands.enumerated().map { index, command in
                // Side by side keys keep their halves; one wide key covers both.
                let under = old.count == commands.count ? [old[index]] : old
                let same = !under.isEmpty && under.allSatisfy { $0.does == command }
                return Key(does: command, since: same ? under[0].since : date)
            })
        })
        return next
    }

    /// Only the entries that change a key are kept, so an ordinary redraw writes nothing.
    private func withoutUnchangedLater() -> AlarmDrawnKeys {
        var shown = places.mapValues { $0.map(\.does) }
        var next = self
        next.later = later.filter { entry in
            defer { shown = entry.keys }
            return entry.keys != shown
        }
        return next
    }
}

/// What each key of this card sends, place by place, as `AlarmBeaconView` and `AlarmGarageRowView` draw it.
func alarmKeyCommands(_ card: AlarmSnapshot) -> [String: [String]] {
    let hasOrigin = !card.requestScope.isEmpty && !card.alarmRevision.isEmpty && !card.setup
    let nothing = [AlarmDrawnKeys.sendsNothing]
    return [AlarmKeyPlace.panel.rawValue: hasOrigin ? panelKeyCommands(card) : nothing,
            AlarmKeyPlace.door.rawValue: hasOrigin ? [doorKeyCommand(card)] : nothing,
            AlarmKeyPlace.garage.rawValue: hasOrigin ? [garageKeyCommand(card.garage)] : nothing]
}

private func panelKeyCommands(_ card: AlarmSnapshot) -> [String] {
    let recovery = card.error.map { beaconNeedsSettings($0) || beaconNeedsSignIn($0) } == true
    guard !recovery, !card.actionSlots.isEmpty else { return [AlarmDrawnKeys.sendsNothing] }
    return card.actionSlots.map { action in
        let checks = card.operation?.action == action.rawValue
            && (card.operation?.sendUncertain == true || card.operation?.notSent == true)
        return card.commandPending || checks || !card.actions.contains(action) ? AlarmDrawnKeys.sendsNothing : action.rawValue
    }
}

private func doorKeyCommand(_ card: AlarmSnapshot) -> String {
    let nothing = AlarmDrawnKeys.sendsNothing
    if card.lockProgress != nil { return nothing }
    if let held = card.lockHeld, held.key != .rowAction { return held.key == .tryAgain ? card.lockRetry ?? nothing : nothing }
    return card.commandPending ? nothing : card.doorAction?.rawValue ?? nothing
}

private func garageKeyCommand(_ garage: AlarmGarageRow?) -> String {
    guard let garage, garage.held?.key != .checkAgain, !garage.actionRevision.isEmpty else { return AlarmDrawnKeys.sendsNothing }
    return garage.action?.rawValue ?? AlarmDrawnKeys.sendsNothing
}
