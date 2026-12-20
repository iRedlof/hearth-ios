import WidgetKit
import HearthKit

/// Every widget redrawn at once. The ChargePoint widget redraws too, so its next draw is told who
/// asked (`CpPhoneLog.noteReload`, F-96): a reload with no hint would be read as the brain's push.
enum WidgetReloads {
    static func all(_ reason: CpWidgetReloadHint.Reason) {
        CpPhoneLog.noteReload(reason)
        WidgetCenter.shared.reloadAllTimelines()
    }
}
