import Foundation

/// The phone's own ChargePoint command leaves within 15 s of its tap, or never (F-61). Asked at the
/// dispatch boundary (`CpStateStore.authorizeAndStart`), so a process iOS froze after the tap can't
/// wake and send it late. Age is the greater of the wall and the continuous clock (which counts
/// through sleep), so a clock set back never extends it.
public struct CpSendDeadline: Sendable {
    public static let seconds: TimeInterval = 15
    /// The tap a confirm step answered, for the command it sends in the same task.
    @TaskLocal public static var tapped: CpSendDeadline?

    public let tap: Date
    private let started: ContinuousClock.Instant

    /// Made at the tap.
    public init(tap: Date = .now) { self.tap = tap; started = ContinuousClock().now }

    public func inTime(now: Date) -> Bool {
        now.timeIntervalSince(tap) <= Self.seconds
            && started.duration(to: ContinuousClock().now) <= .seconds(Self.seconds)
    }
}

/// Stopped at the dispatch boundary by its deadline: nothing left the phone.
struct CpSendTooLate: Error {}

/// "<Action> wasn't sent" (F-64): only for a command that can't have left the phone. By the
/// action's own name, never its key's.
public func cpNotSentLine(_ action: String?) -> String {
    let name: String? = switch action {
    case "join": "Join"
    case "leave": "Leave"
    case "accept": "Accept"
    case "snooze": "Snooze"
    case "unsnooze", "rejoin": "Rejoin"
    case "stop": "Stop"
    case "still": "Keep charging"
    case "done": "Done charging"
    case "resume", "auto", "autoOff": "Auto"
    default: nil
    }
    return name.map { "\($0) wasn't sent" } ?? "Not sent"
}

/// `cpNotSentLine` over the pre-join card's two lines ("Join" / "wasn't sent").
func cpNotSentCaption(_ action: String?) -> String {
    cpNotSentLine(action).replacingOccurrences(of: " wasn't", with: "\nwasn't")
}
