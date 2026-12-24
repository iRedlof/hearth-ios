#if DEBUG
import Foundation
import os
import HearthKit

/// The tap matrix's seam for a card whose own read is overdue (DEBUG only; `testOverdueLights`). That time is kept in the
/// extension's memory, so the stub's `/_stub/card-due` leaves the new one in the App Group and it is taken over here, once.
/// Only the time changes: whether the tap then reads is still decided by `WidgetKeptTimelines.drawsKept` alone. Nothing
/// happens unless this install's Home Assistant is the loopback stub.
enum WidgetDueSeam {
    private static let prefix = "tapMatrix.widgetDue."
    private static let log = Logger(subsystem: "com.rohit.hearth", category: "WidgetTimeline")

    /// The value stays when nothing is kept yet (the extension has just started): the test sees that it wasn't taken.
    static func apply(_ widget: String, to kept: WidgetKeptTimelines) {
        guard let defaults = UserDefaults(suiteName: HaConfigStore.appGroup),
              let due = defaults.object(forKey: prefix + widget) as? Double,
              let home = HaConfigStore.load()?.baseUrl, WidgetKeptTimelines.isLoopbackStub(home),
              kept.makeDue(widget, at: Date(timeIntervalSince1970: due)) else { return }
        defaults.removeObject(forKey: prefix + widget)
        log.notice("timeline \(widget, privacy: .public): its next read's time was set by the test")
    }
}
#endif
