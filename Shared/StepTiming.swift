import Foundation
import os
import HearthKit

/// Timing marks for a widget step's tap → ring path (intent start, pending written, intent
/// return, the Home Assistant call, the widget's timeline), as epoch seconds with the step's
/// short id: `log stream --predicate 'subsystem == "com.rohit.hearth" AND category == "StepTiming"'`.
/// No names, hosts or tokens.
enum StepTiming {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "StepTiming")

    static func mark(_ event: String, _ id: String = "") {
        let now = Date().timeIntervalSince1970
        logger.notice("STEP \(event, privacy: .public) \(String(id.prefix(8)), privacy: .public) \(now, format: .fixed(precision: 3), privacy: .public)")
    }
}

/// A step's dispatch clock (roadmap "Dispatch deadline", F-61): monotonic from the intent's start,
/// since the tap and the send run in one process. The store's claim checks it before connecting;
/// `inTime` checks it again at the request's dispatch boundary (`isAuthorized`, right before the
/// body is written). Every expiry is logged with its type, age and whether the preflight was slow.
final class StepDispatchClock: @unchecked Sendable {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "StepDispatch")
    let tap: Date
    private let tapUptime: TimeInterval
    private let lock = NSLock()
    private var preflightEnded: Date?

    init(tap: Date = .now) { self.tap = tap; tapUptime = ProcessInfo.processInfo.systemUptime }

    var monotonicAge: TimeInterval { ProcessInfo.processInfo.systemUptime - tapUptime }

    /// The claim's verdict, with the preflight's end kept for the second check; logged when late.
    func claimed(_ claim: WidgetDispatchClaim, preflight: Date, id: String) -> WidgetDispatchClaim {
        lock.withLock { preflightEnded = preflight }
        if case .late(let expiry) = claim { log(expiry, id: id, preflight: preflight) }
        return claim
    }

    /// Still within the deadline at the dispatch boundary; a late one is logged and not sent.
    func inTime(id: String) -> Bool {
        let preflight = lock.withLock { preflightEnded }
        guard let expiry = widgetDispatchExpiry(tap: tap, preflightEnded: preflight, now: .now, monotonicAge: monotonicAge)
        else { return true }
        log(expiry, id: id, preflight: preflight)
        return false
    }

    private func log(_ expiry: WidgetDispatchExpiry?, id: String, preflight: Date?) {
        let slow = preflight.map { $0.timeIntervalSince(tap) > widgetDispatchAfterPreflight } ?? false
        Self.logger.notice("dispatch expired \(expiry?.rawValue ?? "jammedWindow", privacy: .public) \(String(id.prefix(8)), privacy: .public) age=\(self.monotonicAge, format: .fixed(precision: 2), privacy: .public)s slowPreflight=\(slow, privacy: .public)")
        StepTiming.mark("dispatch.expired", id)
    }
}
