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
        guard await !isDenied(limit: limit, denied) else { return false }
        await add()
        return true
    }

    /// Whether iOS clearly says that Hearth may show none.
    public static func isDenied(limit: Duration = askLimit, _ denied: @escaping @Sendable () async -> Bool) async -> Bool {
        let answer = Answer()
        await waitAtMost(limit) { if await denied() { answer.no() } }
        return answer.isNo
    }

    /// Puts a notice in place of the one with its id, shown or still to come. `seconds`: when it is due; nil: at once.
    /// `removeShown` takes away one that is showing, `cancel` one still to come. false: it wasn't handed over.
    /// One due at once takes the place of the one showing by itself, so the old one stays until iOS has it: iOS may refuse it, or end
    /// Hearth first (QA-421). One still to come it leaves waiting, whatever Apple says (`UNNotificationRequest.init`; QA-478): the caller
    /// takes that back once iOS has the new one, as only its record knows whether a newer one has the id by then.
    /// One for later leaves a shown one alone, so that goes here.
    public static func replace(after seconds: TimeInterval?, denied: @escaping @Sendable () async -> Bool, limit: Duration = askLimit,
                               removeShown: () -> Void, cancel: () -> Void, add: () async -> Void) async -> Bool {
        if seconds != nil { removeShown() }
        let handed = await handOver(denied: denied, limit: limit, add: add)
        // An older one must not come once notifications are allowed again.
        if !handed {
            cancel()
            removeShown()
        }
        return handed
    }

    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var said = false
        var isNo: Bool { lock.withLock { said } }
        func no() { lock.withLock { said = true } }
    }
}
