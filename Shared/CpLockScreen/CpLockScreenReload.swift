import Foundation
import WidgetKit
import HearthKit

/// The ChargePoint Lock Screen widgets live in their own extension (`HearthLockWidgets`, ruling
/// F-74) and draw the App Group's answer without reading ChargePoint while anything else does. So
/// every ChargePoint read here (the Home Screen widget's, the app's, the background refresh's,
/// all through `CpLiveSnapshot.fetchReporting`) reloads them, but only when the answer it left
/// differs from the one they were last told about, which spares their WidgetKit reload budget.
enum CpLockScreenReload {
    private static let key = "cp.lockScreen.lastReloadedAnswer"

    static func afterRead() {
        let stamp = currentStamp()
        let defaults = UserDefaults(suiteName: HaConfigStore.appGroup)
        guard defaults?.string(forKey: key) != stamp else { return }
        defaults?.set(stamp, forKey: key)
        WidgetCenter.shared.reloadTimelines(ofKind: HearthAppGroup.cpLockWidgetKind)
    }

    /// What the Lock Screen draws from: the brain answer's reading, state time and failure, or the
    /// phone's stored reading. A new brain `now` alone is the same answer.
    private static func currentStamp() -> String {
        if CpBrainModeCache.runsChargePoint {
            guard let record = CpBrainViewCache.current() else { return "brain|none" }
            let times: [Date?] = [record.observedAt, record.liveUpdatedAt, record.plugsCheckedAt, record.failedAt]
            return "brain|" + times.map { $0.map { String($0.timeIntervalSince1970) } ?? "-" }.joined(separator: "|")
        }
        do {
            let stored = try CpSessionStore.context()
            return "phone|\(stored.reading?.observedAt.timeIntervalSince1970 ?? 0)|\(stored.failure != nil)"
        } catch {
            return "phone|unreadable"
        }
    }
}
