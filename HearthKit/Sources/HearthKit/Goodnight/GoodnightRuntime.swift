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
    private let commanded: @Sendable (_ entityID: String, _ since: Date) throws -> PersonCommand?
    private let arms: HaStateStore?
    private let open: @Sendable ([String]) async -> Void
    private let watch: GoodnightGarageWatch
    private let client: HaClient
    private let sleep: @Sendable (TimeInterval) async throws -> Void

    /// - Parameters:
    ///   - config: the settings the run starts with.
    ///   - clock: made when iOS started the action.
    ///   - latest: the settings now, for "Keep on" right before the lights are sent.
    ///   - ours: whether this is still the Goodnight going (`GoodnightAlert.covering`).
    ///   - commanded: the command a person gave a device since then (`HaStateStore.personCommand`). It wins:
    ///     Goodnight sends that device nothing more. It throws when that can't be told: nothing is sent then.
    ///   - arms: where the Arm is kept while it is on its way, for a Disarm that comes meanwhile.
    ///   - open: told the names of the steps still open each time one is seen done (`steps`).
    ///   - watch: told of each garage before its Close is sent (`GoodnightGarageCheck`).
    ///   - willArm: called once the run is accepted, before its first command, if it has an alarm step:
    ///     anything else still arming the alarm must stop there.
    ///   - willLock: the same for its lock step: an earlier Lock's alert gives way to Goodnight's notice.
    ///   - record: keeps a completed run for routine learning.
    public static func run(
        config: GoodnightConfig,
        haConfig: HaConfig,
        clock: GoodnightClock = GoodnightClock(),
        latest: (@Sendable () -> GoodnightConfig)? = nil,
        ours: @escaping @Sendable () -> Bool = { true },
        commanded: @escaping @Sendable (_ entityID: String, _ since: Date) throws -> PersonCommand? = { _, _ in nil },
        arms: HaStateStore? = nil,
        open: @escaping @Sendable ([String]) async -> Void = { _ in },
        watch: GoodnightGarageWatch = GoodnightGarageWatch(),
        willArm: @Sendable () async -> Void = {},
        willLock: @Sendable () async -> Void = {},
        client: HaClient? = nil,
        calendar: Calendar = .current,
        sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) },
        record: @Sendable (ActionHistoryRecord, Date) -> Void = { ActionHistoryStore.record($0, now: $1) }
    ) async -> GoodnightResult {
        let runtime = GoodnightRuntime(config: config, haConfig: haConfig, clock: clock, latest: latest ?? { config }, ours: ours, commanded: commanded,
                                       arms: arms, open: open, watch: watch, client: client ?? HaClient(haConfig), sleep: sleep)
        let (result, switched) = await runtime.perform(calendar: calendar, willArm: willArm, willLock: willLock)
        if result.completed {
            let actionSet = config.actionSet(garageIDs: switched,
                                             lockID: runtime.lockID, alarmID: haConfig.entityId)
            record(ActionHistoryRecord(timestamp: clock.startedAt, entityIDs: actionSet, sourceKey: "goodnight"), clock.startedAt)
        }
        return result
    }

    /// The result, and the garages and lights it saw to.
    private func perform(calendar: Calendar, willArm: @Sendable () async -> Void,
                         willLock: @Sendable () async -> Void) async -> (GoodnightResult, [String]) {
        let start = await startReading()
        let plan = planGoodnight(config: config, haConfig: haConfig, allLights: [], panelSupportsNight: start.panelSupportsNight)
        guard clock.within(GoodnightClock.startLimit),
              goodnightActive(now: clock.now, startHour: config.startHour, endHour: config.endHour, calendar: calendar)
        else { return (notStarted(plan), []) }

        // Not over a Disarm tapped since: that one is still to be told (QA-224).
        if plan.armMode != nil, left(haConfig.entityId) == nil { await willArm() }
        if plan.lockId != nil { await willLock() }
        var garages: [GarageStep] = []
        var steps = Steps(plan, lockName: lockName)
        var told = steps.open
        func untold() -> [String]? {
            guard steps.open != told else { return nil }
            told = steps.open
            return told
        }
        func tell() async { if let names = untold() { await open(names) } }
        /// A garage that isn't on its way any more is this run's to tell again.
        func unwatch() async {
            let over = garages.filter { $0.watched && ![.noAnswer, .closing, .stillOpen].contains($0.outcome) }.map(\.id)
            guard !over.isEmpty else { return }
            for index in garages.indices where over.contains(garages[index].id) { garages[index].watched = false; steps.watched.remove(garages[index].id) }
            await tell()
            for id in over { await watch.ended(id, garages.first { $0.id == id }?.since, clock.now) }
        }
        for id in plan.covers {
            let step = await closeGarage(id, start)
            if let step { garages.append(step) }
            if step?.watched == true { steps.watched.insert(id) }
            steps.covers[id] = step.flatMap { $0.untypedOpen ? nil : $0 }.map { ($0.name, $0.hasOwnName, $0.outcome) }
            await tell()
        }
        var lights = await turnOffLights()
        let lock = await secure(plan.lockId, action: LockAction.lock.rawValue, start)
        steps.lock = lock.outcome
        // Goes to iOS while the doors and the panel are read: only the Arm itself waits for it (QA-407).
        let beforeArm = Task { [open, names = untold()] in if let names { await open(names) } }
        var doors = GoodnightDoors(haConfig: haConfig, covers: plan.covers, lockedID: lock.outcome == .done ? plan.lockId : nil,
                                   lockName: lockName, names: start.names)
        // Its failure is only said: the Arm is sent whatever it finds.
        if !doors.isEmpty { doors.look(await readDoors(), closed: Self.closed(garages)) }
        var alarm = await arm(plan.armMode, start, after: beforeArm)
        await beforeArm.value       // no Arm went: the next notice still comes after it
        steps.alarm = alarm.outcome
        await tell()
        await confirm(&garages, &lights, &alarm, &doors) { garages, alarm in
            for garage in garages where garage.outcome == .done && steps.watched.remove(garage.id) != nil {
                await watch.ended(garage.id, garage.since, clock.now)
            }
            for garage in garages where !garage.untypedOpen { steps.covers[garage.id] = (garage.name, garage.hasOwnName, garage.outcome) }
            steps.alarm = alarm.outcome
            await tell()
        }
        await unwatch()
        if let mode = plan.armMode { await readAfterDisarm(&alarm, mode, start) }
        steps.alarm = alarm.outcome
        await tell()
        let openCovers = garages.filter(\.untypedOpen).map(\.name)
        garages = garages.filter { !$0.untypedOpen }
        return (GoodnightResult(garages: garages.map { .init(name: $0.name, outcome: $0.outcome, hasOwnName: $0.hasOwnName, watched: $0.watched) },
                                lights: lights.outcome, lock: lock.outcome, alarm: alarm.outcome, arm: alarm.theirs ? nil : alarm.sent,
                                keptWentOff: lights.wentOff.map(\.name), untoldLights: lights.untold, rememberedLights: lights.remembered,
                                openCovers: openCovers, doorNotes: doors.notes, tapsLost: tapsLost(plan),
                                lockName: lockName), garages.map(\.id) + lights.ids)
    }

    /// The Arm waits no longer than this for the doors, which only change the words.
    private static let doorsLimit = Duration.seconds(3)

    /// nil: failed, or not there in time.
    private func readDoors() async -> String? {
        let json = Noted<String>()
        await waitAtMost(Self.doorsLimit) { [client] in json.value = try? await client.allStatesJson() }
        return json.value
    }

    /// The run's doors and alarm, by the names its notification uses. The lights aren't in it.
    private struct Steps {
        let order: [String]
        /// A cover that proves not to be a garage goes.
        var covers: [String: (name: String, hasOwnName: Bool, outcome: GoodnightOutcome)]
        var lock: GoodnightOutcome
        var alarm: GoodnightOutcome
        /// These garages have a notice of their own.
        var watched: Set<String> = []
        let lockName: String

        init(_ plan: GoodnightPlan, lockName: String) {
            order = plan.covers
            covers = Dictionary(uniqueKeysWithValues: plan.covers.map { ($0, (doorFallbackName($0), false, .notDone)) })
            lock = plan.lockId == nil ? .done : .notDone
            alarm = plan.armMode == nil ? .done : .notDone
            self.lockName = lockName
        }

        var open: [String] {
            order.filter { !watched.contains($0) }.compactMap { covers[$0] }.filter { $0.outcome != .done }.map { covers.count > 1 || $0.hasOwnName ? $0.name : "the garage" }
                + (lock == .done ? [] : [lockName]) + (alarm == .done ? [] : [GoodnightNotice.alarm])
        }
    }

    /// The names of all the steps a run with these settings starts with, for the notification scheduled
    /// before anything is read.
    public static func steps(config: GoodnightConfig, haConfig: HaConfig) -> [String] {
        Steps(planGoodnight(config: config, haConfig: haConfig, allLights: [], panelSupportsNight: true), lockName: lockName(haConfig)).open
    }

    private var lockID: String? { haConfig.lockId.hasPrefix("lock.") ? haConfig.lockId : nil }

    private var lockName: String { Self.lockName(haConfig) }
    private static func lockName(_ haConfig: HaConfig) -> String {
        let name = haConfig.lockName.trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? doorFallbackName(haConfig.lockId) : name
    }

    /// The person's command during this run that asks for the opposite of what Goodnight wants. One that
    /// can't be read isn't one: `send` then stops the step.
    private func left(_ entityID: String) -> GoodnightLeft? {
        (try? commanded(entityID, clock.startedAt)).flatMap { $0 }.flatMap(GoodnightLeft.init)
    }

    /// The person's commands during this run can't be read.
    private func tapsLost(_ plan: GoodnightPlan) -> Bool {
        let devices = plan.covers + [plan.lockId, plan.armMode == nil ? nil : haConfig.entityId].compactMap { $0 }
        do { for id in devices { _ = try commanded(id, clock.startedAt) } } catch { return true }
        return false
    }

    private func notStarted(_ plan: GoodnightPlan) -> GoodnightResult {
        GoodnightResult(garages: plan.covers.map { .init(name: doorFallbackName($0), outcome: .notDone) }, lights: .notDone,
                        lock: plan.lockId == nil ? .done : .notDone, alarm: plan.armMode == nil ? .done : .notDone)
    }

    // MARK: - The start

    private struct Start {
        var panelSupportsNight = true
        /// Shut, locked or armed when the run began. Found otherwise at its step, someone changed it since,
        /// and the step isn't sent (F-61b). Empty when it couldn't be read: each step's own reading decides.
        var secured: Set<String> = []
        /// The alarm was off.
        var panelOff = false
        /// The doors' own names, for one that has none later.
        var names: [String: String] = [:]
    }

    /// One request for all of it, in place of the panel's own: the first step waits no longer than before.
    private func startReading() async -> Start {
        let panel = haConfig.entityId.hasPrefix("alarm_control_panel.") ? haConfig.entityId : nil
        guard panel != nil || lockID != nil || !goodnightCovers(haConfig).isEmpty else { return Start() }
        if let json = try? await client.allStatesJson(), let states = Self.states(json) {
            let secured = states.filter { id, state in
                switch state {
                case "closed": id.hasPrefix("cover.")
                case "locked": id.hasPrefix("lock.")
                default: state.hasPrefix("armed_") && id == panel
                }
            }
            return Start(panelSupportsNight: Self.mayHaveNight(panel.flatMap { Self.row($0, in: json) }), secured: Set(secured.keys),
                         panelOff: panel.flatMap { states[$0] } == "disarmed", names: GoodnightDoors.names(json))
        }
        guard let panel else { return Start() }
        return Start(panelSupportsNight: Self.mayHaveNight(try? await client.stateJson(panel)))
    }

    /// False only when a reading says which modes the panel has, and Night isn't one. Missing, unavailable
    /// (as after a restart) or without its modes, Night stands: the arm step's own reading then sends it or
    /// the step fails, never a quiet step down to Home.
    private static func mayHaveNight(_ json: String?) -> Bool {
        guard let panel = json.flatMap(AlarmState.fromJson), !["unavailable", "unknown"].contains(panel.state),
              let modes = panel.supportedFeatures else { return true }
        return modes & 4 != 0
    }

    // MARK: - Garages

    private struct GarageStep {
        let id: String
        let name: String
        var hasOwnName = false
        /// `noAnswer` until a later reading finds it closed.
        var outcome: GoodnightOutcome
        /// Not a garage as far as Home Assistant says, and open: only named.
        var untypedOpen = false
        /// The same, but closing: named if it doesn't end closed.
        var untyped = false
        /// This run's Close may have arrived, so nobody can say it was left alone.
        var sent = false
        /// Home Assistant took it. Not known, an open garage may only not have heard of it yet.
        var accepted = false
        /// When its request left, on the run's clock.
        var sentAge: TimeInterval = 0
        /// As the last reading after it says. nil: that one failed, or there was none.
        var shown: String?
        /// Its end is told by a notice of its own (`GoodnightGarageCheck`).
        var watched = false
        var since: Date?
        /// When that reading was asked for.
        var shownAge: TimeInterval = 0
        /// The card says that a garage didn't close only after this long: a slow door may still be moving before.
        var isLate: Bool { shownAge - sentAge >= WidgetProgressAction.garageClose.timing.deadline }
    }

    /// Closes one garage, only if a reading made now says it is open. nil: the cover isn't a garage, so
    /// it is left alone.
    private func closeGarage(_ id: String, _ start: Start) async -> GarageStep? {
        let step = clock.step()
        // A failed read is the step's own result ("Couldn't read the garage"), so its error adds nothing.
        let reply = (try? await client.stateJson(id)) ?? ""
        guard let json = asGarage(id, reply) else { return Self.untyped(id, reply) }
        let read = doorFromState(json)
        guard let door = read, door.id == id, !["unknown", "unavailable"].contains(door.state)
        else { return GarageStep(id: id, name: read?.name ?? doorFallbackName(id), outcome: .unread) }
        let hasOwnName = Self.hasOwnName(json)
        let readAt = clock.now
        step.preflight(ended: readAt)
        func ended(_ outcome: GoodnightOutcome) -> GarageStep { GarageStep(id: id, name: door.name, hasOwnName: hasOwnName, outcome: outcome) }
        if let left = left(id) { return ended(.left(left)) }
        if door.state == "closed" {
            await watch.ended(id, nil, clock.now)       // also for the Goodnight before this one
            return ended(.done)
        }
        if ["open", "opening"].contains(door.state), start.secured.contains(id) { return ended(.left(.openedSince)) }
        if door.state == "closing" {       // on its way: only its end is missing
            var garage = ended(.noAnswer)
            garage.since = clock.now
            garage.watched = await watch.began(id, garage.since ?? clock.now)
            return garage
        }
        guard let command = doorCommand(HaStateReading(entityID: id, json: json, checkedAt: readAt), entityID: id,
                                        action: DoorAction.close.rawValue, now: readAt) else { return ended(.notDone) }
        let since = clock.now, watched = await watch.began(id, since)
        let leftAge = Noted<TimeInterval>()
        let sent = await send(step, id: id, device: id) { [clock] allowed in
            try await client.callService(domain: command.domain, service: command.service, entityId: id, isAuthorized: {
                guard allowed() else { return false }
                leftAge.value = clock.age
                return true
            })
        }
        if !sent.ours { await watch.ended(id, since, clock.now) }
        if !sent.ours, let left = left(id) { return ended(.left(left)) }
        var garage = ended(sent.mayHaveArrived ? .noAnswer : .notDone)
        (garage.watched, garage.since) = (watched && sent.ours, since)
        garage.sent = sent.ours
        garage.accepted = sent == .accepted
        garage.sentAge = leftAge.value ?? clock.age
        return garage
    }

    private static func closed(_ garages: [GarageStep]) -> [String] {
        garages.filter { $0.outcome == .done && !$0.untypedOpen }.map(\.id)
    }

    private static func hasOwnName(_ json: String) -> Bool {
        let row = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
        return ((row?["attributes"] as? [String: Any])?["friendly_name"] as? String)?.isEmpty == false
    }

    /// A picked cover Home Assistant gives no type: it may be a garage, so it is named if it is open, and
    /// a step not done if it can't be read. One already closing has only its end missing. nil: closed, or one of another type.
    private static func untyped(_ id: String, _ json: String) -> GarageStep? {
        let row = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
        let attributes = row?["attributes"] as? [String: Any]
        guard attributes?["device_class"] as? String == nil else { return nil }
        // Always by name: "the garage" is another one.
        var step = GarageStep(id: id, name: attributes?["friendly_name"] as? String ?? doorFallbackName(id), hasOwnName: true, outcome: .unread)
        switch row?["state"] as? String {
        case "closed": return nil
        case "closing": (step.outcome, step.untyped) = (.noAnswer, true)
        case "open", "opening": (step.outcome, step.untypedOpen) = (.done, true)
        default: break
        }
        return step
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
        /// The kept lights that were on, and those of them a later reading shows off.
        var kept: [(id: String, name: String)] = []
        var wentOff: [(id: String, name: String)] = []
        /// Lights Home Assistant only remembers for now.
        var remembered: [String] = []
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
        let remembered = lights.untold(keeping: kept.lights)
        guard !ids.isEmpty else { return LightsStep(outcome: .done, remembered: remembered) }
        let states = Self.states(json) ?? [:]
        // Home Assistant takes a comma-separated list of entities too.
        let sent = await send(step, id: "lights", unless: { latest().keepOnLights != settings.keepOnLights }) { allowed in
            try await client.callService(domain: "light", service: "turn_off", entityId: ids.joined(separator: ","), isAuthorized: allowed)
        }
        return LightsStep(ids: ids, wereOn: Self.on(ids, in: states), outcome: sent.mayHaveArrived ? .noAnswer : .notDone,
                          pending: sent.mayHaveArrived,
                          kept: kept.lights.filter { states[$0] == "on" }.map { ($0, lights.shownName($0)) }, remembered: remembered)
    }

    // MARK: - Lock and alarm

    private struct AlarmStep {
        /// `arming`, `alreadyArming` or `noAnswer` until a later reading finds it armed as asked.
        var outcome: GoodnightOutcome
        /// The Arm to read on for: this run's, or the one found arming.
        var sent: GoodnightArm?
        /// Armed from Hearth by the person, which has its own answer: its end is read, but not watched
        /// after the run.
        var theirs = false
        /// It was arming already: not by this run's Arm.
        var found = false
        /// As last read for it.
        var shown: String?
        var pending: Bool { sent != nil && outcome != .done }
    }

    /// Sends the one Arm, once `notice` is done. How it ends is read with the garages and lights, as an exit delay takes a while.
    private func arm(_ mode: GoodnightArmMode?, _ start: Start, after notice: Task<Void, Never>) async -> AlarmStep {
        guard let mode else { return AlarmStep(outcome: .done) }
        let action: AlarmAction = mode == .home ? .armHome : .armNight
        var step = await secure(haConfig.entityId, action: action.rawValue, start, mode: mode, confirmationAttempts: 0, after: notice)
        if step.refused { step = await afterRefusal(mode, target: action.target) }
        var alarm = AlarmStep(outcome: step.outcome, sent: step.sentAt.map {
            GoodnightArm(entityID: haConfig.entityId, target: action.target, sentAt: $0)
        }, theirs: step.theirs)
        // Someone else's Arm, found in its exit delay: watched like this run's own. Not `pending`: that is an
        // alarm about to go off.
        guard step.seen == "arming" else { return alarm }
        alarm.found = true
        alarm.sent = GoodnightArm(entityID: haConfig.entityId, target: action.target, sentAt: clock.now)
        alarm.theirs = armedFromHearth()
        return alarm
    }

    /// The panel refused the Arm: it may have been armed a moment before. Its state decides, read a few
    /// times as Home Assistant can be behind; the Arm isn't sent again.
    private func afterRefusal(_ mode: GoodnightArmMode, target: String) async -> Secured {
        var step = Secured(outcome: .noAnswer)
        for attempt in 0..<Self.confirmationAttempts {
            if attempt > 0 { do { try await sleep(Self.confirmationInterval) } catch { break } }
            guard let json = try? await client.stateJson(haConfig.entityId), let state = AlarmState.fromJson(json),
                  state.entityID == haConfig.entityId, !["unknown", "unavailable"].contains(state.state) else { continue }
            if state.state == target { return Secured(outcome: .done) }
            if let left = GoodnightResult.alarmLeft(state.state, wanted: mode) { return Secured(outcome: left, seen: state.state) }
            step.outcome = left(haConfig.entityId).map { .left($0) } ?? .notDone
        }
        return step
    }

    /// The person's last command to the panel was an Arm, recent enough to be the one arming now.
    private func armedFromHearth() -> Bool {
        let since = clock.now.addingTimeInterval(-GoodnightArmCheck.tellsFor)
        guard let last = (try? commanded(haConfig.entityId, since)).flatMap({ $0 }) else { return false }
        return last.action != AlarmAction.disarm.rawValue
    }

    /// How a lock or arm step ended.
    private struct Secured {
        var outcome: GoodnightOutcome
        /// When its command left, if it may have arrived.
        var sentAt: Date?
        /// It was the person's command.
        var theirs = false
        /// Home Assistant refused the command.
        var refused = false
        /// The state that kept the alarm from being armed.
        var seen: String?
    }

    /// Locks or arms `entityID` and reads it again `confirmationAttempts` times. nil: not set up, so not
    /// needed. `notice`: the command leaves only after it.
    private func secure(_ entityID: String?, action: String, _ start: Start, mode: GoodnightArmMode? = nil,
                        confirmationAttempts: Int = Self.confirmationAttempts, after notice: Task<Void, Never>? = nil) async -> Secured {
        guard let entityID else { return Secured(outcome: .done) }
        if let left = left(entityID) { return Secured(outcome: .left(left)) }
        let step = clock.step()
        let seen = Noted<String>()
        let sent = Noted<Sent>()
        let sentAt = Noted<Date>()
        let arming = arms.flatMap { arms in AlarmAction(rawValue: action).map { (arms: arms, target: $0.target) } }
        // Its state now, if it was secured when the run began and isn't any more.
        @Sendable func undoneSince() -> GoodnightLeft? {
            guard start.secured.contains(entityID) else { return nil }
            switch seen.value {
            case "disarmed", "disarming": return .disarmedSince
            case "unlocked", "unlocking", "open", "opening": return .unlockedSince
            default: return nil
            }
        }
        do {
            let result = try await executeAlarmAction(
                entityID: entityID, action: action, isCurrent: { true },
                read: {
                    let json = try await client.stateJson(entityID)
                    if sent.value == nil { step.preflight(ended: clock.now) }
                    return HaStateReading(entityID: entityID, json: json, checkedAt: clock.now)
                },
                send: { command in
                    await notice?.value
                    guard undoneSince() == nil else { throw WidgetNotSent() }
                    let leaving = clock.now
                    let end = await send(step, id: entityID, device: entityID, arming: arming) { allowed in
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
            case .confirmed: return Secured(outcome: .done, sentAt: sentAt.value, theirs: sent.value == .theirs)
            case .unconfirmed, .refusedUnconfirmed:   // a 401 may come after it started (QA-193)
                if let left = left(entityID) {
                    if sent.value?.ours != true { return Secured(outcome: .left(left)) }
                    // Theirs came after this run's Lock: the last reading says how the door is.
                    if mode == nil, ["unlocked", "unlocking"].contains(seen.value) { return Secured(outcome: .notDone) }
                }
                return Secured(outcome: .noAnswer, sentAt: sentAt.value, theirs: sent.value == .theirs)
            case .rejected, .obsolete, .refusedLeft:
                if let left = undoneSince() { return Secured(outcome: .left(left)) }
                if let mode, let left = GoodnightResult.alarmLeft(seen.value, wanted: mode) { return Secured(outcome: left, seen: seen.value) }
                // Already locking when read: nothing to send, and its end isn't known yet.
                return Secured(outcome: seen.value == "locking" ? .noAnswer : .notDone)
            }
        } catch {
            if sent.value?.ours != true, let left = left(entityID) ?? (sent.value == nil ? undoneSince() : nil) { return Secured(outcome: .left(left)) }
            return Secured(outcome: sent.value?.mayHaveArrived == true ? .noAnswer : .notDone, sentAt: sentAt.value,
                           theirs: sent.value == .theirs, refused: sent.value == .refused)
        }
    }

    // MARK: - Sending

    private enum Sent {
        /// `theirs`: not sent, as the person gave the device a newer command.
        case accepted, refused, notSent, unknown, theirs
        /// Something may be on its way, so the next readings say how it ends.
        var mayHaveArrived: Bool { ours || self == .theirs }
        /// This run's own request may have arrived: only a reading says how the device is.
        var ours: Bool { [.accepted, .unknown].contains(self) }
        var arm: HearthArm.Ending? {
            switch self {
            case .accepted: .accepted
            case .refused: .refused
            case .unknown: .unknown
            case .notSent, .theirs: nil
            }
        }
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

    /// The one way a command leaves: `call` asks `allowed` right before its request goes. `arming` keeps an Arm.
    private func send(_ step: WidgetDispatchClock, id: String, device: String? = nil, arming: (arms: HaStateStore, target: String)? = nil, unless changed: @escaping @Sendable () -> Bool = { false },
                      _ call: (_ allowed: @escaping @Sendable () -> Bool) async throws -> Void) async -> Sent {
        let left = Noted<Bool>(), theirs = Noted<Bool>(), arm = UUID().uuidString
        func ended(_ end: Sent) -> Sent {
            // Not written, it counts as on its way until its time is up.
            do { try arming?.arms.endHearthArm(arm, end.arm) } catch { GoodnightAlert.log(error) }
            return end
        }
        do {
            try await call { [clock, commanded, ours] in
                // The clocks last: the checks before them read files, which can take time.
                guard ours(), !changed() else { return false }
                if let device {
                    do { theirs.value = try commanded(device, clock.startedAt) != nil } catch { return false }
                    guard theirs.value != true else { return false }
                    if let arming {
                        do { theirs.value = try !arming.arms.claimHearthArm(arm, entityID: device, target: arming.target, since: clock.startedAt, now: clock.now) } catch { return false }
                        guard theirs.value != true else { return false }
                    }
                }
                guard clock.within(GoodnightClock.runLimit), step.inTime(id: id) else { return false }
                left.value = true
                return true
            }
            return ended(.accepted)
        } catch {
            guard left.value == true else { return ended(theirs.value == true ? .theirs : .notSent) }
            // Home Assistant can answer 401 after it began (QA-193): only a reading says.
            if haAnswered401(error) { return ended(.unknown) }
            if case .refused = widgetSendFailure(error) { return ended(.refused) }
            return ended(.unknown)
        }
    }

    // MARK: - Confirming

    /// Reads the house until the garages are closed, the lights off and the alarm armed, or the time is up.
    private func confirm(_ garages: inout [GarageStep], _ lights: inout LightsStep, _ alarm: inout AlarmStep, _ doors: inout GoodnightDoors,
                         seen: ([GarageStep], AlarmStep) async -> Void) async {
        await read(&garages, &lights, &alarm, &doors, seen: seen)
        // Not closed by the end: the last reading says how it is (QA-302).
        garages = garages.map { garage in
            guard garage.outcome == .noAnswer else { return garage }
            var garage = garage
            switch garage.shown {
            case "closing": garage.outcome = .closing
            case "open" where garage.untyped, "opening" where garage.untyped: (garage.outcome, garage.untypedOpen) = (.done, true)
            // Opened by the person after this run's Close.
            case "open", "opening": if garage.sent, left(garage.id) != nil { garage.outcome = .notDone } else if garage.accepted { garage.outcome = garage.isLate ? .didntClose : .stillOpen }
            default: break
            }
            return garage
        }
    }

    private func read(_ garages: inout [GarageStep], _ lights: inout LightsStep, _ alarm: inout AlarmStep, _ doors: inout GoodnightDoors,
                      seen: ([GarageStep], AlarmStep) async -> Void) async {
        var attempts = 0
        // What a garage read before a failed reading, or before the run was stopped, isn't how it ended.
        func forget() { garages = garages.map { var garage = $0; garage.shown = nil; return garage } }
        while garages.contains(where: { $0.outcome == .noAnswer }) || lights.pending || alarm.pending {
            guard attempts < Self.confirmationAttempts || clock.within(Self.confirmUntil) else { return }
            guard ours() else { return forget() }
            if attempts > 0 { do { try await sleep(Self.confirmationInterval) } catch { return forget() } }
            attempts += 1
            if alarm.pending {
                await confirmAlarm(&alarm)
                await seen(garages, alarm)
            }
            guard garages.contains(where: { $0.outcome == .noAnswer }) || lights.pending else { continue }
            let asked = clock.age
            // A failed read is no answer yet; the next one may do.
            guard let json = try? await client.allStatesJson(), let states = Self.states(json) else { forget(); continue }
            garages = garages.map { garage in
                var garage = garage
                (garage.shown, garage.shownAge) = (states[garage.id], asked)
                if garage.outcome == .noAnswer, states[garage.id] == "closed" { garage.outcome = .done }
                else if garage.outcome == .noAnswer, !garage.sent, let left = left(garage.id) { garage.outcome = .left(left) }
                return garage
            }
            // A garage's own sensor says open until the garage is closed: the newest reading counts.
            doors.look(json, closed: Self.closed(garages))
            await seen(garages, alarm)
            lights.wentOff = lights.kept.filter { states[$0.id] == "off" }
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

    /// The person tapped Disarm during the run, and how that ended isn't read yet: how the alarm is now is the
    /// answer. Without it, one found armed would count as done, and one left alone as disarmed, also when their
    /// Disarm failed. Still on or not readable, it is kept as an Arm to watch, so that is told.
    private func readAfterDisarm(_ alarm: inout AlarmStep, _ mode: GoodnightArmMode, _ start: Start) async {
        guard left(haConfig.entityId) != nil else { return }
        alarm.theirs = false        // their Disarm is newer than their Arm
        guard !alarm.pending || alarm.found else { return }     // `read` went on until its time was up
        var last = alarm
        if last.sent == nil {
            last.sent = GoodnightArm(entityID: haConfig.entityId, target: (mode == .home ? AlarmAction.armHome : .armNight).target, sentAt: clock.now)
            last.found = true
        }
        for attempt in 0..<Self.confirmationAttempts {      // the card may be just about to send it
            if attempt > 0 {
                guard clock.within(Self.confirmUntil), ours() else { break }
                do { try await sleep(Self.confirmationInterval) } catch { break }
            }
            await confirmAlarm(&last)
            if last.outcome == .armedOther(GoodnightResult.isNotArmed) { break }
        }
        switch (alarm.outcome, last.outcome) {
        case (.left, .armedOther(GoodnightResult.isNotArmed)): return       // off, and nothing was sent
        case (_, .noAnswer) where last.shown == "triggered" && alarm.sent == nil:
            last.outcome = GoodnightResult.alarmLeft("triggered", wanted: mode) ?? .noAnswer
        case (.left, .noAnswer) where start.panelOff: return
        default: break
        }
        alarm = last
    }

    /// One more look at the alarm after its Arm, never another Arm. A failed or empty read changes nothing.
    private func confirmAlarm(_ alarm: inout AlarmStep) async {
        let asked = clock.now
        guard let sent = alarm.sent, let json = try? await client.stateJson(sent.entityID),
              let state = AlarmState.fromJson(json), state.entityID == sent.entityID,
              !["unknown", "unavailable"].contains(state.state) else {
            // Read on before, it may be off by now: the person disarmed it.
            if left(haConfig.entityId) != nil, alarm.outcome != .armedOther(GoodnightResult.isNotArmed) { alarm.outcome = .noAnswer }
            alarm.shown = nil
            return
        }
        alarm.shown = state.state
        if GoodnightDisarm.isOn(state.state) { alarm.sent?.seenOn = .init(state: state.state, at: asked) }
        if state.state == "disarmed", alarm.found || left(sent.entityID) != nil {     // disarmed after the Arm
            // Not once seen on, the panel may only be behind: then this says nothing yet.
            let behind = !alarm.found && alarm.sent?.seenOn == nil && asked < sent.sentAt.addingTimeInterval(HearthArm.mayLandFor)
            alarm.outcome = behind ? .noAnswer : .armedOther(GoodnightResult.isNotArmed)
            if !behind, !alarm.found { alarm.sent?.seenOff = asked }
            return
        }
        if state.state == sent.target, left(sent.entityID) != nil {      // the person's Disarm hasn't worked, or not yet
            alarm.outcome = .armedOther(GoodnightResult.stillArmed)
            return
        }
        alarm.outcome = state.state == sent.target ? .done
            : state.state == "arming" ? (alarm.theirs || alarm.found ? .alreadyArming : .arming)
            : GoodnightResult.armedOther(state.state, asked: sent.target).map { .armedOther($0) } ?? .noAnswer
        if state.state == "arming" { alarm.sent?.exitDelay = goodnightExitDelay(json) }
    }

    private static func on(_ ids: [String], in states: [String: String]) -> Set<String> {
        Set(ids.filter { states[$0] == "on" })
    }

    /// One entity of `GET /api/states`, as its own request would answer.
    private static func row(_ id: String, in json: String) -> String? {
        let rows = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [[String: Any]]
        return rows?.first { $0["entity_id"] as? String == id }
            .flatMap { try? JSONSerialization.data(withJSONObject: $0) }.map { String(decoding: $0, as: UTF8.self) }
    }

    /// Each entity's state in `GET /api/states`. nil: not a list of states.
    private static func states(_ json: String) -> [String: String]? {
        guard let rows = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [[String: Any]] else { return nil }
        return Dictionary(rows.compactMap { row in
            (row["entity_id"] as? String).flatMap { id in (row["state"] as? String).map { (id, $0) } }
        }, uniquingKeysWith: { first, _ in first })
    }
}
