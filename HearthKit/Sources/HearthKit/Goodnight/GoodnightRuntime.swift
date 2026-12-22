import Foundation

/// Runs Goodnight: close the garages, turn off the lights, lock, arm. A step that fails never stops
/// the ones after it: the lock and the alarm always get their turn.
///
/// **Nothing late (F-61b, QA-206).** iOS can pause the run anywhere and go on minutes later. It starts
/// within 2 min of the action and inside its hours, or not at all. Each step reads first, and its
/// command leaves at most 5 s after that read, 15 s after the step began and 5 min after the action;
/// all of it is checked right before the request leaves. A step that is too late is never sent later.
public struct GoodnightRuntime: Sendable {
    /// The lock's re-reads after its send. Fewer than a card's 10, as iOS gives an action about 30 s for
    /// everything.
    private static let confirmationAttempts = 3
    private static let confirmationInterval: TimeInterval = 2
    /// The garages, lights and alarm are read again until this long after the action (a door and an exit
    /// delay take a while),
    /// and at least `confirmationAttempts` times.
    private static let confirmUntil: TimeInterval = 25

    private let config: GoodnightConfig
    private let haConfig: HaConfig
    private let clock: GoodnightClock
    private let latest: @Sendable () -> GoodnightConfig
    private let ours: @Sendable () -> Bool
    private let client: HaClient
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    /// - Parameters:
    ///   - config: the settings the run starts with.
    ///   - clock: made when iOS started the action.
    ///   - latest: the settings now, for "Keep on" right before the lights are sent.
    ///   - ours: whether this is still the Goodnight going (`GoodnightAlert.covering`).
    ///   - willArm: called once the run is accepted, before its first command, if it has an alarm step:
    ///     anything else still arming the alarm must stop there.
    ///   - record: keeps a completed run for routine learning.
    public static func run(
        config: GoodnightConfig,
        haConfig: HaConfig,
        clock: GoodnightClock = GoodnightClock(),
        latest: (@Sendable () -> GoodnightConfig)? = nil,
        ours: @escaping @Sendable () -> Bool = { true },
        willArm: @Sendable () async -> Void = {},
        client: HaClient? = nil,
        calendar: Calendar = .current,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        record: @Sendable (ActionHistoryRecord, Date) -> Void = { ActionHistoryStore.record($0, now: $1) }
    ) async -> GoodnightResult {
        let runtime = GoodnightRuntime(config: config, haConfig: haConfig, clock: clock, latest: latest ?? { config }, ours: ours,
                                       client: client ?? HaClient(haConfig), sleep: sleep)
        let (result, switched) = await runtime.perform(calendar: calendar, willArm: willArm)
        if result.completed {
            let actionSet = config.actionSet(garageIDs: switched,
                                             lockID: runtime.lockID, alarmID: haConfig.entityId)
            record(ActionHistoryRecord(timestamp: clock.startedAt, entityIDs: actionSet, sourceKey: "goodnight"), clock.startedAt)
        }
        return result
    }

    /// The result, and the garages and lights it saw to.
    private func perform(calendar: Calendar, willArm: @Sendable () async -> Void) async -> (GoodnightResult, [String]) {
        let plan = planGoodnight(config: config, haConfig: haConfig, allLights: [],
                                 panelSupportsNight: await panelSupportsNight())
        guard clock.within(GoodnightClock.startLimit),
              goodnightActive(now: clock.now, startHour: config.startHour, endHour: config.endHour, calendar: calendar)
        else { return (notStarted(plan), []) }

        if plan.armMode != nil { await willArm() }
        var garages: [GarageStep] = []
        for id in plan.covers { if let step = await closeGarage(id) { garages.append(step) } }
        var lights = await turnOffLights()
        let lock = await secure(plan.lockId, action: LockAction.lock.rawValue)
        var alarm = await arm(plan.armMode)
        await confirm(&garages, &lights, &alarm)
        return (GoodnightResult(garages: garages.map { .init(name: $0.name, outcome: $0.outcome) },
                                lights: lights.outcome, lock: lock.outcome, alarm: alarm.outcome, arm: alarm.sent,
                                untoldLights: lights.untold), garages.map(\.id) + lights.ids)
    }

