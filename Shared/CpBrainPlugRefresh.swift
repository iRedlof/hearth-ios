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
        // One ask at a time: a second one (launch and foreground together) waits and sends nothing.
        let asked = await CpBrainPlugAskGate.shared.run { await askNow(trigger, bumpApp: bumpApp) }
        if !asked { logger.debug("checkPlugs not due") }
    }

    /// Coming to the foreground (`CpBrainForeground`, QA F13): in brain mode the plug counts when
    /// due, and every time one brain read (read-only), then Home, the widget and the Live Activity
    /// redrawn from it. One foreground at a time; outside brain mode nothing runs.
    static func foreground() async {
        #if DEBUG
        if CpSessionStore.fixtureActive || CpSessionStore.demoTransportProvider != nil || CpSessionStore.demoAccountsStored {
            return
        }
        #endif
        _ = await CpBrainForeground.gate.run {
            await CpBrainForeground.run(
                brainMode: CpBrainModeCache.runsChargePoint,
                askPlugs: { await CpBrainPlugAskGate.shared.run { await askNow(.foreground, bumpApp: false) } },
                read: { _ = await CpBrainViewCache.read() },
                redraw: {
                    await CpLiveActivityController.syncFromStore()
                    WidgetCenter.shared.reloadTimelines(ofKind: "com.rohit.hearth.chargepoint")
                    await MainActor.run { RefreshSignal.shared.bump() }
                })
        }
    }

    /// Reads the stamp, and when due stamps it and asks (`CpBrainPlugCheck.run`).
    private static func askNow(_ trigger: CpBrainPlugCheck.Trigger, bumpApp: Bool) async -> Bool {
        guard let config = HaConfigStore.context()?.config else { return false }
        let defaults = UserDefaults(suiteName: HaConfigStore.appGroup)
        return await CpBrainPlugCheck.run(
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
    }
}
