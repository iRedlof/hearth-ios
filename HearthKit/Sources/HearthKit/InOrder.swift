import Foundation

/// Runs one piece of work after the other, in the order they were given. One that doesn't end holds the next up only for
/// `limit`, not for good.
@MainActor
public final class InOrder {
    private let limit: Duration
    private var last: Task<Void, Never>?

    public init(limit: Duration = .seconds(10)) { self.limit = limit }

    @discardableResult
    public func run(_ work: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        let before = last, limit = self.limit
        let task = Task {
            if let before { await Self.wait(for: before, atMost: limit) }
            await work()
        }
        last = task
        return task
    }

    private static func wait(for task: Task<Void, Never>, atMost limit: Duration) async {
        let (ended, end) = AsyncStream.makeStream(of: Void.self)
        Task { await task.value; end.finish() }
        let timer = Task { try? await Task.sleep(for: limit); end.finish() }
        for await _ in ended {}
        timer.cancel()
    }
}
