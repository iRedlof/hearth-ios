import Foundation

/// Runs `work` and waits for it, but no longer than `limit`: it then goes on by itself. An alert that iOS is slow
/// to take never holds a command up.
public func waitAtMost(_ limit: Duration, _ work: @escaping @Sendable () async -> Void) async {
    let (ended, end) = AsyncStream<Void>.makeStream()
    Task { await work(); end.finish() }
    let timer = Task { try? await Task.sleep(for: limit); end.finish() }
    for await _ in ended {}
    timer.cancel()
}
