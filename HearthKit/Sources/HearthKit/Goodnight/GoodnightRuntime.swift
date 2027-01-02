import Foundation

/// Result of a Goodnight execution with per-step success flags.
public struct GoodnightResult: Sendable, Equatable {
    public let garages: [GoodnightGarage]
    public let lightsOff: Bool
    public let locked: Bool
    public let arm: GoodnightArm
    /// Not done, or not for every light, because somebody disarmed first.
    public let lightsStopped: Bool, lockStopped: Bool
    /// The run's last look said armed, in whatever mode.
    public var lastReadArmed = false
    /// Seen armed as asked, or there is no alarm.
    public var armed: Bool { arm == .armed || arm == .noAlarm }

    /// Each was read shut, or there is none.
    public var garagesClosed: Bool { garages.allSatisfy { $0.end == .shut } }

    public init(garages: [GoodnightGarage], lightsOff: Bool, locked: Bool, arm: GoodnightArm,
                lightsStopped: Bool = false, lockStopped: Bool = false) {
        self.garages = garages
        self.lightsOff = lightsOff
        self.locked = locked
        self.arm = arm
        self.lightsStopped = lightsStopped
        self.lockStopped = lockStopped
    }

    /// What a Disarm during Goodnight left undone: the doors first, they are what somebody has to look at.
    public var notDone: [String] {
        (lockStopped ? ["lock"] : []) + garages.filter { $0.end == .stopped }.map { $0.short(alone: garages.count == 1) }
            + (lightsStopped ? ["lights"] : []) + (arm == .stopped ? ["alarm"] : [])
    }

    /// What Goodnight says at its end.
    public var closing: String {
        var errors: [String] = []
        if !lightsOff, !lightsStopped { errors.append("lights") }
        if !locked, !lockStopped { errors.append("lock") }
        var alarm: String?
        switch arm {
        case .armed, .stopped: break
        case .noAlarm: alarm = "No alarm is chosen in Hearth, so nothing was armed."
        case .unsure: alarm = "Couldn't tell whether somebody disarmed, so the alarm wasn't armed."
        case .arming: alarm = "Alarm is arming."
        case .already(let state): alarm = ArmNoticeText.alreadyOn(state)
        case .refused, .notSent, .unknown: errors.append("alarm")
        }
        let failed = errors.isEmpty ? nil : "Goodnight completed with errors: \(errors.joined(separator: ", "))."
        let left = notDone.isEmpty ? nil : "Goodnight stopped: the alarm was disarmed. Not done: \(notDone.joined(separator: ", "))."
        let again = left.map { _ in "To run it again, start Goodnight." }
        let lines = [left, failed] + garages.map { $0.sentence(alone: garages.count == 1) } + [alarm, again]
        let said = lines.compactMap { $0 }.joined(separator: " ")
        if arm == .noAlarm, said == alarm { return "Goodnight finished. " + said }
        return said.isEmpty ? "Goodnight completed successfully." : said
    }
}

/// How Goodnight's Arm ended, by the last look.
public enum GoodnightArm: Sendable, Equatable {
    case noAlarm, armed
    /// The panel counts down its exit delay.
    case arming
    /// It was armed in another mode before, so nothing was sent.
    case already(String)
    case refused, notSent, unknown
    /// Somebody disarmed since Goodnight began, so nothing was sent.
    case stopped
    /// Nobody can say whether somebody did, so nothing was sent.
    case unsure
}

/// Sequential Goodnight executor: runs all steps best-effort, never aborting on failure.
public enum GoodnightRuntime {
    /// The alarm is armed, and a garage closed, at most this long after Goodnight started.
    static let armLimit: TimeInterval = 120
    /// So long after its start a later reading still says something about Goodnight: "armed" ends its page's note, and "disarmed" brings back a
    /// notice that an earlier "armed" had taken back.
    static let followedFor: TimeInterval = 30 * 60