    private var lockID: String? { haConfig.lockId.hasPrefix("lock.") ? haConfig.lockId : nil }

    private func notStarted(_ plan: GoodnightPlan) -> GoodnightResult {
        GoodnightResult(garages: plan.covers.map { .init(name: doorFallbackName($0), outcome: .notDone) }, lights: .notDone,
                        lock: plan.lockId == nil ? .done : .notDone, alarm: plan.armMode == nil ? .done : .notDone)
    }

    /// False only when the panel was read and has no Night. Unread, Night stands: if Home Assistant
    /// then refuses it, that is a failure to report, never a quiet step down to Home.
    private func panelSupportsNight() async -> Bool {
        guard haConfig.entityId.hasPrefix("alarm_control_panel.") else { return false }
        guard let json = try? await client.stateJson(haConfig.entityId) else { return true }
        return AlarmState.fromJson(json)?.supportedFeatures.map { $0 & 4 != 0 } ?? false
    }

    // MARK: - Garages

    private struct GarageStep {
        let id: String
        let name: String
        /// `noAnswer` until a later reading finds it closed.
        var outcome: GoodnightOutcome
    }

    /// Closes one garage, only if a reading made now says it is open. nil: the cover isn't a garage, so
    /// it is left alone.
    private func closeGarage(_ id: String) async -> GarageStep? {
        let step = clock.step()
        // A failed read is the step's own result ("Couldn't read the garage"), so its error adds nothing.
        guard let json = asGarage(id, (try? await client.stateJson(id)) ?? "") else { return nil }
        let read = doorFromState(json)
        guard let door = read, door.id == id, !["unknown", "unavailable"].contains(door.state)
        else { return GarageStep(id: id, name: read?.name ?? doorFallbackName(id), outcome: .unread) }
        let readAt = clock.now
        step.preflight(ended: readAt)
        func ended(_ outcome: GoodnightOutcome) -> GarageStep { GarageStep(id: id, name: door.name, outcome: outcome) }
        if door.state == "closed" { return ended(.done) }
        if door.state == "closing" { return ended(.noAnswer) }      // on its way: only its end is missing
        guard let command = doorCommand(HaStateReading(entityID: id, json: json, checkedAt: readAt), entityID: id,
                                        action: DoorAction.close.rawValue, now: readAt) else { return ended(.notDone) }
        let sent = await send(step, id: id) { allowed in
            try await client.callService(domain: command.domain, service: command.service, entityId: id, isAuthorized: allowed)
        }
        return ended(sent.mayHaveArrived ? .noAnswer : .notDone)
    }

    /// The garage picked in Hearth is one even if Home Assistant doesn't call it a garage or gate: it
    /// reads as one here. nil: any other cover Home Assistant doesn't call one, like a blind.
    private func asGarage(_ id: String, _ json: String) -> String? {
        guard var row = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
              !isDoorEligibleObject(row) else { return json }
        var attributes = row["attributes"] as? [String: Any] ?? [:]
        let kind = attributes["device_class"] as? String
        guard haConfig.garageId == id || (kind == nil && garageSelectedID(haConfig) == id) else { return nil }
        attributes["device_class"] = "garage"
        row["attributes"] = attributes
        return (try? JSONSerialization.data(withJSONObject: row)).map { String(decoding: $0, as: UTF8.self) } ?? json
    }

    // MARK: - Lights

    private struct LightsStep {
        /// The lights named in the one call.
        var ids: [String] = []
        /// Those that were on before it.
        var wereOn: Set<String> = []
        /// `noAnswer` until a later reading shows them.
        var outcome: GoodnightOutcome
        /// Sent, and not yet seen off.
        var pending = false
        /// On before it, and unavailable since: Hearth can't tell.
        var untold: [String] = []
    }

