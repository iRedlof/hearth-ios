import os

/// The last read the widget extension synced the Live Activity with, in its process only (nothing
/// is stored). A reload storm reads the same ChargePoint state many times; a repeat needs no
/// second ActivityKit read (`CpLiveActivityController`'s extension path).
public final class CpLiveReadMemo<Read: Equatable & Sendable>: Sendable {
    private let last = OSAllocatedUnfairLock<Read?>(initialState: nil)

    public init() {}

    /// True when `read` is the one last remembered.
    public func isLast(_ read: Read) -> Bool { last.withLock { $0 == read } }

    /// Keeps `read` as the last.
    public func remember(_ read: Read) { last.withLock { $0 = read } }
}
