import Foundation
import WidgetKit
import os
import HearthKit

/// The app side of `CpBrainPlugCheck`: in brain mode a refresh the owner asks for (Check now, the
/// widget's refresh key, opening the app, pull to refresh) asks Hearth Brain for the plug counts
/// when they are missing or older than 2 minutes, waits at most 5 seconds, reads the snapshot
/// again and reloads the widget. The widget's timeline never calls this, and nothing polls.
enum CpBrainPlugRefresh {
    private static let logger = Logger(subsystem: "com.rohit.hearth", category: "CpBrainPlugs")
    /// The last ask and its Home Assistant setup (`CpBrainPlugAskStamp`); the old setup-less
    /// `cp.brain.plugsAskedAt` is dropped on the first ask.
    private static let askedKey = "cp.brain.plugsAsked"
    private static let legacyAskedKey = "cp.brain.plugsAskedAt"
    private static let widgetKind = "com.rohit.hearth.chargepoint"

    /// `bumpApp`: also tell the app's Home to read again (not when its own refresh follows).
    /// `via`: where the ask came from, for the brain's request row.
    static func ask(_ trigger: CpBrainPlugCheck.Trigger, bumpApp: Bool, via: HaBrainCommandVia) async {
        #if DEBUG
        if CpSessionStore.fixtureActive || CpSessionStore.demoTransportProvider != nil || CpSessionStore.demoAccountsStored {
            return
        }
        #endif
        // One ask at a time: a second one (launch and foreground together) waits and sends nothing.
        let asked = await CpBrainPlugAskGate.shared.run { await askNow(trigger, bumpApp: bumpApp, via: via) }
        if !asked { logger.debug("checkPlugs not due") }
    }

    /// The ChargePoint widget's refresh key (`CpWidgetRefreshKey`): in brain mode Check now's
    /// brain path (the plug counts when due, then one brain read), then the widget reloaded.
    /// Outside brain mode only the reload, whose timeline fetch reads ChargePoint as before.
    static func widgetRefreshKey() async {
        #if DEBUG
        if CpSessionStore.fixtureActive || CpSessionStore.demoTransportProvider != nil || CpSessionStore.demoAccountsStored {
            CpPhoneLog.noteReload(.intent)
            WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
            return
        }
        #endif
        await CpWidgetRefreshKey.run(
            brainMode: CpBrainModeCache.runsChargePoint,
            askPlugs: { await CpBrainPlugAskGate.shared.run { await askNow(.checkNow, bumpApp: false, via: .widget) } },
            read: { _ = await CpBrainViewCache.read() },
            // Runs in the app's process (`CpWidgetRefreshIntent` is a LiveActivityIntent): the
            // widget extension cannot update the app's activity.
            syncLiveActivity: { await CpLiveActivityController.syncFromStore() },
            reload: {
                CpPhoneLog.noteReload(.intent)
                WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
            })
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
                askPlugs: { await CpBrainPlugAskGate.shared.run { await askNow(.foreground, bumpApp: false, via: .card) } },
                read: { _ = await CpBrainViewCache.read() },
                redraw: redrawAfterRead)
        }
    }

    /// A tap on a ChargePoint alert (#292 review): with Hearth already open, one brain read
    /// (read-only; never a plug ask, which could hold the offer back), then the same redraw, so the
    /// open details sheet shows the offer. A foreground already reading is joined; if it began before
    /// the alert, one more read follows it.
    static func alertTapped(at alertAt: Date, active: Bool) async {
        #if DEBUG
        if CpSessionStore.fixtureActive || CpSessionStore.demoTransportProvider != nil || CpSessionStore.demoAccountsStored {
            return
        }
        #endif
        guard CpBrainForeground.alertTapReads(active: active, alertAt: alertAt, lastRead: CpBrainViewCache.lastReadBegan,
                                              now: Date()) else { return }
        await CpBrainForeground.readForAlert(at: alertAt) {
            await CpBrainForeground.run(brainMode: CpBrainModeCache.runsChargePoint, askPlugs: { false },
                                        read: { _ = await CpBrainViewCache.read() }, redraw: redrawAfterRead)
        }
    }

    /// Home, the open details sheet, the widget and the Live Activity, from the read just made.
    @Sendable private static func redrawAfterRead() async {
        await CpLiveActivityController.syncFromStore()
        CpPhoneLog.noteReload(.foreground)
        WidgetCenter.shared.reloadTimelines(ofKind: "com.rohit.hearth.chargepoint")
        await MainActor.run { RefreshSignal.shared.bump() }
    }

    /// Reads the stamp, and when due stamps it and asks (`CpBrainPlugCheck.run`).
    private static func askNow(_ trigger: CpBrainPlugCheck.Trigger, bumpApp: Bool, via: HaBrainCommandVia) async -> Bool {
        guard let config = HaConfigStore.context()?.config else { return false }
        let defaults = UserDefaults(suiteName: HaConfigStore.appGroup)
        return await CpBrainPlugCheck.run(
            trigger: trigger, brainMode: CpBrainModeCache.runsChargePoint, baseUrl: config.baseUrl,
            plugsCheckedAt: CpBrainViewCache.current()?.plugsCheckedAt,
            stamp: defaults?.data(forKey: askedKey), now: Date(),
            recordStamp: {
                defaults?.set($0, forKey: askedKey)
                defaults?.removeObject(forKey: legacyAskedKey)
            },
            send: {
                let result = await CpBrainPlugCheck.send(calls: CpBrainCommands.calls(config, via: via))
                logger.notice("checkPlugs: \(result == .done ? "done" : "not done", privacy: .public)")
                return result
            },
            reread: { _ = await CpBrainViewCache.read() },
            reload: {
                CpPhoneLog.noteReload(trigger == .foreground ? .foreground : trigger == .checkNow ? .intent : .app)
                WidgetCenter.shared.reloadTimelines(ofKind: widgetKind)
                if bumpApp { Task { @MainActor in RefreshSignal.shared.bump() } }
            })
    }
}
