import Foundation

/// The public station map (map host, no cookie) as DataDome sees it: one source, whatever the
/// brain asks it for. A value: every change returns a new one.
///
/// - A block (DataDome, or a 429) holds back EVERY public-map call (any site, the location search
///   too) for `ReadPolicy.mapBackoff(refusals: blocks)`: 10, 20, 40, then 60 min. Only a good
///   reply resets the ladder; a timeout or another failure leaves it as it is.
/// - The owner's calls (`checkPlugs` and the location search) share `PublicMapPolicy.hourlyCalls`
///   per rolling hour, however often a client asks. A run's paced plug reads are not counted.
struct PublicMapGuard: Sendable, Equatable {
    enum Reply: Sendable { case good, blocked, failed }

    private(set) var blocks = 0
    private(set) var blockedAt: Date?
    /// When the owner's calls in the last hour were made.
    private(set) var spent: [Date] = []

    /// Whether a block's back-off holds at `now` (a clock stepped back before the block holds too).
    func backingOff(at now: Date) -> Bool {
        guard blocks > 0, let blockedAt else { return false }
        return now < blockedAt || now.timeIntervalSince(blockedAt) < ReadPolicy.mapBackoff(refusals: blocks)
    }

    /// Whether the owner's calls have used the hour's budget at `now`.
    func budgetSpent(at now: Date) -> Bool {
        spent.filter { $0 > now - PublicMapPolicy.window }.count >= PublicMapPolicy.hourlyCalls
    }

    /// One of the owner's calls made at `now`.
    func spending(at now: Date) -> PublicMapGuard {
        var next = self
        next.spent = spent.filter { $0 > now - PublicMapPolicy.window } + [now]
        return next
    }

    /// After a public-map reply at `now`.
    func after(_ reply: Reply, at now: Date) -> PublicMapGuard {
        var next = self
        switch reply {
        case .good: next.blocks = 0; next.blockedAt = nil
        case .blocked: next.blocks = blocks + 1; next.blockedAt = now
        case .failed: break
        }
        return next
    }
}
