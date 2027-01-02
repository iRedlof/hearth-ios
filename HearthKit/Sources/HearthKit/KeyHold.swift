import Foundation

/// A key that must not take a tap meant for the key it replaced: once it stands where the old key was, it takes no tap
/// for a while, and for at least `holdsAfterTap` after a tap that was held.
public struct KeyHold: Codable, Sendable, Equatable {
    /// How long for Arm, and for Open and Unlock.
    static let armHolds: TimeInterval = 180, doorHolds: TimeInterval = 180
    static let holdsAfterTap: TimeInterval = 30
    /// Before Try again of this phone's own Unlock or Open, a planned old key counts once it has stood so long: such a step
    /// ends right at its deadline, for which Check again is planned.
    static let plannedCountsBeforeRetry: TimeInterval = 5
    /// So long a key that sends Unlock or Open again waits after this phone's own one that failed, sent or not, whatever its
    /// word and whatever stood there before: from its first hand-over on. One only planned waits from its time on, and
    /// again from that hand-over. A tap in that time doesn't make it longer.
    static let retryHolds: TimeInterval = 5
    /// How long Disarm waits in the place of "Check again", of an Arm key, whoever armed, or of "Settings" and "Sign in", counted
    /// the same way. So long Arm waits after those two as well.
    /// Never in the entry delay or while the alarm is triggered (`HaStoreSnapshot.disarmRests`).
    static let disarmHolds: TimeInterval = 8
    /// How long the garage's Close waits where Stop, Open, "Check again", "Settings" or "Sign in" stood, counted the same way. Not where
    /// Close itself stood before its own step ran, as "Try again" of it. A tap in that time doesn't make it longer.
    static let closeHolds: TimeInterval = 8
    /// How long the front door's Lock waits where Unlock stood, or its "Try again", counted the same way. Where any other key stood last
    /// it takes a tap at once, and also after a Disarm that kept the door's key off for at least as long (`offSince`).
    static let relockHolds: TimeInterval = 8
    /// In a wait of Disarm that begins so soon after this phone's own Arm, "pending" may be the exit delay.
    static let exitDelayMayFollow: TimeInterval = 30
    /// While it holds the card is drawn again so long after it began: entries of the one timeline, no read and no reload.
    static let redraws: [TimeInterval] = [2, 10, 30, 60, 120]

    /// The old key was the last one here that sent something, also with a card without keys in between.
    private(set) var oldStood = false
    /// A later entry of the timeline handed over last shows the old key from then on. It counts once that time has come,
    /// and not at all if another timeline comes before.
    private(set) var oldPlanned: Date?
    /// "Settings" or "Sign in" stood here last: the new key then waits `disarmHolds`, unless a longer wait runs or is due. Only
    /// used for Arm. Optional: a file from before this has none.
    private(set) var settingsStood: Bool?
    /// When this phone's own Arm left, as long as no other key has stood here since and no reading has said armed or disarmed. Only
    /// used for Disarm.
    private(set) var ownArmSent: Date?
    /// Since when the cards have said that the front door takes no command after a Disarm (`LockRetryLeft`), until a key stands
    /// there again. Only used for Lock.
    private(set) var offSince: Date?
    private(set) var from: Date?
    private(set) var until: Date?
    /// The failed command after which the key was handed over and waits or has waited: drawn again it doesn't wait anew.
    private(set) var retried: String?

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

    /// Another timeline is handed over at `now`: what the one before planned for later is gone. `oldStays`: a short wait that was
    /// planned came from the old key, which still counts then. `settingsStay`: it came from "Settings" or "Sign in", the same.
    func replaced(at now: Date, oldStays: Bool = false, settingsStay: Bool = false) -> KeyHold {
        var next = self
        if let planned = oldPlanned, planned > now { next.oldPlanned = nil }
        if isShort, let from, from > now {
            next.from = nil; next.until = nil; next.oldStood = oldStood || oldStays
            if settingsStay { next.settingsStood = true }
        }
        return next
    }

