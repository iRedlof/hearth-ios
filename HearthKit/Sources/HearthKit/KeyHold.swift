import Foundation

/// A key that must not take a tap meant for the key it replaced: once it stands where the old key was, it takes no tap
/// for a while, and for at least `holdsAfterTap` after a tap that was held.
public struct KeyHold: Codable, Sendable, Equatable {
    /// How long for Arm, and for Open and Unlock.
    static let armHolds: TimeInterval = 180, doorHolds: TimeInterval = 180, disarmHolds: TimeInterval = 10
    static let holdsAfterTap: TimeInterval = 30
    /// Before Try again of this phone's own Unlock or Open, a planned old key counts once it has stood so long: such a step
    /// ends right at its deadline, for which Check again is planned.
    static let plannedCountsBeforeRetry: TimeInterval = 5
    /// So long a key that sends Unlock or Open again waits after this phone's own one that failed, sent or not, whatever its
    /// word and whatever stood there before: from its first hand-over on. One only planned waits from its time on, and
    /// again from that hand-over. A tap in that time doesn't make it longer.
    static let retryHolds: TimeInterval = 5
    /// While it holds the card is drawn again so long after it began: entries of the one timeline, no read and no reload.
    static let redraws: [TimeInterval] = [2, 10, 30, 60, 120]

    /// The old key was the last one here that sent something, also with a card without keys in between.
    private(set) var oldStood = false
    /// A later entry of the timeline handed over last shows the old key from then on. It counts once that time has come,
    /// and not at all if another timeline comes before.
    private(set) var oldPlanned: Date?
    private(set) var from: Date?
    private(set) var until: Date?
    /// When a "Check again" after "Disarm wasn't sent" was answered: Disarm takes no tap for `disarmHolds` from then on, and a
    /// tap doesn't make that longer. All the rest here is Arm's.
    var disarmFrom: Date?
    /// The card handed over last with a key in Disarm's place had "Check again" there, after "Disarm wasn't sent". The first
    /// one after it with Disarm starts Disarm's wait, whoever read the alarm in between. nil: no, also in an older file.
    private(set) var checkStood: Bool?
    /// The failed command after which the key was handed over and waits or has waited: drawn again it doesn't wait anew.
    private(set) var retried: String?

    public func disarmWaits(at date: Date) -> Bool {
        disarmFrom.map { $0 <= date && date < $0.addingTimeInterval(Self.disarmHolds) } ?? false
    }

    /// Before it began (the clock was set back) it never blocks.
    public func holds(at date: Date) -> Bool {
        guard let from, let until else { return false }
        return from <= date && date < until
    }

    /// At `date`, with a planned old key that stands by then.
    private func due(at date: Date) -> KeyHold {
        guard let planned = oldPlanned, planned <= date else { return self }
        return oldTapped()
    }

    /// Another timeline is handed over at `now`: what the one before planned for later is gone.
    func replaced(at now: Date) -> KeyHold {
        var next = self
        if let planned = oldPlanned, planned > now { next.oldPlanned = nil }
        if isShort, let from, from > now { next.from = nil; next.until = nil }
        return next
    }

    /// A card with the `old` or the `new` key is handed over at `now`, to be drawn at `date`. It holds from `now` on, as
    /// another timeline can bring the new key sooner. `plans`: an old key planned for later doesn't count at once.
    /// `retry`: this phone's own command that failed and that the new key sends again. nil: the ordinary key.
    func showing(old: Bool, new: Bool, at date: Date, now: Date, holds: TimeInterval, plans: Bool = false,
                 retry: String? = nil) -> KeyHold {
        var next = self
        if old {
            if date <= now || !plans { next.oldStood = true } else { next.oldPlanned = oldPlanned ?? date }
        } else if new, let retry, !oldStood,
                  oldPlanned.map({ max(date, now) < $0.addingTimeInterval(Self.plannedCountsBeforeRetry) }) ?? true {
            next.oldPlanned = nil
            let free = until.map { $0 <= now } ?? true      // no wait runs, and none is planned by an earlier card of this timeline
            if retried != retry, free || (isShort && date <= now) {
                next.from = max(date, now)
                next.until = max(date, now).addingTimeInterval(Self.retryHolds)
            }
            if date <= now { next.retried = retry }
        } else if new, oldStood || oldPlanned != nil {
            next = KeyHold(oldStood: false, from: now, until: max(date, now).addingTimeInterval(holds), disarmFrom: disarmFrom,
                           checkStood: checkStood, retried: retry)
        }
        return next
    }

