import Foundation

/// A stubbed reply the test holds back (`StubChargePoint.hold`). The request is recorded as sent
/// when it arrives, then waits here without blocking a thread until the test calls `release()`.
///
/// It replaces `DispatchSemaphore` waits inside stub hooks (QA-46): those pinned a thread of
/// Swift's cooperative pool, which on a small CI runner, with the whole suite in parallel, starved
/// unrelated tests. And because a hold only ends when the test says so, tests assert the order of
/// events (`isReleased` when a reply came back) instead of timing them against a wall clock.
final class ReplyHold: @unchecked Sendable {
    /// When false, a cancelled request stays held (counted in `cancelledCount`) until released,
    /// like a call that cannot be interrupted: a test can then see who was cancelled, and when.
    let honoursCancellation: Bool

    private let lock = NSLock()
    private var released = false
    private var cancellations = 0
    private var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    /// The release bound tests use (`releaseAfter`): far above anything a loaded runner needs
    /// (tests there took ~80-190 s in all, mostly waiting for a thread), since reaching it fails
    /// the test. It only bounds how long a regression takes to fail.
    static let hangBound: Duration = .seconds(300)

    init(honoursCancellation: Bool = true) {
        self.honoursCancellation = honoursCancellation
    }

    var isReleased: Bool { lock.withLock { released } }
    /// Requests waiting in the hold now.
    var waitingCount: Int { lock.withLock { waiters.count } }
    /// Requests whose task was cancelled while they waited in the hold.
    var cancelledCount: Int { lock.withLock { cancellations } }

    /// Lets every held request (and every later one) through.
    func release() {
        let ready = lock.withLock { () -> [CheckedContinuation<Void, Never>] in
            released = true
            defer { waiters = [:] }
            return Array(waiters.values)
        }
        ready.forEach { $0.resume() }
    }

    /// Releases the hold after `limit` of real time, unless the test released it first: a bound
    /// so a regression (something waiting for the held reply) fails the test rather than hanging
    /// it. Never part of an assertion: tests check `isReleased`, not the time.
    func releaseAfter(_ limit: Duration) -> Task<Void, Never> {
        Task { [self] in
            try? await Task.sleep(for: limit)
            release()
        }
    }

    /// Returns once released, or (when `honoursCancellation`) once the calling task is cancelled.
    func wait() async {
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (waiter: CheckedContinuation<Void, Never>) in
                let now = lock.withLock { () -> Bool in
                    if released || (honoursCancellation && Task.isCancelled) { return true }
                    waiters[id] = waiter
                    return false
                }
                if now { waiter.resume() }
            }
        } onCancel: {
            let waiter = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                cancellations += 1
                // Not honoured: the request stays held until `release()` resumes it.
                return honoursCancellation ? waiters.removeValue(forKey: id) : nil
            }
            waiter?.resume()
        }
    }
}