    /// A card with the `old` or the `new` key is handed over at `now`, to be drawn at `date`. It holds from `now` on, as
    /// another timeline can bring the new key sooner; a short wait only from `date` on. `plans`: an old key planned for later doesn't
    /// count at once.
    /// `retry`: this phone's own command that failed and that the new key sends again. nil: the ordinary key.
    func showing(old: Bool, new: Bool, at date: Date, now: Date, holds: TimeInterval, plans: Bool = false,
                 retry: String? = nil) -> KeyHold {
        var next = self
        if old {
            next.offSince = nil
            if date <= now || !plans { next.oldStood = true; next.ownArmSent = nil } else { next.oldPlanned = oldPlanned ?? date }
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
            let shown = max(date, now)
            // A planned old key whose time has come stood here after the own Arm.
            next = KeyHold(oldStood: false, ownArmSent: oldPlanned == nil ? ownArmSent : nil, from: holds < Self.holdsAfterTap ? shown : now, until: shown.addingTimeInterval(holds),
                           retried: retry)
        } else if new, settingsStood == true {
            let shown = max(date, now), end = shown.addingTimeInterval(Self.disarmHolds)
            next.settingsStood = nil
            // A wait that runs keeps its beginning, so a long one stays long (`newTapped`): it only ends later.
            if let until, self.holds(at: now) || self.holds(at: shown) { next.until = max(until, end) } else { next.from = shown; next.until = end }
        }
        return next
    }

    /// A card with "Settings" or "Sign in" in this place is handed over. The old key before it still counts.
    func settingsShown() -> KeyHold {
        var next = self
        next.settingsStood = true
        return next
    }

    /// This phone's own Arm left at `sent`; nil: that doesn't count any more.
    func ownArm(sent: Date?) -> KeyHold {
        var next = self
        next.ownArmSent = sent
        return next
    }

    /// The first wait after this phone's own Arm, begun less than `exitDelayMayFollow` after it left. Once begun it counts to its end.
    var restsAfterOwnArm: Bool {
        guard let ownArmSent, let from else { return false }
        let after = from.timeIntervalSince(ownArmSent)      // less than 0: the clock was set back
        return after >= 0 && after < Self.exitDelayMayFollow
    }

    /// The old key was tapped, so it was there, also on a card drawn before this was kept.
    func oldTapped() -> KeyHold {
        var next = self
        next.oldStood = true
        next.oldPlanned = nil
        next.offSince = nil
        return next
    }

    /// A card that says the front door takes no command is handed over at `now`, to be drawn at `date`. Only one drawn at once counts.
    func off(at date: Date, now: Date) -> KeyHold {
        guard date <= now, offSince == nil else { return self }
        var next = self
        next.offSince = now
        return next
    }

    /// Lock comes back at `date` after at least as long without a key as it would wait, so it doesn't wait as well.
    func wasOffLong(at date: Date, now: Date) -> Bool {
        offSince.map { max(date, now).timeIntervalSince($0) >= Self.relockHolds } ?? false
    }

    /// Another key stood there since, or was tapped: the old one doesn't count any more. A wait that runs goes on.
    func forgettingOld() -> KeyHold {
        var next = self
        next.oldStood = false
        next.oldPlanned = nil
        next.offSince = nil
        return next
    }

