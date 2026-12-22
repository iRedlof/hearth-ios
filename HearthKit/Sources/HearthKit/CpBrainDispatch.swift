import Foundation

/// One brain command's send deadline (F-61: never later than 15 s after the tap), checked at the
/// request's dispatch boundary, so a process iOS froze after the tap can't wake and send it late.
public final class CpBrainDispatch: @unchecked Sendable {
    /// The command being sent (`CpBrainCommandRun.run`), for the calls it makes.
    @TaskLocal static var current: CpBrainDispatch?
    /// A confirm step's tap, whose own read of the brain comes before its send.
    @TaskLocal public static var tapped: CpBrainDispatch?

    private let clock: WidgetDispatchClock
    private let lock = NSLock()
    private var allowed = false
    private var refused = false

    /// Try again after no answer: the same request once more, so an earlier send may have gone through.
    let resend: Bool

    public init(clock: WidgetDispatchClock = WidgetDispatchClock(), resend: Bool = false) {
        self.clock = clock; self.resend = resend
    }

    /// Asked right before each request is handed to the network.
    func mayLeave() -> Bool {
        let inTime = clock.inTime(id: "brain")
        lock.withLock { if inTime { allowed = true } else { refused = true } }
        return inTime
    }

    /// Whether it could still leave, asked before a read that comes first (Leave's, QA-183).
    var inTime: Bool { clock.inTime(id: "brain") }

    /// The deadline stopped it before any request left: known not sent.
    var neverLeft: Bool { lock.withLock { refused && !allowed } }

    /// The running command's check, for `HaClient`'s dispatch boundary.
    static func boundary() -> (@Sendable () -> Bool)? {
        guard let dispatch = current else { return nil }
        return { dispatch.mayLeave() }
    }
}
