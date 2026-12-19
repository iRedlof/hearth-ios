import Foundation

/// QA-58: one phone diagnostic (`liveActivity gone`) for each ActivityKit `.ended` / `.dismissed`
/// change of a Hearth card, so a card that vanished can be told apart afterwards: Hearth's own ends
/// already say "end" first, the brain's journal says "Live Activity end"; anything else was iOS or
/// a swipe. `.dismissed` is off the screen (a swipe, or iOS removing it); `.ended` is ended but
/// may still show. Never a token or account data.
public struct CpLiveGoneNote: Equatable, Sendable {
    public let name = "gone"
    /// "dismissed" / "ended" as ActivityKit reports it; "atLaunch" for a card found gone after the
    /// app was away (`cpLiveDropGoneWhileAway`).
    public let reason: String
    /// "atLaunch" only: the ActivityKit state it is still listed in ("dismissed" / "ended"), nil
    /// when it is no longer listed.
    public let outcome: String?
    /// The phase it showed (`CpLivePhase`); nil when it is no longer listed.
    public let state: String?
    /// How long since its content's last state (the brain's time, else its reading's), bucketed:
    /// "s<60", "m<10", "m<60", "h<8", "h>=8" (ActivityKit's 8-hour cap), "noUpdate", "future".
    public let code: String

    public init(dismissed: Bool, phase: CpLivePhase, lastUpdateAt: Date?, now: Date) {
        reason = dismissed ? "dismissed" : "ended"
        outcome = nil
        state = phase.rawValue
        code = Self.bucket(lastUpdateAt.map { now.timeIntervalSince($0) })
    }

    /// A card that went while the app was away, as ActivityKit still lists it.
    public init(atLaunch listed: CpLiveListed, now: Date) {
        reason = "atLaunch"
        outcome = [.ended, .dismissed].contains(listed.state) ? listed.state.rawValue : nil
        state = listed.phase.rawValue
        code = Self.bucket(listed.lastUpdateAt.map { now.timeIntervalSince($0) })
    }

    /// A card that went while the app was away and is no longer listed: what this phone last knew
    /// of it (`CpLiveGoneLedger`), or nothing.
    public init(atLaunchFrom tracked: CpLiveGoneLedger.Tracked?, now: Date) {
        reason = "atLaunch"
        outcome = nil
        state = tracked?.phase.rawValue
        code = Self.bucket(tracked?.lastUpdateAt.map { now.timeIntervalSince($0) })
    }

    static func bucket(_ age: TimeInterval?) -> String {
        guard let age else { return "noUpdate" }
        switch age {
        case ..<0: return "future"
        case ..<60: return "s<60"
        case ..<600: return "m<10"
        case ..<3_600: return "m<60"
        case ..<(8 * 3_600): return "h<8"
        default: return "h>=8"
        }
    }
}

/// ActivityKit's `ActivityState`, as HearthKit sees it (ActivityKit is iOS only). `unknown`: a
/// state a later iOS adds; it is ignored (no record, no token drop).
public enum CpLiveObservedState: String, Sendable {
    case active, stale, ended, dismissed, unknown
}

/// One card's ActivityKit state changes, followed to its end (QA-58): each `.ended` / `.dismissed`
/// this card has not had recorded yet (`claim`, shared with `cpLiveGoneSweep`) is recorded
/// (`record(dismissed, tokenHeld)`, `tokenHeld` this registration's own token state), and its token
/// dropped once, at the first. Staying on after `.ended` until `.dismissed` is intended: an ended
/// card may still show, and its removal is the second record.
public func cpLiveFollowGone(_ states: AsyncStream<CpLiveObservedState>,
                             claim: (_ dismissed: Bool) async -> Bool = { _ in true },
                             record: (_ dismissed: Bool, _ tokenHeld: Bool) async -> Void,
                             drop: () async -> Void) async {
    var gone = false
    for await state in states where state == .ended || state == .dismissed {
        if await claim(state == .dismissed) { await record(state == .dismissed, !gone) }
        if !gone {
            gone = true
            await drop()
        }
        // Off the screen: nothing more can happen to it.
        if state == .dismissed { break }
    }
}

// MARK: - Cards gone while the app was away

