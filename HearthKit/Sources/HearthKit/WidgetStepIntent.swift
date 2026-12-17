import Foundation

/// How a widget step's intent runs (progress transparency): write the pending step, hand the
/// step itself (its live read, its one Home Assistant call and its wait) to a task of its own,
/// and return. WidgetKit draws nothing while an intent runs, and the reload after it returns is
/// the one that draws the ring, so no Home Assistant round trip may sit between the tap and the
/// return (a lock's call blocks until the lock has acted: 2 s on the demo, p50 4.6 s at home).
/// As the ChargePoint confirm's hand-off, the process is kept awake by the caller's expiring
/// activity; if iOS ends it first, the step's deadline entry and the next read settle it.
///
/// Returns the begun operation, or nil when `begin` refused (a duplicate tap, a stale card);
/// `step` runs only for a begun one. The return never awaits `step`.
@discardableResult
public func widgetStepPerform<Operation: Sendable>(
    begin: () throws -> Operation?,
    step: @escaping @Sendable (Operation) async -> Void,
    handedOff: (Task<Void, Never>) -> Void = { _ in }
) rethrows -> Operation? {
    guard let operation = try begin() else { return nil }
    let task = Task.detached(priority: .userInitiated) { await step(operation) }
    handedOff(task)
    return operation
}
