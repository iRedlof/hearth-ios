import Foundation

/// One password sign-in counted toward the brain-wide caps. Like the sign-in machine's
/// `CapStamp`, it keeps the raw clock reading and a clamped one (the lowest reading seen since),
/// and counts while either is inside the window, so a clock step can never let more through.
struct GateSignInStamp: Codable, Sendable, Equatable {
    /// The account that signed in; nil for the legacy single-account history.
    let account: AccountId?
    let raw: Date
    let clamped: Date

    func clamped(to at: Date) -> GateSignInStamp {
        GateSignInStamp(account: account, raw: raw, clamped: min(clamped, at))
    }

    /// Whether it counts at `at`: while either stamp is in (at − window, at].
    func counts(at: Date, window: TimeInterval) -> Bool {
        Self.isIn(raw, at: at, window: window) || Self.isIn(clamped, at: at, window: window)
    }

    /// The first moment from which it no longer counts in `window` (assuming the clock now runs on).
    func leavesAt(window: TimeInterval) -> Date { max(raw, clamped) + window }

    private static func isIn(_ stamp: Date, at: Date, window: TimeInterval) -> Bool {
        stamp > at - window && stamp <= at
    }
}

/// The brain-wide sign-in history (gate.json): the hourly cap, the sandbox's daily cap and the
/// spacing between sign-ins.
struct GateSignIns: Codable, Sendable, Equatable {
    private(set) var stamps: [GateSignInStamp] = []

    init(stamps: [GateSignInStamp] = []) { self.stamps = stamps }

    /// Clamps every stamp to `at` and forgets the ones that can no longer count in `keep`.
    mutating func normalize(at: Date, keep: TimeInterval) {
        stamps = stamps.map { $0.clamped(to: at) }.filter { $0.counts(at: at, window: keep) || $0.raw > at }
    }

    func count(at: Date, window: TimeInterval) -> Int {
        stamps.filter { $0.counts(at: at, window: window) }.count
    }

    /// When a sign-in may start under a cap of `cap` per `window`; nil when one may start now.
    func freeAt(at: Date, window: TimeInterval, cap: Int) -> Date? {
        let counting = stamps.filter { $0.counts(at: at, window: window) }
        guard counting.count >= cap else { return nil }
        let leaving = counting.map { $0.leavesAt(window: window) }.sorted()
        return leaving[counting.count - cap]
    }

    /// When the next sign-in may start after the latest one, `spacing` apart; nil with no history.
    func spacedUntil(spacing: TimeInterval) -> Date? {
        stamps.map(\.clamped).max().map { $0 + spacing }
    }

    /// Both histories, each stamp once.
    static func union(_ a: GateSignIns, _ b: GateSignIns) -> GateSignIns {
        GateSignIns(stamps: b.stamps.reduce(a.stamps) { kept, stamp in kept.contains(stamp) ? kept : kept + [stamp] })
    }

    mutating func add(_ account: AccountId?, at: Date, now: Date) {
        stamps.append(GateSignInStamp(account: account, raw: at, clamped: min(at, now)))
    }

    /// Moves `account`'s stamp made at `from` (an admission) to `to` (the recorded start).
    /// Returns false when no such stamp is kept.
    mutating func move(_ account: AccountId, from: Date, to: Date, now: Date) -> Bool {
        guard let index = stamps.lastIndex(where: { $0.account == account && $0.raw == from }) else { return false }
        stamps.remove(at: index)
        add(account, at: to, now: now)
        return true
    }
}
