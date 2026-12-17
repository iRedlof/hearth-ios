import UIKit

/// The foreground diagnostics upload (`CpPhoneLog.upload(.foreground)`), inside a background task:
/// leaving the app mid-send neither kills the call nor holds the App Group file lock into
/// suspension (0xdead10cc). The task ends when the upload does. If the system calls time first, the
/// upload is cancelled, and the task is ended once the upload has returned (so a ring write in
/// flight releases its App Group lock first), waiting at most `expiryWait`. App only (extensions have
/// no `UIApplication`).
@MainActor
final class CpDiagnosticsForegroundUpload {
    /// How long an expiry waits for a cancelled upload to return before the task is ended anyway.
    static let expiryWait: Duration = .seconds(1)

    private var id: UIBackgroundTaskIdentifier = .invalid
    private var upload: Task<Void, Never>?

    static func start() {
        let run = CpDiagnosticsForegroundUpload()
        run.id = UIApplication.shared.beginBackgroundTask(withName: "Hearth diagnostics upload") {
            run.expire()
        }
        run.upload = Task.detached(priority: .utility) {
            await CpPhoneLog.upload(.foreground)
            await run.end()
        }
    }

    /// Cancels the upload, then ends the task once it has returned (its file locks are held only
    /// inside synchronous writes, which finish), or after `expiryWait`, whichever is first.
    private func expire() {
        guard let upload else { return end() }
        upload.cancel()
        Task { @MainActor in
            await withTaskGroup(of: Void.self) { group in
                group.addTask { await upload.value }
                group.addTask { try? await Task.sleep(for: Self.expiryWait) }
                await group.next()
                group.cancelAll()
            }
            self.end()
        }
    }

    /// Ends the task once (the upload's end and the expiry may both call it).
    private func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
