import Foundation

/// Runs one piece of work after the other, in the order they were given. One that doesn't end holds the next up only for
/// `limit`, not for good. The limit counts from when that one began, so those waiting behind it stay in order too.
@MainActor
public final class InOrder {
    private let limit: Duration
    private let sleep: @Sendable (Duration) async -> Void
    private var last: (began: AsyncStream<Void>, task: Task<Void, Never>)?

    /// `sleep` is only for tests, which end the limit themselves.
    public init(limit: Duration = .seconds(10), sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) }) {
        self.limit = limit
        self.sleep = sleep
    }

    @discardableResult
    public func run(_ work: @escaping @Sendable () async -> Void) -> Task<Void, Never> {
        let before = last, limit = self.limit, sleep = self.sleep
        let (began, begin) = AsyncStream.makeStream(of: Void.self)
        let task = Task {
            if let before {
                for await _ in before.began {}
                await Self.wait(for: before.task, atMost: limit, sleep: sleep)
            }
            begin.finish()
            await work()
        }
        last = (began, task)
        return task
    }

    private static func wait(for task: Task<Void, Never>, atMost limit: Duration, sleep: @escaping @Sendable (Duration) async -> Void) async {
        let (ended, end) = AsyncStream.makeStream(of: Void.self)
        Task { await task.value; end.finish() }
        let timer = Task { await sleep(limit); end.finish() }
        for await _ in ended {}
        timer.cancel()
    }
}
