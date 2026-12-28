import Foundation

/// Result of a Goodnight execution with per-step success flags.
public struct GoodnightResult: Sendable, Equatable {
    public let garages: [GoodnightGarage]
    public let lightsOff: Bool
    public let locked: Bool
    public let arm: GoodnightArm
    /// Seen armed as asked, or there is no alarm.
    public var armed: Bool { arm == .armed || arm == .noAlarm }

    /// Each was read shut, or there is none.
    public var garagesClosed: Bool { garages.allSatisfy { $0.end == .shut } }

    public init(garages: [GoodnightGarage], lightsOff: Bool, locked: Bool, arm: GoodnightArm) {
        self.garages = garages
        self.lightsOff = lightsOff
        self.locked = locked
        self.arm = arm
    }

    /// What Goodnight says at its end.
    public var closing: String {
        var errors: [String] = []
        if !lightsOff { errors.append("lights") }
        if !locked { errors.append("lock") }
        var alarm: String?
        switch arm {
        case .noAlarm, .armed: break
        case .arming: alarm = "Alarm is arming."
        case .already(let state): alarm = ArmNoticeText.alreadyOn(state)
        case .refused, .notSent, .unknown: errors.append("alarm")
        }
        let failed = errors.isEmpty ? nil : "Goodnight completed with errors: \(errors.joined(separator: ", "))."
        let lines = [failed] + garages.map { $0.sentence(alone: garages.count == 1) } + [alarm]
        let said = lines.compactMap { $0 }.joined(separator: " ")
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
}

/// Sequential Goodnight executor: runs all steps best-effort, never aborting on failure.
public enum GoodnightRuntime {
    /// The alarm is armed, and a garage closed, at most this long after Goodnight started.
    static let armLimit: TimeInterval = 120

    /// Executes Goodnight automation: close garages, turn off lights, lock, arm.
    ///
    /// **NO-ABORT:** Each step is wrapped so a failure does NOT prevent subsequent steps.
    /// The safety-critical lock + arm MUST run even if garage or lights fail.
    ///
    /// - Parameters:
    ///   - config: User's Goodnight configuration.
    ///   - haConfig: Home Assistant configuration.
    ///   - now: Current date/time (for logging/context).
    ///   - injectedFetchState: Optional injected closure for fetching HA state (for testing). Returns (allLights, panelSupportsNight).
    ///   - injectedTurnOffLights: Optional injected closure for turning off lights (for testing).
    ///   - injectedRecord: Optional injected closure for recording action history (for testing). Defaults to ActionHistoryStore.record.
    ///   - client: Optional Home Assistant client (for testing). The garage, lock and alarm steps have no stand-in: a test runs their real checks (QA-216).
    ///   - notices: Tells when the Arm fails, also when iOS stops Hearth; nil with Safety alerts off.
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
        // Before anything is asked or sent: iOS may stop Hearth at any time after this.
        if let notices, haConfig.entityId.hasPrefix("alarm_control_panel.") {
            await notices.keeper.goodnightBegan(runID, entityID: haConfig.entityId, action: armModeToAction(config.armMode),
                                                at: started.0, store: notices.store)
        }

        // Fetch all lights and alarm state to build the plan
        let (allLights, panelSupportsNight) = if let injected = injectedFetchState {
            await injected(haConfig)
        } else {
            await fetchStateForPlanning(client: client)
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
                                          started: started, readLimit: garageRead, clock: clock, wait: wait)
        var garages = await garageStep.close(plan.covers)

        // Step 2: Turn off lights
        let lightsOff: Bool
        do {
            let lightIds = plan.lightsOff
            if !lightIds.isEmpty {
                if let injected = injectedTurnOffLights {
                    try await injected(lightIds)
                } else {
                    try await turnOffLights(ids: lightIds, config: haConfig)
                }
            }
            lightsOff = true
        } catch {
            lightsOff = false
        }

        // Step 3: Lock
        let locked: Bool
        if let lockId = plan.lockId {
            locked = await performLockAction(entityID: lockId, client: client, wait: wait)
        } else {
            locked = true  // No lock configured = not applicable = success
        }

        // Step 4: Arm
        let arm: GoodnightArm
        if let armMode = plan.armMode {
            let action = armModeToAction(armMode)
            let run = GoodnightArmRun()
            arm = await performArmAction(entityID: haConfig.entityId, action: action, client: client, wait: wait,
                                         started: started, clock: clock, run: run) { date, reading in
                guard let notices else { return }
                notices.keeper.goodnightSends(runID, action: action, at: date, reading: reading, store: notices.store)
            }
            if let notices {
                await notices.keeper.goodnightEnded(runID, noticeEnd(arm, run: run, action: action), action: action,
                                                    leftAt: run.leftAt, store: notices.store)
            }
        } else {
            arm = .noAlarm  // No alarm configured = not applicable = success
        }

