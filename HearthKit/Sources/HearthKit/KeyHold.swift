import Foundation

/// A key that must not take a tap meant for the key it replaced: once it stands where the old key was, it takes no tap
/// for `holds`, and for at least `holdsAfterTap` after a tap that was held.
public struct KeyHold: Codable, Sendable, Equatable {
    static let holds: TimeInterval = 180, holdsAfterTap: TimeInterval = 30
    /// The same for Open and Unlock.
    static let doorHolds: TimeInterval = 60
    /// Before Try again of this phone's own Unlock or Open, a planned old key counts once it has stood so long: such a step
    /// ends right at its deadline, for which Check again is planned.
    static let plannedCountsBeforeRetry: TimeInterval = 5
    /// While it holds the card is drawn again so long after it began: entries of the one timeline, no read and no reload.
    static let redraws: [TimeInterval] = [2, 10, 30, 60, 120]

    /// The old key was the last one here that sent something, also with a card without keys in between.
    private(set) var oldStood = false
    private(set) var from: Date?
    private(set) var until: Date?

    /// Before it began (the clock was set back) it never blocks.
    public func holds(at date: Date) -> Bool {
        guard let from, let until else { return false }
        return from <= date && date < until
    }

    /// A card with the `old` or the `new` key is handed over at `now`, to be drawn at `date`. It holds from `now` on, as
    /// another timeline can bring the new key sooner.
    func showing(old: Bool, new: Bool, at date: Date, now: Date) -> KeyHold {
        var next = self
        if old { next.oldStood = true } else if new, oldStood {
            next = KeyHold(oldStood: false, from: now, until: max(date, now).addingTimeInterval(Self.holds))
        }
        return next
    }

    /// After a tap at `date` that was held.
    func tapped(at date: Date) -> KeyHold {
        var next = self
        next.until = until.map { max($0, date.addingTimeInterval(Self.holdsAfterTap)) }
        return next
    }

    /// When a card handed over at `date` is drawn again: while it holds, and once more when it ends.
    func redraws(after date: Date) -> [Date] {
        guard holds(at: date), let from, let until else { return [] }
        return Self.redraws.map(from.addingTimeInterval).filter { $0 > date && $0 < until } + [until]
    }
}

/// The panel's keys that send, as `AlarmBeaconView` draws them.
private func panelKeys(_ card: AlarmSnapshot) -> [AlarmAction] {
    guard !card.requestScope.isEmpty, !card.alarmRevision.isEmpty, !card.setup, !card.commandPending,
          !beaconNeedsSettings(card.error) else { return [] }     // sign-in errors too
    return card.actions
}

extension KeyHold {
    /// Arm in Disarm's place, after these cards of one timeline.
    func drawing(_ cards: [(at: Date, card: AlarmSnapshot)], now: Date) -> KeyHold {
        cards.reduce(self) { hold, next in
            let keys = panelKeys(next.card)
            return hold.showing(old: keys.contains(.disarm), new: keys.contains(where: \.isArm), at: next.at, now: now)
        }
    }
}

/// The Alarm widget's cards from `now` on, all from one read: the steps' own redraws, and Arm dimmed for as long as `hold`
/// says. `handedOver`: when iOS gets them, if the read took long.
public func alarmWidgetCards(_ first: AlarmSnapshot, _ context: HaStoreSnapshot, hold: KeyHold? = nil, now: Date,
                             handedOver: Date? = nil) -> [(at: Date, card: AlarmSnapshot)] {
    let handed = max(handedOver ?? now, now)
    func cards(_ dates: [Date]) -> [(at: Date, card: AlarmSnapshot)] {
        [(at: now, card: first)] + dates.map { (at: $0, card: alarmCurrentFeedback(first, context: context, now: $0)) }
    }
    let steps = alarmProgressTimeline(context, now: now).redraws, plain = cards(steps)
    guard let hold, plain.contains(where: { panelKeys($0.card).contains(where: \.isArm) }) else { return plain }
    return cards(Set(steps + hold.redraws(after: handed)).sorted()).map { entry in
        guard hold.holds(at: max(entry.at, handed)), panelKeys(entry.card).contains(where: \.isArm) else { return entry }
        var card = entry.card
        card.armDimmed = true
        return (at: entry.at, card: card)
    }
}
