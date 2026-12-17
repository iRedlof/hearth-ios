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