    /// Turns off every single light but the kept ones, from a reading and settings taken now. One call
    /// names them all: light by light, a big home's last ones would go more than 5 s after the reading.
    private func turnOffLights() async -> LightsStep {
        let step = clock.step()
        guard let json = try? await client.allStatesJson(), let lights = try? GoodnightLights(statesJson: json)
        else { return LightsStep(outcome: .notDone) }
        step.preflight(ended: clock.now)
        let settings = latest()
        let kept = lights.keptOn(settings)
        // Lights not loaded yet, or a kept choice whose lamps Hearth can't tell: any light might be one
        // of them (QA-202).
        guard !lights.isStillLoading, kept.unknown.isEmpty else { return LightsStep(outcome: .notDone) }
        let ids = lightsToTurnOff(all: lights.ids, keepOn: kept.lights)
        guard !ids.isEmpty else { return LightsStep(outcome: .done) }
        // Home Assistant takes a comma-separated list of entities too.
        let sent = await send(step, id: "lights", unless: { latest().keepOnLights != settings.keepOnLights }) { allowed in
            try await client.callService(domain: "light", service: "turn_off", entityId: ids.joined(separator: ","), isAuthorized: allowed)
        }
        return LightsStep(ids: ids, wereOn: Self.on(ids, in: Self.states(json) ?? [:]), outcome: sent.mayHaveArrived ? .noAnswer : .notDone,
                          pending: sent.mayHaveArrived)
    }

    // MARK: - Lock and alarm

    private struct AlarmStep {
        /// `arming` or `noAnswer` until a later reading finds it armed as asked.
        var outcome: GoodnightOutcome
        var sent: GoodnightArm?
        var pending: Bool { sent != nil && outcome != .done }
    }

    /// Sends the one Arm. How it ends is read with the garages and lights, as an exit delay takes a while.
    private func arm(_ mode: GoodnightArmMode?) async -> AlarmStep {
        guard let mode else { return AlarmStep(outcome: .done) }
        let action: AlarmAction = mode == .home ? .armHome : .armNight
        let step = await secure(haConfig.entityId, action: action.rawValue, mode: mode, confirmationAttempts: 0)
        return AlarmStep(outcome: step.outcome, sent: step.sentAt.map {
            GoodnightArm(entityID: haConfig.entityId, target: action.target, sentAt: $0)
        })
    }

    /// Locks or arms `entityID` and reads it again `confirmationAttempts` times. nil: not set up, so not
    /// needed. `sentAt`: when its command left, if it may have arrived.
    private func secure(_ entityID: String?, action: String, mode: GoodnightArmMode? = nil,
                        confirmationAttempts: Int = Self.confirmationAttempts) async -> (outcome: GoodnightOutcome, sentAt: Date?) {
        guard let entityID else { return (.done, nil) }
        let step = clock.step()
        let seen = Noted<String>()
        let sent = Noted<Sent>()
        let sentAt = Noted<Date>()
        do {
            let result = try await executeAlarmAction(
                entityID: entityID, action: action, isCurrent: { true },
                read: {
                    let json = try await client.stateJson(entityID)
                    if sent.value == nil { step.preflight(ended: clock.now) }
                    return HaStateReading(entityID: entityID, json: json, checkedAt: clock.now)
                },
                send: { command in
                    let leaving = clock.now
                    let end = await send(step, id: entityID) { allowed in
                        try await client.callService(domain: command.domain, service: command.service,
                                                     entityId: command.entityID, isAuthorized: allowed)
                    }
                    sent.value = end
                    if end.mayHaveArrived { sentAt.value = leaving }
                    guard end.mayHaveArrived else { throw WidgetNotSent() }
                },
                observe: { seen.value = AlarmState.fromJson($0.json)?.state },
                wait: { try await sleep(Self.confirmationInterval) },
                confirmationAttempts: confirmationAttempts)
            switch result {
            case .confirmed: return (.done, sentAt.value)
            case .unconfirmed: return (.noAnswer, sentAt.value)
            case .rejected, .obsolete:
                if let mode, let left = GoodnightResult.alarmLeft(seen.value, wanted: mode) { return (left, nil) }
                // Already locking when read: nothing to send, and its end isn't known yet.
                return (seen.value == "locking" ? .noAnswer : .notDone, nil)
            }
        } catch {
            return (sent.value?.mayHaveArrived == true ? .noAnswer : .notDone, sentAt.value)
        }
    }

