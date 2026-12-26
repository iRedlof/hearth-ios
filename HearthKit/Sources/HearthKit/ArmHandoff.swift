import Foundation

/// When the Arm key's action ends (QA-462). iOS draws a widget again only when its button's action has ended, so an Arm
/// that waited there for the alarm's answer showed nothing until it came. The action now ends once the request has gone
/// out to the network, and the waiting and looking go on in the background; the card then says "Working…".
///
/// Until the request has gone out nothing is different: the action runs, so iOS has no more reason than before to stop
/// Hearth before the send, or to let the Arm go out late. If the moment is never told, the action waits for the end, as before.
/// If iOS gives no time for the background, the action waits for the end as well.
/// Only for an Arm: a Disarm's action still runs to its end.
public enum ArmHandoff {
    /// How long the action still waits after that for a quick home: then the card goes straight to "Armed", as before.
    public static let quick: Duration = .milliseconds(1200)

    /// Runs `arm` in a task of its own. Returns, or throws what it threw, when it ends; or returns `quick` after it
    /// called `sent`, if it still runs: `handedOff` then gets it and says whether iOS lets it go on. If not,
    /// this waits for its end. A cancel before that cancels the Arm, as before.
    public static func run(quick: Duration = quick, _ arm: @escaping @Sendable (_ sent: @escaping @Sendable () -> Void) async throws -> Void,
                           handedOff: (Task<Void, any Error>) async -> Bool) async throws {
        let (signal, tell) = AsyncStream<Bool>.makeStream()   // true: it is over
        let task = Task {
            defer { tell.yield(true); tell.finish() }
            try await arm { Task { try await Task.sleep(for: quick); tell.yield(false) } }
        }
        let over = await withTaskCancellationHandler {
            for await over in signal {
                if over { return true }
                if await handedOff(task) { return false }
            }
            return true   // cancelled: the Arm ends too
        } onCancel: { task.cancel() }
        guard over else { return }
        try await task.value
    }
}