        // A failed Lock or Arm is told at once.
        if locked, ![.refused, .notSent, .unknown].contains(arm), garageStep.canLook(garages) {
            await commandsDone()
            garages = await garageStep.lookAgain(garages)
        }
        let result = GoodnightResult(garages: garages, lightsOff: lightsOff, locked: locked, arm: arm)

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
    private static func fetchStateForPlanning(client: HaClient) async -> ([String], Bool) {
        let haConfig = client.config

        // Fetch 1: All lights (independent)
        let allLights: [String]
        do {
            let statesJson = try await client.allStatesJson()
            let entities = parseEntities(statesJson)
            allLights = entities.filter { $0.id.hasPrefix("light.") }.map(\.id)
        } catch {
            allLights = []
        }

        // Fetch 2: Panel Night capability (independent)
        let panelSupportsNight: Bool
        if haConfig.entityId.hasPrefix("alarm_control_panel.") {
            do {
                let alarmStateJson = try await client.stateJson(haConfig.entityId)
                let alarmState = AlarmState.fromJson(alarmStateJson)
                panelSupportsNight = alarmState?.supportedFeatures.map { $0 & 4 != 0 } ?? false
            } catch {
                // Panel read failed: treat as Night-capable (don't downgrade Night→Home).
                // If HA rejects Night at arm time, that's an honest failure, not a silent downgrade.
                panelSupportsNight = true
            }
        } else {
            panelSupportsNight = false
        }

        return (allLights, panelSupportsNight)
    }

    /// Performs a lock action via the existing AlarmActionRuntime path.
    /// Returns true on success, false on failure.
    ///
    /// **Reduced confirmation budget:** Lock-screen intents have tight execution windows.
    /// Uses 3 confirmation attempts (6s) instead of the interactive default (10 attempts = 20s)
    /// to fit lock + arm within the OS's intent budget.
    private static func performLockAction(entityID: String, client: HaClient,
                                          wait: @Sendable () async throws -> Void) async -> Bool {
        let isCurrent: @Sendable () -> Bool = { true }  // Goodnight runs unconditionally
        do {
            let result = try await executeAlarmAction(
                entityID: entityID,
                action: "lock",
                isCurrent: isCurrent,
                read: {
                    let json = try await client.stateJson(entityID)
                    guard AlarmState.fromJson(json)?.entityID == entityID else {
                        throw HaError("Couldn't read lock")
                    }
                    return HaStateReading(entityID: entityID, json: json, checkedAt: Date())
                },
                send: { command in
                    try await client.callService(domain: command.domain, service: command.service, entityId: command.entityID)
                },
                wait: wait,
                confirmationAttempts: 3  // Reduced for lock-screen intent (vs default 10)
            )
            return result == .confirmed
        } catch {
            return false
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
    private static func performArmAction(entityID: String, action: String, client: HaClient,
                                         wait: @Sendable () async throws -> Void,
                                         started: (Date, ContinuousClock.Instant),
                                         clock: @escaping @Sendable () -> (Date, ContinuousClock.Instant),
                                         run: GoodnightArmRun,
                                         sends: @escaping @Sendable (Date, HaStateReading?) -> Void) async -> GoodnightArm {
        let isCurrent: @Sendable () -> Bool = { true }  // Goodnight runs unconditionally
        let began = clock()
        let step = WidgetDispatchClock(tap: began.0, now: clock, start: began.1)
        let inTime: @Sendable () -> Bool = { step.inTime(id: "goodnight") && inArmLimit(since: started, now: clock()) }
        do {
            let result = try await executeAlarmAction(
                entityID: entityID,
                action: action,
                isCurrent: isCurrent,
                read: {
                    let json = try await client.stateJson(entityID)
                    guard AlarmState.fromJson(json)?.entityID == entityID else {
                        throw HaError("Couldn't read alarm panel")
                    }
                    step.preflight(ended: clock().0)
                    return HaStateReading(entityID: entityID, json: json, checkedAt: Date())
                },
                send: { command in
                    do {
                        try await client.callService(domain: command.domain, service: command.service, entityId: command.entityID,
                                                     isAuthorized: {
                            guard inTime() else { return false }
                            sends(clock().0, run.last)
                            // Writing may have taken a while.
                            guard inTime() else { return false }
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
        return state.flatMap { $0.hasPrefix("armed") ? .already($0) : nil } ?? .notSent
    }

    /// The same as for the card's Arm, but nothing is told about an alarm that was armed in another mode before.
    private static func noticeEnd(_ arm: GoodnightArm, run: GoodnightArmRun, action: String) -> ArmNoticeEnd {
        switch arm {
        case .noAlarm, .armed, .arming, .already: return .confirmed
        case .refused: return .refused
        case .notSent, .unknown:
            // Going off, or armed with a bypass.
            if let state = run.last.flatMap({ AlarmState.fromJson($0.json)?.state }),
               armSettled(state, asked: AlarmAction(rawValue: action)?.target) { return .confirmed }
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

/// What Goodnight's Arm step knows of its own run.
private final class GoodnightArmRun: @unchecked Sendable {
    private let lock = NSLock()
    private var _leftAt: Date?, _refused = false, _last: HaStateReading?
    /// When the request was let go; nil: never. Known here also when it couldn't be written down.
    var leftAt: Date? { lock.withLock { _leftAt } }
    var refused: Bool { lock.withLock { _refused } }
    var last: HaStateReading? { lock.withLock { _last } }
    func left(at date: Date) { lock.withLock { _leftAt = date } }
    func refuse() { lock.withLock { _refused = true } }
    func saw(_ reading: HaStateReading) { lock.withLock { _last = reading } }
}
