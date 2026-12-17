import UIKit

/// The foreground diagnostics upload (`CpPhoneLog.upload(.foreground)`), inside a background task:
/// leaving the app mid-send neither kills the call nor holds the App Group file lock into
/// suspension (0xdead10cc). The task ends when the upload does; if the system calls time first, the
/// upload is cancelled and the task ended. App only (extensions have no `UIApplication`).
@MainActor
final class CpDiagnosticsForegroundUpload {
    private var id: UIBackgroundTaskIdentifier = .invalid
    private var upload: Task<Void, Never>?

    static func start() {
        let run = CpDiagnosticsForegroundUpload()
        run.id = UIApplication.shared.beginBackgroundTask(withName: "Hearth diagnostics upload") {
            run.upload?.cancel()
            run.end()
        }
        run.upload = Task.detached(priority: .utility) {
            await CpPhoneLog.upload(.foreground)
            await run.end()
        }
    }

    /// Ends the task once (the upload's end and the expiry may both call it).
    private func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