    /// The old key was tapped, so it was there, also on a card drawn before this was kept.
    func oldTapped() -> KeyHold {
        var next = self
        next.oldStood = true
        next.oldPlanned = nil
        next.checkStood = nil
        return next
    }

    /// A card is handed over at `now` and drawn at once, with this in Disarm's place: `check` again after "Disarm wasn't
    /// sent", `disarm`, or `arm`. None of them, as while a command runs: what stood there before still counts.
    func checked(_ check: Bool, disarm: Bool, arm: Bool, now: Date) -> KeyHold {
        guard check || disarm || arm else { return self }
        var next = self
        if disarm, !check, checkStood == true { next.disarmFrom = now }
        next.checkStood = check ? true : nil
        return next
    }

    /// After a tap on the new key at `date` that is held; nil: it isn't. `unnoted`: how long a new key that was drawn without
    /// being noted is held from this tap on; nil: not at all.
    func newTapped(at date: Date, unnoted: TimeInterval?) -> KeyHold? {
        if let holds = unnoted, due(at: date).oldStood { return due(at: date).showing(old: false, new: true, at: date, now: date, holds: holds) }
        guard self.holds(at: date) else { return nil }
        if isShort { return self }
        var next = self
        next.until = until.map { max($0, date.addingTimeInterval(Self.holdsAfterTap)) }
        return next
    }

    /// The 5 s wait, not the long one.
    private var isShort: Bool {
        guard let from, let until else { return false }
        return until.timeIntervalSince(from) < Self.holdsAfterTap
    }

    /// When a card handed over at `date` is drawn again: while it holds, and once more when it ends. For a key planned for
    /// later: when its 5 s end.
    func redraws(after date: Date) -> [Date] {
        if isShort, let from, let until, date < from { return [until] }
        guard holds(at: date), let from, let until else { return [] }
        return Self.redraws.map(from.addingTimeInterval).filter { $0 > date && $0 < until } + [until]
    }

    /// The same for Disarm's wait: once, when it ends.
    func disarmRedraws(after date: Date) -> [Date] {
        disarmWaits(at: date) ? [disarmFrom].compactMap { $0?.addingTimeInterval(Self.disarmHolds) } : []
    }
}

/// The holds of the Alarm card, place by place.
public struct AlarmKeyHolds: Sendable, Equatable {
    /// Arm in Disarm's place.
    var arm = KeyHold()
    /// Unlock, and the garage's Open, in the place of any other key that takes a tap there.
    var lock = KeyHold(), garage = KeyHold()

    public init() {}

    /// After these cards of one timeline.
    func drawing(_ cards: [(at: Date, card: AlarmSnapshot)], now: Date) -> AlarmKeyHolds {
        var next = self
        next.arm = arm.replaced(at: now); next.lock = lock.replaced(at: now); next.garage = garage.replaced(at: now)
        let open = DoorAction.open.rawValue, unlock = LockAction.unlock.rawValue
        // A Disarm planned behind a running Arm or Disarm counts once its time has come.
        let runs = cards.first.map { $0.card.commandPending && $0.card.operation?.isAlarmStep == true } ?? false
        for (at, card) in cards {
            let panel = panelKeys(card), door = lockKey(card), cover = garageKey(card)
            next.arm = next.arm.showing(old: panel.contains(.disarm), new: panel.contains(where: \.isArm),
                                        at: at, now: now, holds: KeyHold.armHolds, plans: runs)
            next.lock = next.lock.showing(old: door != nil && door != unlock, new: door == unlock,
                                          at: at, now: now, holds: KeyHold.doorHolds, plans: true,
                                          retry: failedUnlock(card))
            next.garage = next.garage.showing(old: cover != nil && cover != open, new: cover == open,
                                              at: at, now: now, holds: KeyHold.doorHolds, plans: true,
                                              retry: card.garage?.held?.key == .rowAction ? nil : card.garage?.heldOperation)     // nil: a failed Close
        }
        // Only the first card is on screen now; one planned for later may never come.
        if let card = cards.first?.card {
            let panel = panelKeys(card), arm = panel.contains(where: \.isArm)
            // By the record: after a failed reading the card has no actions, and still "Check again" in Disarm's place.
            let check = card.operation?.isUnsentDisarm == true && !arm && !card.setup && !card.requestScope.isEmpty
            next.arm = next.arm.checked(check, disarm: panel.contains(.disarm), arm: arm, now: now)
        }
        return next
    }