    /// Disarm's wait from `now` on, before a card with it is handed over.
    func resting(from now: Date) -> KeyHold {
        var next = self
        next.from = now
        next.until = now.addingTimeInterval(Self.disarmHolds)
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

    /// The wait of 5 or 8 s, not the long one.
    private var isShort: Bool {
        guard let from, let until else { return false }
        return until.timeIntervalSince(from) < Self.holdsAfterTap
    }

    /// When a card handed over at `date` is drawn again: while it holds, and once more when it ends. For a key planned for
    /// later: when its short wait ends.
    func redraws(after date: Date) -> [Date] {
        if isShort, let from, let until, date < from { return [until] }
        guard holds(at: date), let from, let until else { return [] }
        return Self.redraws.map(from.addingTimeInterval).filter { $0 > date && $0 < until } + [until]
    }
}

/// The holds of the Alarm card, place by place.
public struct AlarmKeyHolds: Sendable, Equatable {
    /// Arm in the place of Disarm, and shorter of "Settings" or "Sign in".
    var arm = KeyHold()
    /// Disarm in the place of "Check again", of an Arm key, or of "Settings" or "Sign in".
    var disarm = KeyHold()
    /// Unlock, and the garage's Open, in the place of any other key that takes a tap there.
    var lock = KeyHold(), garage = KeyHold()
    /// The garage's Close, in the place of any other key that takes a tap there.
    var close = KeyHold()
    /// The front door's Lock in Unlock's place.
    var relock = KeyHold()

    public init() {}

    /// After these cards of one timeline.
    func drawing(_ cards: [(at: Date, card: AlarmSnapshot)], now: Date) -> AlarmKeyHolds {
        var next = self
        next.arm = arm.replaced(at: now, settingsStay: true); next.disarm = disarm.replaced(at: now, oldStays: true)
        next.lock = lock.replaced(at: now); next.garage = garage.replaced(at: now)
        next.close = close.replaced(at: now, oldStays: true); next.relock = relock.replaced(at: now, oldStays: true)
        let open = DoorAction.open.rawValue, shut = DoorAction.close.rawValue, unlock = LockAction.unlock.rawValue
        // A Disarm planned behind a running Arm or Disarm counts once its time has come.
        let runs = cards.first.map { $0.card.commandPending && $0.card.operation?.isAlarmStep == true } ?? false
        for (at, card) in cards {
            let panel = panelKeys(card), door = lockKey(card), cover = garageKey(card), settings = settingsStand(card)
            if settings { next.arm = next.arm.settingsShown() }
            next.arm = next.arm.showing(old: panel.contains(.disarm), new: panel.contains(where: \.isArm),
                                        at: at, now: now, holds: KeyHold.armHolds, plans: runs)
            // A card without a key there, as while a command runs, changes nothing: what stood there before still counts.
            let check = checkAgainStands(card), arms = panel.contains(where: \.isArm) && !panel.contains(.disarm)
            next.disarm = next.disarm.showing(old: check || arms || settings, new: panel.contains(.disarm) && !check,
                                              at: at, now: now, holds: KeyHold.disarmHolds, plans: true)
            next.lock = next.lock.showing(old: door != nil && door != unlock, new: door == unlock,
                                          at: at, now: now, holds: KeyHold.doorHolds, plans: true,
                                          retry: failedUnlock(card))
            if card.doorDimmed == true {        // never while a command of the card runs
                next.relock = next.relock.off(at: at, now: now)
            } else if door == LockAction.lock.rawValue, next.relock.wasOffLong(at: at, now: now) {
                if at <= now { next.relock = next.relock.forgettingOld() }
            } else if door == unlock || door == LockAction.lock.rawValue && card.lockHeld?.key != .tryAgain {
                next.relock = next.relock.showing(old: door == unlock, new: door != unlock, at: at, now: now, holds: KeyHold.relockHolds, plans: true)
            } else if door != nil, at <= now {
                next.relock = next.relock.forgettingOld()       // another key stood there last
            }
            next.garage = next.garage.showing(old: cover != nil && cover != open, new: cover == open,
                                              at: at, now: now, holds: KeyHold.doorHolds, plans: true,
                                              retry: card.garage?.held?.key == .rowAction ? nil : card.garage?.heldOperation)     // nil: a failed Close
            if cover == shut, card.garage?.held?.key == .tryAgain {
                // It sends this phone's own Close again. Stop stood there only while that one ran.
                if at <= now { next.close = next.close.forgettingOld() }
            } else {
                next.close = next.close.showing(old: cover != nil && cover != shut, new: cover == shut,
                                                at: at, now: now, holds: KeyHold.closeHolds, plans: true)
            }
        }
        return next
    }

