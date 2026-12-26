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
        let result = await CpBrainFetch.run(brainMode: await CpBrainModeCache.resolvedRunsChargePoint(), now: Date(),
                                            check: brainCheck(), brain: { () async -> (snapshot: CpSnapshot, storeFailed: Bool, brain: CpBrainReadResult?)? in
            guard let brain = await CpBrainViewCache.read() else { return nil }
            // Morning commute arms Hearth Brain (Join + Auto), never the phone's own Auto; only from
            // a good read, and started without holding this fetch.
            if CommuteStore.enabled, brain.failure == nil { await startCommuteOnBrain(brain, now: nowParam ?? Date()) }
            let drawn = CpBrainViewCache.drawn(brain)
            return (snapshot: drawn.card, storeFailed: false, brain: Optional(drawn.read))
        }, phone: {
            // The phone's Auto acts only on a kept verdict that says the phone runs ChargePoint:
            // never for an account the brain may own (no verdict yet, a probe backing off).
            let mayRunAuto = CpBrainModeCache.phoneMayRunAuto
            if advanceAuto { CpBrainModeCache.noteAutoHold(!mayRunAuto) }
            let (snapshot, storeFailed) = await read(now: nowParam, advanceAuto: advanceAuto && mayRunAuto)
            return (snapshot: snapshot, storeFailed: storeFailed, brain: CpBrainReadResult?.none)
        }).value
        await CpLiveActivityController.syncFromStore()
        return result
    }

    /// The card and the stage the one card draws it from, from ONE read (`CpCardSource.widgetEntry`),
    /// as the widget's own entry has them: for the app's previews of the widget (QA-73 PR 6).
    static func fetchEntry(now: Date? = nil) async -> (snapshot: CpSnapshot, stage: CpWidgetCardStage?) {
        let fetched = await fetchReporting(now: now)
        let entry = CpCardSource.widgetEntry((fetched.snapshot, fetched.storeFailed, fetched.brain))
        return (entry.snap, entry.stage)
    }

    private static let brainCheckKey = "cp.brainMode.lastCheckAttempt"

    /// Outside brain mode a fetch also asks, in the background, whether Hearth Brain has arrived
    /// (`CpBrainFetch`: never awaited, app only, gated on the last attempt kept in App Group
    /// defaults); foreground and Settings ask every time. Nil in the DEBUG harnesses, whose Home
    /// Assistant is made up, and without Home Assistant.
    private static func brainCheck() -> CpBrainFetch.Check? {
        #if DEBUG
        if CpSessionStore.fixtureActive || CpSessionStore.demoTransportProvider != nil || CpSessionStore.demoAccountsStored {
            return nil
        }
        #endif
        guard HaConfigStore.context()?.config != nil else { return nil }
        let defaults = UserDefaults(suiteName: HaConfigStore.appGroup)
        return CpBrainFetch.Check(inExtension: CpLiveActivityController.inExtension,
                                  lastAttempt: defaults?.object(forKey: brainCheckKey) as? Date,
                                  recordAttempt: { defaults?.set($0, forKey: brainCheckKey) },
                                  run: { _ = await CpBrainModeCache.refresh() })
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

    /// Morning commute in brain mode: the same decision from the brain's view of ChargePoint
    /// (`CpBrainCommute`), armed on the brain with Join + Auto. The brain signs in to ChargePoint
    /// by itself, so it never asks the owner to sign in on the phone. The arm is started, never
    /// waited for, reloads nothing, and is tried at most every 15 minutes (`CpBrainCommuteGate`).
    private static func startCommuteOnBrain(_ brain: CpBrainReadResult, now: Date) async {
        let today = commuteDay(from: now, in: .current)
        guard CpBrainCommuteGate.due(now: now, lastAttempt: CommuteStore.lastBrainArmAttempt,
                                     lastArmDay: CommuteStore.lastArmDay, today: today),
              let result = await fetchCommuteSensors(HaConfigStore.load(), now: now) else { return }
        CommuteStore.lastHeard = result.lastHeard
        CpBrainCommuteRun.start(read: brain, autojoinEnabled: CommuteStore.enabled, chargeNow: result.chargeNow,
                                today: today, inWindow: commuteInWindow(now, window: CommuteStore.window), now: now,
                                lastArmDay: CommuteStore.lastArmDay, lastAttempt: CommuteStore.lastBrainArmAttempt,
                                recordAttempt: { CommuteStore.lastBrainArmAttempt = $0 },
                                recordArmed: { CommuteStore.lastArmDay = $0 },
                                send: { await CpBrainCommands.sendQuietly(steps: $0) })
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
            // Trigger auto-join/arm via setAuto (reuses existing Join with Auto path). Should
            // Hearth Brain have taken over meanwhile, the arm is the brain's `autoOn` instead.
            let armed = await CpCommuteArm.arm(brainMode: CpBrainModeCache.runsChargePoint,
                                               state: CpBrainViewCache.current()?.state,
                                               brain: { await CpBrainCommands.sendQuietly(steps: $0) },
                                               phone: { _ = try await runtime.setAuto(origin: origin, desired: .join) })
            // Only stamp when the arm succeeded; otherwise the next refresh in the window retries.
            if armed { CommuteStore.lastArmDay = today }
        case .notifySignIn:
            // Nudge user to sign in to ChargePoint
            CpNotify.post(title: "ChargePoint Sign-In", body: "Sign in to ChargePoint to enable auto-join for your commute.", id: "commute-signin")
            CommuteStore.lastNotifyDay = today
        case .none:
            break
        }
    }
}
