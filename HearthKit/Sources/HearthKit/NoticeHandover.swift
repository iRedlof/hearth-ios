import Foundation

/// How a notice goes to iOS: not at all while iOS clearly says that Hearth may show none, so no command waits for one that
/// nobody would see (QA-398). It is asked each time, as the answer can change in Settings, and only a clear no counts. The
/// caller's own check stays either way.
public enum NoticeHandover {
    /// How long iOS has to say whether Hearth may show notifications. Without an answer the notice is handed over.
    public static let askLimit = Duration.milliseconds(500)

    /// Returns once iOS has the notice, or has said no. false: it wasn't handed over.
    @discardableResult
    public static func handOver(denied: @escaping @Sendable () async -> Bool, limit: Duration = askLimit, add: () async -> Void) async -> Bool {
        let answer = Answer()
        await waitAtMost(limit) { if await denied() { answer.no() } }
        guard !answer.isNo else { return false }
        await add()
        return true
    }

    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var said = false
        var isNo: Bool { lock.withLock { said } }
        func no() { lock.withLock { said = true } }
    }
}