    /// The card at `date`, its held keys dimmed.
    fileprivate func dimming(_ card: AlarmSnapshot, at date: Date) -> AlarmSnapshot {
        var next = card
        if arm.holds(at: date), panelKeys(card).contains(where: \.isArm) { next.armDimmed = true }
        if disarm.holds(at: date), panelKeys(card).contains(.disarm), !checkAgainStands(card) { next.disarmDimmed = true }
        if lock.holds(at: date), lockKey(card) == LockAction.unlock.rawValue { next.unlockDimmed = true }
        if relock.holds(at: date), lockKey(card) == LockAction.lock.rawValue { next.lockDimmed = true }
        if garage.holds(at: date), garageKey(card) == DoorAction.open.rawValue { next.garage?.openDimmed = true }
        if close.holds(at: date), garageKey(card) == DoorAction.close.rawValue { next.garage?.closeDimmed = true }
        return next
    }

    /// When these cards are drawn again, handed over at `date`: for each place where a key is held.
    fileprivate func redraws(of cards: [AlarmSnapshot], after date: Date) -> [Date] {
        (cards.contains { panelKeys($0).contains(where: \.isArm) } ? arm.redraws(after: date) : [])
            + (cards.contains { panelKeys($0).contains(.disarm) } ? disarm.redraws(after: date) : [])
            + (cards.contains { lockKey($0) == LockAction.unlock.rawValue } ? lock.redraws(after: date) : [])
            + (cards.contains { lockKey($0) == LockAction.lock.rawValue } ? relock.redraws(after: date) : [])
            + (cards.contains { garageKey($0) == DoorAction.open.rawValue } ? garage.redraws(after: date) : [])
            + (cards.contains { garageKey($0) == DoorAction.close.rawValue } ? close.redraws(after: date) : [])
    }
}

/// The panel's keys that send, as `AlarmBeaconView` draws them.
private func panelKeys(_ card: AlarmSnapshot) -> [AlarmAction] {
    guard !card.requestScope.isEmpty, !card.alarmRevision.isEmpty, !card.setup,
          !beaconNeedsSettings(card.error) else { return [] }     // sign-in errors too
    if card.commandPending { return card.disarmStays == true ? [.disarm] : [] }
    return card.actions
}

/// Whether a "Check again" stands where the alarm's keys are, as `AlarmBeaconView.actionsRow` draws it: alone, or on the key
/// whose command wasn't sent or had no answer.
private func checkAgainStands(_ card: AlarmSnapshot) -> Bool {
    guard !card.requestScope.isEmpty, !card.setup, !card.commandPending, !beaconNeedsSettings(card.error) else { return false }
    if card.actionSlots.isEmpty { return card.stale || card.error != nil || card.tone == .offline }
    guard card.disarmAgain != true, let operation = card.operation, operation.sendUncertain == true || operation.notSent == true else { return false }
    return card.actions.contains { $0.rawValue == operation.action }
}

/// Whether "Settings" or "Sign in" stands in place of the alarm's keys, as `AlarmBeaconView.recoveryKey` draws it.
private func settingsStand(_ card: AlarmSnapshot) -> Bool {
    !card.requestScope.isEmpty && !card.setup && beaconNeedsSettings(card.error)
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
    var holds = holds
    if context.disarmUrgent(in: holds.disarm) { holds.disarm = KeyHold() }     // live at once, also in the middle of a wait
    func cards(_ dates: [Date]) -> [(at: Date, card: AlarmSnapshot)] {
        [(at: now, card: first)] + dates.map { (at: $0, card: alarmCurrentFeedback(first, context: context, now: $0)) }
    }
    let steps = alarmProgressTimeline(context, now: now).redraws
    let held = holds.redraws(of: cards(steps).map(\.card), after: handed)
    return cards(Set(steps + held).sorted()).map { (at: $0.at, card: holds.dimming($0.card, at: max($0.at, handed))) }
}