    /// The card at `date`, its held keys dimmed.
    fileprivate func dimming(_ card: AlarmSnapshot, at date: Date) -> AlarmSnapshot {
        var next = card
        if arm.holds(at: date), panelKeys(card).contains(where: \.isArm) { next.armDimmed = true }
        if arm.disarmWaits(at: date), panelKeys(card).contains(.disarm) { next.disarmDimmed = true }
        if lock.holds(at: date), lockKey(card) == LockAction.unlock.rawValue { next.unlockDimmed = true }
        if garage.holds(at: date), garageKey(card) == DoorAction.open.rawValue { next.garage?.openDimmed = true }
        return next
    }

    /// When these cards are drawn again, handed over at `date`: for each place where a key is held.
    fileprivate func redraws(of cards: [AlarmSnapshot], after date: Date) -> [Date] {
        (cards.contains { panelKeys($0).contains(where: \.isArm) } ? arm.redraws(after: date) : [])
            + (cards.contains { panelKeys($0).contains(.disarm) } ? arm.disarmRedraws(after: date) : [])
            + (cards.contains { lockKey($0) == LockAction.unlock.rawValue } ? lock.redraws(after: date) : [])
            + (cards.contains { garageKey($0) == DoorAction.open.rawValue } ? garage.redraws(after: date) : [])
    }
}

/// The panel's keys that send, as `AlarmBeaconView` draws them.
private func panelKeys(_ card: AlarmSnapshot) -> [AlarmAction] {
    guard !card.requestScope.isEmpty, !card.alarmRevision.isEmpty, !card.setup, !card.commandPending,
          !beaconNeedsSettings(card.error) else { return [] }     // sign-in errors too
    return card.actions
}

/// "Settings", "Sign in" or the row that asks to choose a door: it opens Hearth.
private let opensHearth = "settings"

/// What the front door's key does, as `AlarmBeaconView` draws it: a `LockAction`, "Check again" or `opensHearth`.
/// nil: it takes no tap.
private func lockKey(_ card: AlarmSnapshot) -> String? {
    guard !card.requestScope.isEmpty, !card.alarmRevision.isEmpty, !card.setup, card.lockProgress == nil else { return nil }
    switch card.lockHeld?.key {
    case .checkAgain: return WidgetHeldKey.checkAgain.rawValue
    case .tryAgain: return card.lockRetry
    case .busy: return nil
    case .rowAction, nil: break
    }
    if card.commandPending { return nil }
    if let action = card.doorAction { return action.rawValue }
    return !card.doorSelected || beaconNeedsSettings(card.doorError) ? opensHearth : nil     // sign-in errors too
}

/// The garage's, as `AlarmGarageRowView` draws it.
private func garageKey(_ card: AlarmSnapshot) -> String? {
    guard let garage = card.garage, !card.requestScope.isEmpty, !garage.actionRevision.isEmpty, !card.setup else { return nil }
    if garage.held?.key == .checkAgain { return WidgetHeldKey.checkAgain.rawValue }
    if let action = garage.action { return action.rawValue }
    return garage.progress == nil && beaconNeedsSettings(garage.error) ? opensHearth : nil
}

/// This phone's last Unlock, if the card still knows it: one that went through is gone, and while it runs there is no key.
private func failedUnlock(_ card: AlarmSnapshot) -> String? {
    guard let operation = card.operation else { return card.lockHeldOperation }
    return operation.action == LockAction.unlock.rawValue ? operation.id : nil
}

/// The Alarm widget's cards from `now` on, all from one read: the steps' own redraws, and a key dimmed for as long as
/// `holds` says. `handedOver`: when iOS gets them, if the read took long.
public func alarmWidgetCards(_ first: AlarmSnapshot, _ context: HaStoreSnapshot, holds: AlarmKeyHolds = AlarmKeyHolds(), now: Date,
                             handedOver: Date? = nil) -> [(at: Date, card: AlarmSnapshot)] {
    let handed = max(handedOver ?? now, now)
    func cards(_ dates: [Date]) -> [(at: Date, card: AlarmSnapshot)] {
        [(at: now, card: first)] + dates.map { (at: $0, card: alarmCurrentFeedback(first, context: context, now: $0)) }
    }
    let steps = alarmProgressTimeline(context, now: now).redraws
    let held = holds.redraws(of: cards(steps).map(\.card), after: handed)
    return cards(Set(steps + held).sorted()).map { (at: $0.at, card: holds.dimming($0.card, at: max($0.at, handed))) }
}
