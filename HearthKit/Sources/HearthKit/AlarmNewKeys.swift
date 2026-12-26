import Foundation

/// The places on the Alarm card where a key that sends can stand.
public enum AlarmKeyPlace: String, Codable, Sendable, CaseIterable {
    case panel, door, garage

    /// Where a key that only reads was tapped, by the name its intent carries. nil: the header's ↻, or a drawing
    /// from before the name: that tap counts nowhere.
    public static func tapped(_ name: String) -> AlarmKeyPlace? { AlarmKeyPlace(rawValue: name) }
}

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
        /// Disarm that took the place of the step of an Arm tapped on this card.
        var afterOwnArm = false
    }
    /// A later entry of the same timeline, which WidgetKit draws by itself.
    struct Later: Codable, Sendable, Equatable {
        let at: Date
        let keys: [String: [String]]
        let ownArm: Bool
    }

    private(set) var places: [String: [Key]] = [:]
    private(set) var later: [Later] = []
    /// An Arm tapped on this card runs, as last drawn or since (`armStarted`): the next Disarm there follows it.
    private(set) var ownArm = false
    /// When this card's last Arm was tapped.
    private(set) var ownArmAt: Date?
    /// So long after it Disarm takes no tap: it can be there after a second now, and a second tap meant for the Arm key
    /// would land on it (QA-462).
    static let ownArmHolds: TimeInterval = 4

    /// Disarm was the last key in the panel's place that sent something: an Arm that comes there takes its place, also
    /// after "Working…" or a card without a reading. Optional, as files from before QA-532 have none.
    private(set) var disarmStood: Bool?
    /// Arm took Disarm's place then, and takes no tap until `armHeldUntil` (QA-532): iOS can keep the old card on screen
    /// while a tap already goes to the new one, and nothing tells Hearth when the new one is drawn.
    private(set) var armHeldFrom: Date?
    private(set) var armHeldUntil: Date?
    /// Old cards were seen for 50 s, with no known end.
    static let armHolds: TimeInterval = 180
    /// At least so long after a tap that was held.
    static let armHoldsAfterTap: TimeInterval = 30
    /// While Arm is held the card is drawn again so long after it began: entries of the one timeline, no read and no reload.
    static let armHeldRedraws: [TimeInterval] = [2, 10, 30, 60, 120]

    /// When the panel's "Check again" was last tapped, until an Arm begins: Arm that comes there within
    /// `armHoldsAfterCheck` is held as after a Disarm, as an old "Check again" can stay on screen just the same.
    private(set) var panelCheckedAt: Date?
    static let armHoldsAfterCheck: TimeInterval = 60

    public init() {}

    /// Whether Arm takes no tap at `date`. Before it began (the clock was set back) it never blocks.
    func holdsArm(at date: Date) -> Bool {
        guard let from = armHeldFrom, let until = armHeldUntil else { return false }
        return from <= date && date < until
    }

    /// After a tap at `tapped` that was held.
    func armTapHeld(at tapped: Date) -> AlarmDrawnKeys {
        var next = at(tapped)       // it may have begun with a planned entry
        guard next.holdsArm(at: tapped), let until = next.armHeldUntil else { return self }
        next.armHeldUntil = max(until, tapped.addingTimeInterval(Self.armHoldsAfterTap))
        return next
    }

    /// The panel's "Check again" was tapped.
    func checkTapped(at tapped: Date) -> AlarmDrawnKeys {
        var next = self
        next.panelCheckedAt = tapped
        return next
    }

    /// The keys after a timeline is handed over: `cards` in order, the first drawn at `now`.
    public func drawing(_ cards: [(at: Date, card: AlarmSnapshot)], now: Date) -> AlarmDrawnKeys {
        guard let first = cards.first else { return self }
        var next = at(now).showing(alarmKeyCommands(first.card), ownArm: ownArmRuns(first.card), from: now)
        // After a slow read an entry's time can be over already: iOS draws it now, so its keys count from now.
        next.later = cards.dropFirst().map { Later(at: max($0.at, now), keys: alarmKeyCommands($0.card), ownArm: ownArmRuns($0.card)) }
        return next.withoutUnchangedLater()
    }

    /// The store let an Arm of this card begin. Kept at once: "Working…" may never be drawn.
    func armStarted(at tapped: Date) -> AlarmDrawnKeys {
        var next = self
        next.ownArm = true
        next.ownArmAt = tapped
        next.panelCheckedAt = nil     // its "Try again" isn't held
        next.later = later.map { Later(at: $0.at, keys: $0.keys, ownArm: true) }   // handed over before it
        return next
    }

    /// Whether the key for `action` had been in its place for less than a second at `tapped`. A key that
    /// isn't there then, as this record knows it, is not judged here: its revision is.
    public func isNew(_ action: String, in place: AlarmKeyPlace, tapped: Date) -> Bool {
        newKey(action, in: place, tapped: tapped) != nil
    }

    private func newKey(_ action: String, in place: AlarmKeyPlace, tapped: Date) -> Key? {
        guard let key = at(tapped).places[place.rawValue]?.first(where: { $0.does == action }), let since = key.since,
              // A time after the tap: the clock was set back. It never blocks.
              (0..<widgetDoubleTapWindow).contains(tapped.timeIntervalSince(since)) else { return nil }
        return key
    }

    /// Whether this tap is taken as a double tap's second half. Every new key refuses it, except Disarm and
    /// Stop: someone may be waiting for those, so they refuse only when the same place was tapped less than
    /// a second before (`lastTap`, from `noteAlarmTap`). No such tap known, or a clock set back: they go through.
    /// Disarm after this card's own Arm refuses all the same: a tap on "Working…" isn't known, and nobody needs
    /// it in that second; nor before that Arm's tap is `ownArmHolds` old. While the alarm is going off (`goingOff`)
    /// Disarm refuses nothing.
    public func refuses(_ action: String, in place: AlarmKeyPlace, tapped: Date, lastTap: Date?, goingOff: Bool) -> Bool {
        if action == AlarmAction.disarm.rawValue, !goingOff, let arm = ownArmAt,
           (0..<Self.ownArmHolds).contains(tapped.timeIntervalSince(arm)) { return true }
        if place == .panel, AlarmAction(rawValue: action)?.isArm == true, at(tapped).holdsArm(at: tapped) { return true }
        guard let key = newKey(action, in: place, tapped: tapped) else { return false }
        if action == AlarmAction.disarm.rawValue {
            if goingOff { return false }
            if key.afterOwnArm { return true }
        } else if action != DoorAction.stop.rawValue { return true }
        return lastTap.map { (0..<widgetDoubleTapWindow).contains(tapped.timeIntervalSince($0)) } ?? false
    }

    /// With the entries drawn by `date` taken in.
    private func at(_ date: Date) -> AlarmDrawnKeys {
        let due = later.prefix { $0.at <= date }
        var next = due.reduce(self) { $0.showing($1.keys, ownArm: $1.ownArm, from: $1.at) }
        next.later = Array(later.dropFirst(due.count))
        return next
    }

    private func showing(_ keys: [String: [String]], ownArm: Bool, from date: Date) -> AlarmDrawnKeys {
        var next = self
        next.ownArm = ownArm
        let panel = (keys[AlarmKeyPlace.panel.rawValue] ?? []).compactMap(AlarmAction.init(rawValue:))
        // The keys themselves too: a file from before QA-532 knows only those.
        let stood = disarmStood == true || places[AlarmKeyPlace.panel.rawValue]?.contains { $0.does == AlarmAction.disarm.rawValue } == true
        next.disarmStood = panel.contains(.disarm) || stood ? true : nil
        if stood, !panel.contains(.disarm), panel.contains(where: \.isArm) {
            next.disarmStood = nil
            next.armHeldFrom = date
            next.armHeldUntil = date.addingTimeInterval(Self.armHolds)
        }
        next.places = Dictionary(uniqueKeysWithValues: keys.map { place, commands in
            guard let old = places[place] else { return (place, commands.map { Key(does: $0, since: nil) }) }
            return (place, commands.enumerated().map { index, command in
                // Side by side keys keep their halves; one wide key covers both.
                let under = old.count == commands.count ? [old[index]] : old
                let same = !under.isEmpty && under.allSatisfy { $0.does == command }
                return same ? Key(does: command, since: under[0].since, afterOwnArm: under[0].afterOwnArm)
                    : Key(does: command, since: date, afterOwnArm: self.ownArm && command == AlarmAction.disarm.rawValue)
            })
        })
        return next.heldAfterCheck(from: date)
    }

    /// Arm has just taken the place of a "Check again" that was tapped: held from `date`, with the same end as after a Disarm.
    private func heldAfterCheck(from date: Date) -> AlarmDrawnKeys {
        guard let checked = panelCheckedAt, (0...Self.armHoldsAfterCheck).contains(date.timeIntervalSince(checked)),
              places[AlarmKeyPlace.panel.rawValue]?.contains(where: { AlarmAction(rawValue: $0.does)?.isArm == true && $0.since == date }) == true
        else { return self }
        var next = self
        next.panelCheckedAt = nil
        next.armHeldFrom = date
        next.armHeldUntil = date.addingTimeInterval(Self.armHolds)
        return next
    }

    /// Only the entries that change a key are kept, so an ordinary redraw writes nothing.
    private func withoutUnchangedLater() -> AlarmDrawnKeys {
        var shown = places.mapValues { $0.map(\.does) }, arm = ownArm
        var next = self
        next.later = later.filter { entry in
            defer { shown = entry.keys; arm = entry.ownArm }
            return entry.keys != shown || entry.ownArm != arm
        }
        return next
    }
}

/// The panel's newest reading says the alarm is going off. Without one: false, and the ordinary rule applies.
public func alarmGoingOff(_ panel: HaStateReading?) -> Bool {
    panel.flatMap { alarmObservation($0, entityID: $0.entityID)?.state } == "triggered"
}

/// An Arm tapped on this card is under way there. Goodnight's Arm is another record and doesn't count.
private func ownArmRuns(_ card: AlarmSnapshot) -> Bool {
    card.commandPending && card.operation.flatMap { AlarmAction(rawValue: $0.action) }?.isArm == true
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
        let checks = card.operation?.action == action.rawValue && card.operation?.onlyChecks == true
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