/// What this phone keeps of its cards between launches (the app's own defaults, never uploaded or
/// logged): the cards it tracked, each with its last phase and update, and which ActivityKit
/// changes were already recorded, so each is recorded once, by the observer or by a sweep, even
/// across launches. Bounded: the newest `trackedLimit` cards and `recordedLimit` changes.
public struct CpLiveGoneLedger: Codable, Equatable, Sendable {
    public struct Tracked: Codable, Equatable, Sendable {
        public let id: String
        public let phase: CpLivePhase
        public let lastUpdateAt: Date?
    }

    public static let trackedLimit = 20
    public static let recordedLimit = 40

    public let tracked: [Tracked]
    public let recorded: [String]

    public init(tracked: [Tracked] = [], recorded: [String] = []) {
        self.tracked = tracked; self.recorded = recorded
    }

    /// One recorded change of one card: its ActivityKit state, or "gone" (no longer listed).
    public static func key(_ id: String, _ state: CpLiveObservedState?) -> String {
        "\(id)|\(state?.rawValue ?? "gone")"
    }

    /// With `card` as last seen showing.
    public func tracking(_ card: CpLiveListed) -> CpLiveGoneLedger {
        let next = tracked.filter { $0.id != card.id } + [Tracked(id: card.id, phase: card.phase, lastUpdateAt: card.lastUpdateAt)]
        return CpLiveGoneLedger(tracked: Array(next.suffix(Self.trackedLimit)), recorded: recorded)
    }

    /// Claims the change `key` for its one record; false when it was recorded already.
    public func claiming(_ key: String) -> (ledger: CpLiveGoneLedger, claimed: Bool) {
        guard !recorded.contains(key) else { return (self, false) }
        return (CpLiveGoneLedger(tracked: tracked, recorded: Array((recorded + [key]).suffix(Self.recordedLimit))), true)
    }

    public func forgetting(_ id: String) -> CpLiveGoneLedger {
        CpLiveGoneLedger(tracked: tracked.filter { $0.id != id }, recorded: recorded)
    }
}

/// A card ActivityKit lists, for `cpLiveGoneSweep`.
public struct CpLiveListed: Equatable, Sendable {
    public let id: String
    public let state: CpLiveObservedState
    public let phase: CpLivePhase
    public let lastUpdateAt: Date?

    public init(id: String, state: CpLiveObservedState, phase: CpLivePhase, lastUpdateAt: Date?) {
        self.id = id; self.state = state; self.phase = phase; self.lastUpdateAt = lastUpdateAt
    }
}

public struct CpLiveGoneSweep: Equatable, Sendable {
    public let ledger: CpLiveGoneLedger
    /// One "atLaunch" note per card that went while the app was away, in id order.
    public let notes: [CpLiveGoneNote]
    /// The registration's tokens to drop.
    public let drops: [String]
    /// The cards showing (active or stale), to observe.
    public let showing: Set<String>
}

/// QA-58 re-review: after every sync, at `begin()` (a cold launch too) and on a resume. Cards
/// showing are kept in the ledger. A card the registration (`registrarTracked`) or the ledger still
/// holds that no longer shows, and that no live observer follows (`observed`: it records its own),
/// went while the app was away: its "atLaunch" note, once (the ledger's claim), from its listed
/// state, else what the ledger last knew; then its token drops and the ledger forgets it. A card in
/// a state a later iOS adds is left alone.
public func cpLiveGoneSweep(_ ledger: CpLiveGoneLedger, registrarTracked: Set<String>, observed: Set<String>,
                            listed: [CpLiveListed], now: Date) -> CpLiveGoneSweep {
    let showingCards = listed.filter { [.active, .stale].contains($0.state) }
    let showing = Set(showingCards.map(\.id))
    let unknown = Set(listed.filter { $0.state == .unknown }.map(\.id))
    var next = showingCards.reduce(ledger) { $0.tracking($1) }
    var notes: [CpLiveGoneNote] = []
    var drops: [String] = []
    let away = registrarTracked.union(ledger.tracked.map(\.id))
        .subtracting(showing).subtracting(observed).subtracting(unknown).sorted()
    for id in away {
        let entry = listed.first { $0.id == id }
        let claim = next.claiming(CpLiveGoneLedger.key(id, entry?.state))
        next = claim.ledger
        if claim.claimed {
            notes.append(entry.map { CpLiveGoneNote(atLaunch: $0, now: now) }
                         ?? CpLiveGoneNote(atLaunchFrom: ledger.tracked.first { $0.id == id }, now: now))
        }
        if registrarTracked.contains(id) { drops.append(id) }
        next = next.forgetting(id)
    }
    return CpLiveGoneSweep(ledger: next, notes: notes, drops: drops, showing: showing)
}
