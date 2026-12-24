import Foundation

/// The time a whole Goodnight waits for iOS to take its notices (QA-407): 2 s in all, however many there are, so that the
/// Arm never leaves late for them. Used up, each further notice still goes to iOS, and nothing waits for it.
public final class NoticeWaits: @unchecked Sendable {
    private let lock = NSLock()
    private var left: Duration

    public init(_ all: Duration = .seconds(2)) { left = all }

    /// Runs `work` and waits for it for as long as is left.
    func wait(_ work: @escaping @Sendable () async -> Void) async {
        let most = lock.withLock { left }
        guard most > .zero else { Task { await work() }; return }
        let began = ContinuousClock.now
        await waitAtMost(most, work)
        lock.withLock { left -= began.duration(to: .now) }
    }
}
