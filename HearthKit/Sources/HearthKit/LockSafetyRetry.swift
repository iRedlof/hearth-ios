import Foundation

/// Safety alerts' background retry after the card's own Lock step (ruling F-59, 2026-12-17).
/// Safety alerts is an automation, so it behaves as before the progress steps: a Lock that did
/// not go through is retried in the background (`monitorWithRetry`), and an alert is posted if it
/// still fails. To keep one send at a time, it never runs beside the card's step: it starts only
/// after that step ended in a definite failure (refused, the wrong end, jammed), never after no
/// answer, and never for Unlock (the retry is for the safe direction only). The card's keys keep
/// their own rules: Check again never sends; Try again sends exactly once.
///
/// Returns whether the retry ran.
@discardableResult
public func lockSafetyRetry(action: String, outcome: WidgetHeldOutcome, enabled: Bool,
                            execute: @escaping @Sendable () async throws -> Void,
                            verify: @escaping @Sendable () async throws -> Bool,
                            retryDelay: Duration = .seconds(5),
                            sleep: @escaping @Sendable (Duration) async -> Void = { try? await Task.sleep(for: $0) },
                            onFinalFailure: @escaping @Sendable () async -> Void) async -> Bool {
    guard lockSafetyRetryApplies(action: action, outcome: outcome, enabled: enabled) else { return false }
    await monitorWithRetry(ClosureActionExecutor(run: execute, check: verify), retryDelay: retryDelay,
                           sleep: sleep, onFinalFailure: onFinalFailure)
    return true
}

/// Lock only, Safety alerts on, and a definite failure of the card's step.
public func lockSafetyRetryApplies(action: String, outcome: WidgetHeldOutcome, enabled: Bool) -> Bool {
    enabled && action == LockAction.lock.rawValue && [.refused, .wrongEnd, .jammed].contains(outcome)
}

private struct ClosureActionExecutor: ActionExecutor {
    let run: @Sendable () async throws -> Void
    let check: @Sendable () async throws -> Bool
    func execute() async throws { try await run() }
    func verify() async throws -> Bool { try await check() }
}
