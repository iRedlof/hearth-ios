import WidgetKit
import HearthKit

/// Where Hearth asks for a redraw: the change is stamped first (`WidgetChange`), so the reload reads
/// what changed and never shares a read that began before it. (The ChargePoint widget has its own
/// provider and reloads.)
enum WidgetReloads {
    /// Every widget redrawn at once. The ChargePoint widget redraws too, so its next draw is told who
    /// asked (`CpPhoneLog.noteReload`, F-96): a reload with no hint would be read as the brain's push.
    static func all(_ reason: CpWidgetReloadHint.Reason) {
        CpPhoneLog.noteReload(reason)
        WidgetChange.stamp(kind: nil)
        WidgetChangeRun.reloaded(nil)
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// What `kind` draws has been stored: every size of it redraws.
    static func changed(kind: String) {
        WidgetChange.stamp(kind: kind)
        WidgetChangeRun.reloaded(kind)
        WidgetCenter.shared.reloadTimelines(ofKind: kind)
    }
}
