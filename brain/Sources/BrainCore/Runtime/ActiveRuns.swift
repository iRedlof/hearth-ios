import Foundation

/// Which accounts of this brain have a run now, shared by their runtimes (one per process). A stale
/// session's sign-in never goes while another account has one (QA-181): a DataDome block it met would
/// hold that account's sign-ins too. A paused account's run counts.
public final class ActiveRuns: @unchecked Sendable {
    private let lock = NSLock()
    private var accounts: Set<AccountId> = []

    public init() {}

    func set(_ id: AccountId, running: Bool) {
        lock.withLock { () -> Void in
            if running { accounts.insert(id) } else { accounts.remove(id) }
        }
    }

    /// Whether an account other than `id` has a run.
    func another(than id: AccountId) -> Bool {
        lock.withLock { accounts.contains { $0 != id } }
    }
}