    /// Executes Goodnight automation: close garages, turn off lights, lock, arm.
    ///
    /// **NO-ABORT:** Each step is wrapped so a failure does NOT prevent subsequent steps.
    /// The safety-critical lock + arm MUST run even if garage or lights fail.
    ///
    /// **A Disarm ends it (QA-986):** once somebody has disarmed since the start, no step that hasn't left yet leaves any more.
    ///
    /// - Parameters:
    ///   - config: User's Goodnight configuration.
    ///   - haConfig: Home Assistant configuration.
    ///   - now: Current date/time (for logging/context).
    ///   - injectedFetchState: Optional injected closure for fetching HA state (for testing). Returns (allLights, panelSupportsNight).
    ///   - injectedTurnOffLights: Optional injected closure for turning off lights (for testing).
    ///   - injectedRecord: Optional injected closure for recording action history (for testing). Defaults to ActionHistoryStore.record.
    ///   - client: Optional Home Assistant client (for testing). The garage, lock and alarm steps have no stand-in: a test runs their real checks (QA-216).
    ///   - notices: Tells when the Arm fails, also when iOS stops Hearth and with Safety alerts off; nil: no store.
    ///   - store: Knows what Hearth just sent to a garage; without it no garage gets a Close.
    ///   - commandsDone: Called before the garages are looked at again: every command has had its turn, and the cards may be drawn.
    ///   - garageRead: A garage is read at most this long.
    ///   - wait: The pause before each confirming read.
    ///   - clock: The wall clock and one that runs on while iOS has the run paused.
    /// - Returns: Per-step success flags.
    public static func run(
        config: GoodnightConfig,
        haConfig: HaConfig,
        now: Date,
        injectedFetchState: (@Sendable (HaConfig) async -> ([String], Bool))? = nil,
        injectedTurnOffLights: (@Sendable ([String]) async throws -> Void)? = nil,
        injectedRecord: (@Sendable (ActionHistoryRecord) -> Void)? = nil,
        client injectedClient: HaClient? = nil,
        notices: (keeper: ArmNoticeKeeper, store: HaStateStore)? = nil,
        store: HaStateStore?,
        commandsDone: @Sendable () async -> Void = {},
        garageRead: TimeInterval = 5,
        wait: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(2)) },
        clock: @escaping @Sendable () -> (Date, ContinuousClock.Instant) = { (Date(), ContinuousClock().now) }
    ) async -> GoodnightResult {
        let started = clock()
        let client = injectedClient ?? HaClient(haConfig)
        let runID = UUID().uuidString
        let disarms = GoodnightDisarmWatch(entityID: haConfig.entityId, store: store, started: started.0)
        // Before anything is asked or sent: iOS may stop Hearth at any time after this.
        if let notices, haConfig.entityId.hasPrefix("alarm_control_panel.") {
            await notices.keeper.goodnightBegan(runID, entityID: haConfig.entityId, action: armModeToAction(config.armMode),
                                                at: started.0, store: notices.store)
        }

        // The panel first: a Disarm at the keypad is told from this reading on.
        let readPanel: @Sendable () async -> HaStateReading? = { await panelReading(haConfig.entityId, client: client) }
        var panel = await readPanel()
        if panel == nil { panel = await readPanel() }
        disarms.began(panel)
        let look: @Sendable () async -> Void = {
            await disarms.look(readPanel, log: { try? await client.logbookJson(since: $0, ids: [haConfig.entityId]) })
        }

        // Fetch all lights and alarm state to build the plan
        let (allLights, panelSupportsNight) = if let injected = injectedFetchState {
            await injected(haConfig)
        } else {
            await fetchStateForPlanning(client: client, panel: panel)
        }

        // Build the plan
        let plan = planGoodnight(
            config: config,
            haConfig: haConfig,
            allLights: allLights,
            panelSupportsNight: panelSupportsNight
        )

        // Execute each step, capturing specific values before async closures
        // CRITICAL: Each step is independent; failures do NOT abort the sequence

        // Step 1: Close the garages that read open. How they end is read after the other steps.
        let garageStep = GoodnightGarages(client: client, store: store, chosen: garageSelectedID(haConfig),
                                          started: started, readLimit: garageRead, disarms: disarms, look: look,
                                          clock: clock, wait: wait)
        var garages = await garageStep.close(plan.covers)

        // Step 2: Turn off lights
        let lights = await lightsStep(plan.lightsOff, client: client, disarms: disarms, look: look, injected: injectedTurnOffLights)

        // Step 3: Lock
        let lock: GoodnightStepEnd
        if let lockId = plan.lockId {
            await look()
            lock = await performLockAction(entityID: lockId, client: client, disarms: disarms, wait: wait)
        } else {
            lock = .done  // No lock configured = not applicable = success
        }
        let locked = lock == .done

        // Step 4: Arm
        var arm: GoodnightArm
        var lastReadArmed = false
        if let armMode = plan.armMode {
            let run = GoodnightArmRun()
            await look()
            // A panel that couldn't be read at the start may have shown only now that it has no Night.
            let action = armModeToAction(disarms.panel.map(hasNight) == false ? .home : armMode)
            arm = await performArmAction(entityID: haConfig.entityId, action: action, client: client, disarms: disarms,
                                         wait: wait, started: started, clock: clock, run: run) { date, reading in
                guard let notices else { return }
                notices.keeper.goodnightSends(runID, action: action, at: date, reading: reading, store: notices.store)
            }
            // Disarmed while this step's own look still said armed: nothing left, and the house is open.
            if run.leftAt == nil, !disarms.mayGoOn { arm = .stopped }
            lastReadArmed = run.last.flatMap { AlarmState.fromJson($0.json) }?.state.hasPrefix("armed") == true
            if let notices {
                let soFar = GoodnightResult(garages: garages, lightsOff: lights == .done, locked: locked, arm: arm,
                                            lightsStopped: lights == .stopped, lockStopped: lock == .stopped)
                await notices.keeper.goodnightEnded(runID, noticeEnd(arm, run: run, action: action), action: action,
                                                    leftAt: run.leftAt, seen: run.lastKnown, offSeen: disarms.offSeenAt,
                                                    stop: soFar.stop(lockName: haConfig.lockName), panel: disarms.lastReading,
                                                    store: notices.store)
            }
        } else {
            arm = .noAlarm  // No alarm configured = not applicable = success
        }

        // A failed Lock or Arm is told at once.
        if locked, ![.refused, .notSent, .unknown, .stopped, .unsure].contains(arm), garageStep.canLook(garages) {
            await commandsDone()
            garages = await garageStep.lookAgain(garages)
        }
        var result = GoodnightResult(garages: garages, lightsOff: lights == .done, locked: locked, arm: arm,
                                     lightsStopped: lights == .stopped, lockStopped: lock == .stopped)
        result.lastReadArmed = lastReadArmed

        // Record action history if all safety-critical steps succeeded (Routines learning hook)
        // This runs AFTER the outcome is decided and must NEVER delay or throw into the execution path.
        // If all 4 steps succeeded, record the action-set for routine learning.
        // An alarm that is arming counts as done, and a garage that is closing.
        if garages.allSatisfy({ [.shut, .closing].contains($0.end) }) && result.lightsOff && result.locked && (result.armed || result.arm == .arming) {
            // Capture specific values before the recording closure (Sendable compliance)
            let allLightsCaptured = allLights
            let coverIdsCaptured = plan.covers
            let lockIdCaptured = plan.lockId
            let alarmIdCaptured = haConfig.entityId

            // Build the action-set in execution order
            let actionSet = config.actionSet(
                allLights: allLightsCaptured,
                garageIDs: coverIdsCaptured,
                lockID: lockIdCaptured,
                alarmID: alarmIdCaptured
            )

            let entry = ActionHistoryRecord(timestamp: now, entityIDs: actionSet, sourceKey: "goodnight")

            if let record = injectedRecord {
                // Test path: call injected spy
                record(entry)
            } else {
                // Production path: record to ActionHistoryStore
                // Swallow any recording failure (it's local UserDefaults, best-effort only).
                // We already succeeded at the safety-critical operations; recording failure must not affect that outcome.
                ActionHistoryStore.record(entry, now: now)
            }
        }

        return result
    }

    /// Fetches HA state for planning: all lights and panel Night support.
    ///
    /// **Decoupled fetches:** Lights and panel capability are fetched independently. A panel-read
    /// failure does NOT discard successfully fetched lights, and does NOT downgrade Night→Home
    /// (the preferred mode remains authoritative; if HA later rejects Night, the arm step will record
    /// a real failure rather than silently arming the weaker Home mode).
    ///
    /// - Returns: (allLights, panelSupportsNight) where:
    ///   - allLights: empty on fetch failure, otherwise all `light.*` entity IDs
    ///   - panelSupportsNight: true if we couldn't read the panel (assume Night capable) OR
    ///     if the panel actually supports Night; false only if we successfully read a panel that
    ///     lacks Night support.
    private static func fetchStateForPlanning(client: HaClient, panel: HaStateReading?) async -> ([String], Bool) {
        // Fetch 1: All lights (independent)
        let allLights: [String]
        do {
            let statesJson = try await client.allStatesJson()
            let entities = parseEntities(statesJson)
            allLights = entities.filter { $0.id.hasPrefix("light.") }.map(\.id)
        } catch {
            allLights = []
        }

        // The panel's Night capability, from the reading Goodnight began with. Not read, or unavailable (then it
        // reports no modes): treated as Night-capable
        // (don't downgrade Night→Home): a panel without Night then gets nothing.
        let found = panel.map { AlarmState.fromJson($0.json) }
        let panelSupportsNight = if let found, !["unavailable", "unknown"].contains(found?.state) {
            found.map(hasNight) ?? false
        } else {
            true
        }
        return (allLights, panelSupportsNight)
    }

    private static func hasNight(_ panel: AlarmState) -> Bool { panel.supportedFeatures.map { $0 & 4 != 0 } ?? false }

    /// nil: no alarm, or no answer.
    private static func panelReading(_ entityID: String, client: HaClient) async -> HaStateReading? {
        guard entityID.hasPrefix("alarm_control_panel."), let json = try? await client.stateJson(entityID) else { return nil }
        return HaStateReading(entityID: entityID, json: json, checkedAt: Date())
    }

    /// Turns the lights off, unless somebody has disarmed: then those that haven't had their turn stay as they are.
    private static func lightsStep(_ ids: [String], client: HaClient, disarms: GoodnightDisarmWatch, look: @Sendable () async -> Void,
                                   injected: (@Sendable ([String]) async throws -> Void)?) async -> GoodnightStepEnd {
        guard !ids.isEmpty else { return .done }
        await look()
        guard disarms.mayGoOn else { return .stopped }
        do {
            if let injected {
                try await injected(ids)
                return .done
            }
            return try await turnOffLights(ids: ids, client: client, mayGoOn: { disarms.mayGoOn }) ? .done : .stopped
        } catch {
            return .failed
        }
    }

    /// Performs a lock action via the existing AlarmActionRuntime path.
    /// It isn't sent once somebody has disarmed; after it has left, it is looked at as before.
    ///
    /// **Reduced confirmation budget:** Lock-screen intents have tight execution windows.
    /// Uses 3 confirmation attempts (6s) instead of the interactive default (10 attempts = 20s)
    /// to fit lock + arm within the OS's intent budget.
    private static func performLockAction(entityID: String, client: HaClient, disarms: GoodnightDisarmWatch,
                                          wait: @Sendable () async throws -> Void) async -> GoodnightStepEnd {
        guard disarms.mayGoOn else { return .stopped }
        let run = GoodnightArmRun()
        do {
            let result = try await executeAlarmAction(
                entityID: entityID,
                action: "lock",
                isCurrent: { true },
                read: {
                    let json = try await client.stateJson(entityID)
                    guard AlarmState.fromJson(json)?.entityID == entityID else {
                        throw HaError("Couldn't read lock")
                    }
                    return HaStateReading(entityID: entityID, json: json, checkedAt: Date())
                },
                send: { command in
                    try await client.callService(domain: command.domain, service: command.service, entityId: command.entityID,
                                                 isAuthorized: {
                        guard disarms.mayGoOn else { run.hold(); return false }
                        return true
                    })
                },
                wait: wait,
                confirmationAttempts: 3  // Reduced for lock-screen intent (vs default 10)
            )
            return result == .confirmed ? .done : .failed
        } catch {
            return run.held ? .stopped : .failed
        }
    }

    /// Performs an arm action via the existing AlarmActionRuntime path.
    /// Returns how it ended; the last look decides. `sends` runs right before the request leaves.
    ///
    /// **Reduced confirmation budget:** Lock-screen intents have tight execution windows.
    /// Uses 3 confirmation attempts (6s) instead of the interactive default (10 attempts = 20s)
    /// to fit lock + arm within the OS's intent budget.
    ///
    /// **Never late:** the Arm leaves at most 5 s after the panel was read, 15 s after this step began
    /// (`WidgetDispatchClock`) and `armLimit` after Goodnight started, all checked right before the request
    /// leaves. Later it isn't sent, and the step has failed.
    ///
    /// **Never after a Disarm:** it leaves only when it is certain that nobody disarmed since Goodnight began (QA-986).
    private static func performArmAction(entityID: String, action: String, client: HaClient, disarms: GoodnightDisarmWatch,
                                         wait: @Sendable () async throws -> Void,
                                         started: (Date, ContinuousClock.Instant),
                                         clock: @escaping @Sendable () -> (Date, ContinuousClock.Instant),
                                         run: GoodnightArmRun,
                                         sends: @escaping @Sendable (Date, HaStateReading?) -> Void) async -> GoodnightArm {
        guard disarms.mayGoOn else { return .stopped }
        let began = clock()
        let step = WidgetDispatchClock(tap: began.0, now: clock, start: began.1)
        let inTime: @Sendable () -> Bool = { step.inTime(id: "goodnight") && inArmLimit(since: started, now: clock()) }
        do {
            let result = try await executeAlarmAction(
                entityID: entityID,
                action: action,
                isCurrent: { true },
                read: {
                    let json = try await client.stateJson(entityID)
                    guard AlarmState.fromJson(json)?.entityID == entityID else {
                        throw HaError("Couldn't read alarm panel")
                    }
                    step.preflight(ended: clock().0)
                    let reading = HaStateReading(entityID: entityID, json: json, checkedAt: Date())
                    if run.leftAt == nil { disarms.saw(reading) }
                    return reading
                },
                send: { command in
                    do {
                        try await client.callService(domain: command.domain, service: command.service, entityId: command.entityID,
                                                     isAuthorized: {
                            guard inTime() else { return false }
                            guard disarms.mayArm else { run.hold(); return false }
                            sends(clock().0, run.last)
                            // Writing may have taken a while.
                            guard inTime() else { return false }
                            guard disarms.mayArm else { run.hold(); return false }
                            run.left(at: clock().0)
                            return true
                        })
                    } catch {
                        if run.leftAt != nil, armRefused(error) { run.refuse() }
                        throw error
                    }
                },
                observe: { run.saw($0) },
                wait: wait,
                confirmationAttempts: 3  // Reduced for lock-screen intent (vs default 10)
            )
            if result == .confirmed { return .armed }
        } catch {
            if run.refused { return .refused }
        }
        let state = run.last.flatMap { alarmObservation($0, entityID: entityID)?.state }
        if state == "arming" { return .arming }
        guard run.leftAt == nil else { return .unknown }
        if run.held { return disarms.mayGoOn ? .unsure : .stopped }
        return state.flatMap { $0.hasPrefix("armed") ? .already($0) : nil } ?? .notSent
    }

    /// The same as for the card's Arm, but nothing is told about an alarm that was armed in another mode before.
    private static func noticeEnd(_ arm: GoodnightArm, run: GoodnightArmRun, action: String) -> ArmNoticeEnd {
        switch arm {
        case .noAlarm, .armed, .arming, .already: return .confirmed
        // Nobody may think the house is armed.
        case .stopped, .unsure: return .heldBack
        case .refused: return .refused
        case .notSent, .unknown:
            // Going off, or armed in another way.
            if let state = run.last.flatMap({ AlarmState.fromJson($0.json)?.state }),
               state.hasPrefix("armed") || armSettled(state, asked: AlarmAction(rawValue: action)?.target) { return .confirmed }
            return arm == .notSent ? .notSent : .open
        }
    }

    /// Within `armLimit` on both clocks. A wall clock moved back isn't trusted.
    static func inArmLimit(since started: (Date, ContinuousClock.Instant), now: (Date, ContinuousClock.Instant)) -> Bool {
        let age = now.0.timeIntervalSince(started.0)
        return age >= -widgetDispatchSkewTolerance && age <= armLimit && started.1.duration(to: now.1) <= .seconds(armLimit)
    }

    /// Maps GoodnightArmMode to AlarmAction string.
    private static func armModeToAction(_ mode: GoodnightArmMode) -> String {
        switch mode {
        case .night: return "armNight"
        case .home: return "armHome"
        }
    }
}

