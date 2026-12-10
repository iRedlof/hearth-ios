import Foundation
import HearthCore

/// A hold (`CP_HELD`) the readings showed, watched until it ends (live 2026-12-10: ChargePoint
/// replaced a hold with a new offer before its plug-in deadline and the brain said nothing).
///
/// Android (`cpTrackPhase`, `cpPassedUnseen`, `cpMissed`) posts no notification when a hold ends
/// before its deadline while you stay in line, so the brain only logs it. Its one alert for an
/// early end is "Out of the waitlist", which ends the run; the brain's run ends by its own rules
/// (`runOver`), so that end is logged too, in Android's words, and nothing is pushed.
struct WatchedHold: Sendable, Equatable {
    /// The held charger, as ChargePoint names it, when it does.
    let charger: String?
    let deadlineMs: Int64
    /// The brain sent an action while this hold was on (Auto's snooze, the owner's Leave): its
    /// end is the brain's own doing, so nothing is said about it.
    var quiet = false
    /// One reading has shown no waitlist since; one is not proof (Android reads again before it
    /// ends a run), so the next decides.
    var outOnce = false
}

/// How a hold ended before its deadline.
enum HoldEnd: Sendable, Equatable {
    /// ChargePoint offered a charger (named when it says) in its place.
    case offered(String?)
    /// Back in line, in this phase (`WAITING`, `PENDING`, `PASS`).
    case backInLine(String)
    /// Out of the waitlist (two readings agree).
    case outOfLine
}

enum HoldWatch {
    /// The watch after one reading, and how the watched hold ended when it ended before its
    /// deadline (said once: the watch is dropped then). A hold that ends at plug-in (charging),
    /// that ran out at its deadline, or that had no deadline is never reported.
    static func next(_ watched: WatchedHold?, phase: String, charging: Bool, charger: String?,
                     deadlineMs: Int64?, nowMs: Int64) -> (watch: WatchedHold?, ended: HoldEnd?) {
        if charging || phase == "CHARGING" { return (nil, nil) }
        if CP_HELD.contains(phase) {
            guard let deadlineMs, deadlineMs > nowMs else { return (nil, nil) }
            // The same hold keeps what the watch knew; another (held again) starts afresh.
            let quiet = watched?.deadlineMs == deadlineMs && watched?.quiet == true
            return (WatchedHold(charger: charger, deadlineMs: deadlineMs, quiet: quiet), nil)
        }
        guard var hold = watched else { return (nil, nil) }
        // Ran out (Android's "Hold missed" or "Hold ran out"), or the brain ended it: not this report.
        if hold.quiet || (!hold.outOnce && nowMs >= hold.deadlineMs) { return (nil, nil) }
        switch phase {
        case "UNKNOWN":
            return (hold, nil)
        case "NOT_QUEUED":
            if hold.outOnce { return (nil, .outOfLine) }
            hold.outOnce = true
            return (hold, nil)
        case "ACCEPT_PENDING":
            return (nil, .offered(charger))
        default:
            return (nil, .backInLine(phase))
        }
    }

    /// The log line: "Hold at <charger> ended before its deadline; ChargePoint offered <charger>".
    static func message(_ end: HoldEnd, held: String?) -> String {
        let after = switch end {
        case .offered(let charger): "ChargePoint offered \(charger ?? "another charger")"
        case .backInLine(let phase): "you're back in line (\(phase))"
        // Android's "Out of the waitlist" note: "ChargePoint no longer has you in line."
        case .outOfLine: "ChargePoint no longer has you in line"
        }
        return "Hold at \(held ?? "your charger") ended before its deadline; \(after)"
    }
}
