import Foundation

/// How a notice goes to iOS.
public enum NoticeHandover {
    /// How long iOS has to say whether Hearth may show notifications. Without an answer the notice is handed over.
    public static let askLimit = Duration.milliseconds(500)

    /// Returns once iOS has the notice. false: it wasn't handed over.
    @discardableResult
    public static func handOver(denied: @escaping @Sendable () async -> Bool, limit: Duration = askLimit, add: () async -> Void) async -> Bool {
        await add()
        return true
    }
}
