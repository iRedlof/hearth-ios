import Foundation
import HearthKit

enum CpLiveSnapshot {
    /// Every ChargePoint refresh ends by bringing the Live Activity in line with what it read.
    static func fetch(now nowParam: Date? = nil, advanceAuto: Bool = false) async -> CpSnapshot {
        await fetchReporting(now: nowParam, advanceAuto: advanceAuto).snapshot
    }

    /// `fetch`, also saying whether the shared ChargePoint store could not be opened or read
    /// (the card then shows `CpSessionStore.unavailableSnapshot`), and, in brain mode, what the
    /// brain read carried (`brain`; nil on today's path).
    ///
    /// In brain mode Hearth Brain is the only source: no ChargePoint call, no sign-in, no Auto, no
    /// Morning commute arm. A silent brain says so on the card, never falling back to the phone.
    static func fetchReporting(now nowParam: Date? = nil, advanceAuto: Bool = false)
        async -> (snapshot: CpSnapshot, storeFailed: Bool, brain: CpBrainReadResult?) {
        let result = await CpReadRoute.run(brainMode: CpBrainModeCache.runsChargePoint, brain: {
            await CpBrainViewCache.read().map { brain in
                (snapshot: brain.display ?? CpBrainNotice.unreachable(from: nil), storeFailed: false,
                 brain: Optional(brain))
            }
        }, phone: { leftBrainMode in
            await phoneRead(now: nowParam, advanceAuto: advanceAuto, probeBrain: !leftBrainMode && verdictDue)
        })
        await CpLiveActivityController.syncFromStore()
        return result
    }

    /// Today's path. Outside brain mode the verdict is refreshed beside it (never ahead of it, so
    /// a slow or absent Home Assistant never delays ChargePoint); the next fetch follows the answer.
    private static func phoneRead(now: Date?, advanceAuto: Bool, probeBrain: Bool)
        async -> (snapshot: CpSnapshot, storeFailed: Bool, brain: CpBrainReadResult?) {
        async let verdict: CpBrainVerdict? = probeBrain ? CpBrainModeCache.refresh() : nil
        let (snapshot, storeFailed) = await read(now: now, advanceAuto: advanceAuto)
        _ = await verdict
        return (snapshot, storeFailed, nil)
    }

    /// Outside brain mode a fetch also asks whether Hearth Brain has arrived, at most once per idle
    /// reload interval (foreground and Settings ask every time), and never in the DEBUG harnesses,
    /// whose Home Assistant is made up.
    private static var verdictDue: Bool {
        #if DEBUG
        if CpSessionStore.fixtureActive || CpSessionStore.demoTransportProvider != nil || CpSessionStore.demoAccountsStored {
            return false
        }
        #endif
        guard let checkedAt = CpBrainModeCache.current()?.checkedAt else { return true }
        return Date().timeIntervalSince(checkedAt) >= CP_RELOAD_IDLE_SECONDS
    }

    private static func read(now nowParam: Date?, advanceAuto: Bool) async -> (snapshot: CpSnapshot, storeFailed: Bool) {
        do {
            // A dashboard display date must never freeze admission/lease time across network awaits.
            let now = nowParam ?? Date()
            let runtime = try CpSessionStore.runtime()
            // Plug-aware Auto: the car's plug from Home Assistant, read only for an armed hold.
            let carAtCharger = advanceAuto ? CpPlugStore.carAtCharger(HaConfigStore.load()) : nil
            let snapshot = try await runtime.refresh(runAuto: advanceAuto, carAtCharger: carAtCharger)

            // Morning-commute auto-join hook (fetch sensors if either feature is enabled)
            if CommuteStore.enabled || CommuteStore.checkBeforeLeaveEnabled {
                await checkCommute(runtime: runtime, now: now)
            }

            return (snapshot, false)
        } catch {
            return (CpSessionStore.unavailableSnapshot, true)
        }
    }

    private static func checkCommute(runtime: CpOwnedRuntime, now: Date) async {
        // Fetch HA commute sensors
        let config = HaConfigStore.load()
        guard let result = await fetchCommuteSensors(config, now: now) else { return }

        // Update lastHeard for the detection status row
        CommuteStore.lastHeard = result.lastHeard

        // Get current CP snapshot to extract state
        guard let current = try? runtime.store.snapshot(now: now),
              let origin = current.renderedOrigin else { return }

        // Extract CP state for commuteDecide
        // Canonical charging definition (matches CpSnapshotMapping.swift:19)
        let status: String = {
            guard case let .inLine(_, value, _, _, _) = current.reading?.provider.waitlist else { return "" }
            return value
        }()
        let charging = current.reading?.provider.charging != nil || status == "CHARGING"
        let alreadyArmed = current.run.armed
        let signedOutOrExpired = !current.session.isSignedIn || current.session.expired || current.session.joinExpired

        // Build today in local timezone
        let today = commuteDay(from: now, in: .current)

        // Decide action
        let action = commuteDecide(
            autojoinEnabled: CommuteStore.enabled,
            checkBeforeLeaveEnabled: CommuteStore.checkBeforeLeaveEnabled,
            chargeNow: result.chargeNow,
            signinNeeded: result.signinNeeded,
            alreadyArmed: alreadyArmed,
            charging: charging,
            signedOutOrExpired: signedOutOrExpired,
            lastArmDay: CommuteStore.lastArmDay,
            lastNotifyDay: CommuteStore.lastNotifyDay,
            today: today,
            inWindow: commuteInWindow(now, window: CommuteStore.window)
        )

        // Act on the result
        switch action {
        case .armAuto:
            // Trigger auto-join/arm via setAuto (reuses existing Join with Auto path)
            do {
                _ = try await runtime.setAuto(origin: origin, desired: .join)
                CommuteStore.lastArmDay = today  // only stamp when arm actually succeeded
            } catch {
                // leave lastArmDay unset so the next refresh in the window retries
            }
        case .notifySignIn:
            // Nudge user to sign in to ChargePoint
            CpNotify.post(title: "ChargePoint Sign-In", body: "Sign in to ChargePoint to enable auto-join for your commute.", id: "commute-signin")
            CommuteStore.lastNotifyDay = today
        case .none:
            break
        }
    }
}
