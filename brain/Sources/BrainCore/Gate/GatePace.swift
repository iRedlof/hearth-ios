import Foundation

/// The brain-wide pace (spec §4): a token bucket of `burst` tokens refilled at `callsPerSecond`.
/// Each call that goes takes one token. In memory only: a restart starts full.
struct GatePace: Sendable, Equatable {
    /// Rounding slack in tokens, so a timer set for the moment a token is due always finds it.
    static let tolerance = 1e-4

    let rate: Double
    let burst: Double
    private(set) var tokens: Double
    private(set) var refilledAt: Date

    init(policy: GatePolicy, now: Date) {
        rate = policy.callsPerSecond
        burst = Double(policy.burst)
        tokens = burst
        refilledAt = now
    }

    /// Adds the tokens earned since the last refill. A clock that stepped back earns nothing.
    mutating func refill(at now: Date) {
        let elapsed = now.timeIntervalSince(refilledAt)
        if elapsed > 0 { tokens = min(burst, tokens + elapsed * rate) }
        refilledAt = now
    }

    func has(_ needed: Double) -> Bool { tokens + Self.tolerance >= needed }

    mutating func take() { tokens -= 1 }

    /// When the bucket will hold `needed` tokens.
    func readyAt(_ needed: Double) -> Date {
        refilledAt + max(0, needed - tokens - Self.tolerance / 2) / rate
    }
}

/// The calls waiting for their turn, in arrival order. Lanes are served in order (lane 1
/// first), first come first served within a lane.
struct GateQueue<Ticket: Sendable>: Sendable {
    struct Entry: Sendable {
        let id: UInt64
        let lane: GateLane
        let account: AccountId
        let act: GateAct?
        /// A stop acknowledgement poll (its own allowance inside the act).
        let ackPoll: Bool
        /// A user_status read: the one a join's or leave's challenged act may still make (F-87b).
        var settleRead = false
        let ticket: Ticket
    }

    private(set) var entries: [Entry] = []

    var count: Int { entries.count }
    var isEmpty: Bool { entries.isEmpty }

    func contains(_ lane: GateLane) -> Bool { entries.contains { $0.lane == lane } }

    mutating func append(_ entry: Entry) { entries.append(entry) }

    mutating func remove(_ id: UInt64) -> Entry? {
        guard let index = entries.firstIndex(where: { $0.id == id }) else { return nil }
        return entries.remove(at: index)
    }

    /// Removes and returns every entry `refuse` says no to.
    mutating func removeAll(where refuse: (Entry) -> Bool) -> [Entry] {
        let refused = entries.filter(refuse)
        entries = entries.filter { !refuse($0) }
        return refused
    }

    /// The entry served next. `laneTwoTurn`: lane 1 has had its run, so the oldest lane-2 entry
    /// goes before it (`isTurn` is true only when it really passes a lane-1 entry).
    func next(laneTwoTurn: Bool) -> (entry: Entry, isTurn: Bool)? {
        if laneTwoTurn, contains(.offerWindow), let turn = entries.first(where: { $0.lane == .joinLeave }) {
            return (turn, true)
        }
        for lane in GateLane.allCases.sorted() {
            if let entry = entries.first(where: { $0.lane == lane }) { return (entry, false) }
        }
        return nil
    }
}