    // MARK: - Sending

    private enum Sent {
        case accepted, refused, notSent, unknown
        var mayHaveArrived: Bool { self == .accepted || self == .unknown }
    }

    /// A value a `@Sendable` closure leaves for the step that made it.
    private final class Noted<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: Value?
        var value: Value? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    /// The one way a command leaves: `call` asks `allowed` right before its request goes.
    private func send(_ step: WidgetDispatchClock, id: String, unless changed: @escaping @Sendable () -> Bool = { false },
                      _ call: (_ allowed: @escaping @Sendable () -> Bool) async throws -> Void) async -> Sent {
        let left = Noted<Bool>()
        do {
            try await call { [clock] in
                // The clocks last: the checks before them read files, which can take time.
                guard ours(), !changed(), clock.within(GoodnightClock.runLimit), step.inTime(id: id) else { return false }
                left.value = true
                return true
            }
            return .accepted
        } catch {
            guard left.value == true else { return .notSent }
            if case .refused = widgetSendFailure(error) { return .refused }
            return .unknown
        }
    }

    // MARK: - Confirming

    /// Reads the house until the garages are closed, the lights off and the alarm armed, or the time is up.
    private func confirm(_ garages: inout [GarageStep], _ lights: inout LightsStep, _ alarm: inout AlarmStep) async {
        var attempts = 0
        while garages.contains(where: { $0.outcome == .noAnswer }) || lights.pending || alarm.pending {
            guard attempts < Self.confirmationAttempts || clock.within(Self.confirmUntil), ours() else { return }
            if attempts > 0 { do { try await sleep(Self.confirmationInterval) } catch { return } }
            attempts += 1
            if alarm.pending { await confirmAlarm(&alarm) }
            guard garages.contains(where: { $0.outcome == .noAnswer }) || lights.pending,
                  // A failed read is no answer yet; the next one may do.
                  let json = try? await client.allStatesJson() else { continue }
            guard let states = Self.states(json) else { continue }
            garages = garages.map { garage in
                var garage = garage
                if garage.outcome == .noAnswer, states[garage.id] == "closed" { garage.outcome = .done }
                return garage
            }
            guard lights.pending else { continue }
            // One that was on must read off: a missing one is no answer, an unavailable one can't be told.
            let on = Self.on(lights.ids, in: states)
            let missing = lights.wereOn.filter { states[$0] == nil }
            lights.untold = lights.wereOn.filter { ["unavailable", "unknown"].contains(states[$0]) }.sorted()
            lights.pending = !on.isEmpty || !missing.isEmpty || !lights.untold.isEmpty
            lights.outcome = on.isEmpty ? (missing.isEmpty ? .done : .noAnswer)
                : on.isSuperset(of: lights.wereOn) ? .notDone : .partly
        }
    }

    /// One more look at the alarm after its Arm, never another Arm. A failed or empty read changes nothing.
    private func confirmAlarm(_ alarm: inout AlarmStep) async {
        guard let sent = alarm.sent, let json = try? await client.stateJson(sent.entityID),
              let state = AlarmState.fromJson(json), state.entityID == sent.entityID,
              !["unknown", "unavailable"].contains(state.state) else { return }
        alarm.outcome = state.state == sent.target ? .done : state.state == "arming" ? .arming
            : GoodnightResult.armedOther(state.state, asked: sent.target).map { .armedOther($0) } ?? .noAnswer
        if state.state == "arming" { alarm.sent?.exitDelay = goodnightExitDelay(json) }
    }

    private static func on(_ ids: [String], in states: [String: String]) -> Set<String> {
        Set(ids.filter { states[$0] == "on" })
    }

    /// Each entity's state in `GET /api/states`. nil: not a list of states.
    private static func states(_ json: String) -> [String: String]? {
        guard let rows = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [[String: Any]] else { return nil }
        return Dictionary(rows.compactMap { row in
            (row["entity_id"] as? String).flatMap { id in (row["state"] as? String).map { (id, $0) } }
        }, uniquingKeysWith: { first, _ in first })
    }
}
