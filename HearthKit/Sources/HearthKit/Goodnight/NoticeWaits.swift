import Foundation

/// The time a whole Goodnight waits for iOS to take its notices (QA-407): 2 s in all, however many there are, so that the
/// Arm never leaves late for them. Used up, each further notice still goes to iOS, and nothing waits for it.
public final class NoticeWaits: @unchecked Sendable {
    private let lock = NSLock()
    private var remaining: Duration, all: Duration

    public init(_ all: Duration = .seconds(2)) { remaining = all; self.all = all }

    var left: Duration { lock.withLock { remaining } }
    /// Nothing waits any more.
    var isUsedUp: Bool { left <= .zero }

    /// Runs `work` and waits for it for as long as is left.
    func wait(_ work: @escaping @Sendable () async -> Void) async {
        let most = all
        guard most > .zero else { Task { await work() }; return }
        let began = ContinuousClock.now
        await waitAtMost(most, work)
        lock.withLock { remaining -= began.duration(to: .now) }
    }
}
