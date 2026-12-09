import Foundation

/// One Live Activity sync at a time in the app (Simulator QA LA-2). On foreground two syncs ran at
/// the same moment: both saw no activity, both started one, and one was then ended as a duplicate.
/// A sync that arrives while another runs waits for it and then runs, never dropped (its read may
/// be newer), and sees what the first one started.
public actor CpLiveSyncGate {
    public static let shared = CpLiveSyncGate()
    /// The last sync queued; each new one starts after it.
    private var tail: Task<Void, Never>?

    public init() {}

    public func run(_ sync: @escaping @Sendable () async -> Void) async {
        // No suspension before `tail` is set, so two callers always queue in order.
        let previous = tail
        let task = Task {
            await previous?.value
            await sync()
        }
        tail = task
        await task.value
    }
}
