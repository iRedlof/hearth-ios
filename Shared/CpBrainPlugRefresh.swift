import Foundation
import WidgetKit
import os
import HearthKit

/// The app side of `CpBrainPlugCheck`: in brain mode a refresh the owner asks for (Check now,
/// opening the app, pull to refresh) asks Hearth Brain for the plug counts when they are missing
/// or older than 2 minutes, waits at most 5 seconds, reads the snapshot again and reloads the
/// widget. The widget's timeline never calls this, and nothing polls.
enum CpBrainPlugRefresh {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpBrainPlugs")
    private static let askedKey = "cp.brain.plugsAskedAt"

    /// `bumpApp`: also tell the app's Home to read again (not when its own refresh follows).
    static func ask(_ trigger: CpBrainPlugCheck.Trigger, bumpApp: Bool) async {
        #if DEBUG
        if CpSessionStore.fixtureActive || CpSessionStore.demoTransportProvider != nil || CpSessionStore.demoAccountsStored {
            return
        }
        #endif
        guard let config = HaConfigStore.context()?.config else { return }
        let defaults = UserDefaults(suiteName: HaConfigStore.appGroup)
        let asked = await CpBrainPlugCheck.run(
            trigger: trigger, brainMode: CpBrainModeCache.runsChargePoint,
            plugsCheckedAt: CpBrainViewCache.current()?.plugsCheckedAt,
            lastAsked: defaults?.object(forKey: askedKey) as? Date, now: Date(),
            recordAsked: { defaults?.set($0, forKey: askedKey) },
            send: {
                let result = await CpBrainPlugCheck.send(calls: CpBrainCommandCalls(HaClient(config), deviceId: CpPushIdentity.installId))
                logger.notice("checkPlugs: \(result == .done ? "done" : "not done", privacy: .public)")
                return result
            },
            reread: { _ = await CpBrainViewCache.read() },
            reload: {
                WidgetCenter.shared.reloadTimelines(ofKind: "com.rohit.hearth.chargepoint")
                if bumpApp { Task { @MainActor in RefreshSignal.shared.bump() } }
            })
        if !asked { logger.debug("checkPlugs not due") }
    }
}
