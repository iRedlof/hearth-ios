import Foundation

/// How the app tells iOS that it is done with a notification (QA-577).
///
/// iOS updates the app's screen picture in that very call, and ends the app when it comes on another thread. An `async`
/// delegate method leaves the call to code Swift makes, which ran it in the background; Apple's pages don't name a thread.
public enum NotificationAnswer {
    /// Does `work` on the main thread, then calls `answer` once, there too, however `work` ended.
    public static func onMain(_ answer: @escaping @MainActor @Sendable () -> Void, after work: @escaping @MainActor @Sendable () async -> Void = {}) {
        Task { @MainActor in
            await work()
            answer()
        }
    }
}