/// How a step of Goodnight's that has nothing more to tell ended.
private enum GoodnightStepEnd { case done, failed, stopped }

/// What Goodnight's Lock or Arm step knows of its own run.
private final class GoodnightArmRun: @unchecked Sendable {
    private let lock = NSLock()
    private var _leftAt: Date?, _refused = false, _held = false, _last: HaStateReading?
    /// When the request was let go; nil: never. Known here also when it couldn't be written down.
    var leftAt: Date? { lock.withLock { _leftAt } }
    var refused: Bool { lock.withLock { _refused } }
    /// Kept back right before it would have left: somebody disarmed, or nobody can say.
    var held: Bool { lock.withLock { _held } }
    var last: HaStateReading? { lock.withLock { _last } }
    /// The last reading that says something; nil: none, or the panel was unavailable then.
    var lastKnown: HaStateReading? {
        last.flatMap { reading in
            AlarmState.fromJson(reading.json).flatMap { ["unavailable", "unknown"].contains($0.state) ? nil : reading }
        }
    }
    func left(at date: Date) { lock.withLock { _leftAt = date } }
    func hold() { lock.withLock { _held = true } }
    func refuse() { lock.withLock { _refused = true } }
    func saw(_ reading: HaStateReading) { lock.withLock { _last = reading } }
}
