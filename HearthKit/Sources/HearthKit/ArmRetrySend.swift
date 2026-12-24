import Foundation

/// The Arm retry's one send. A person's newer command to the panel wins, counted from their tap (F-61b): it is
/// looked for in the same locked step that keeps this Arm for their Disarm (`HearthArm`), right before the
/// request leaves. When that can't be told, nothing is sent. `call` asks `allowed` at that moment.
/// After any 401 the Arm may still land, so it is kept as unknown.
/// - Parameter inTime: its dispatch window (N5); asked last, as the checks before it read files.
public func sendArmRetry(_ operation: AlarmOperation, target: String, store: HaStateStore,
                         now: @escaping @Sendable () -> Date = { Date() },
                         maySend: @escaping @Sendable () -> Bool, inTime: @escaping @Sendable () -> Bool,
                         failed: @escaping @Sendable (any Error) -> Void,
                         call: (_ allowed: @escaping @Sendable () -> Bool) async throws -> Void) async throws {
    let arm = UUID().uuidString, left = SendLeft()
    // The failed Arm's own tap is kept as well, at exactly its start.
    let since = operation.startedAt.addingTimeInterval(0.001)
    func ended(_ ending: HearthArm.Ending?) {
        // Not written, it counts as on its way until its time is up.
        do { try store.endHearthArm(arm, ending) } catch { failed(error) }
    }
    do {
        try await call {
            do {
                guard maySend(), inTime(),
                      try store.claimHearthArm(arm, entityID: operation.entityID, target: target, since: since, now: now()),
                      let before = try store.armCheckLeaves(operationID: operation.id) else { return false }
                guard inTime() else { try store.armCheckStays(as: before); return false }
            } catch { failed(error); return false }
            left.value = true
            return true
        }
        ended(.accepted)
    } catch {
        if !left.value { ended(nil) } else if case .refused = widgetSendFailure(error), !haAnswered401(error) { ended(.refused) } else { ended(.unknown) }
        throw error
    }
}

private final class SendLeft: @unchecked Sendable {
    private let lock = NSLock()
    private var left = false
    var value: Bool {
        get { lock.withLock { left } }
        set { lock.withLock { left = newValue } }
    }
}
