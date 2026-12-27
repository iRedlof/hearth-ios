import Foundation

public struct AlarmFetchResult: Sendable {
    public let entityID: String
    public let lockID: String
    public let lockName: String
    public let garageID: String
    public let readings: [String: HaStateReading]
    public let errors: [String: String]
    public let setup: Bool
    /// The selected garage's last command, when it failed and no newer reading has replaced it.
    public let garageCommandFailure: GarageCommandFailure?
    /// The house doors the rail's table lists (`alarmHouseDoorIDs`).
    public let houseIDs: [String]
    public init(entityID: String = "", lockID: String = "", lockName: String = "", garageID: String = "",
                readings: [String: HaStateReading] = [:], errors: [String: String] = [:], setup: Bool = false,
                garageCommandFailure: GarageCommandFailure? = nil, houseIDs: [String] = []) {
        self.entityID = entityID; self.lockID = lockID; self.lockName = lockName; self.garageID = garageID
        self.readings = readings; self.errors = errors; self.setup = setup
        self.garageCommandFailure = garageCommandFailure
        self.houseIDs = houseIDs
    }
    public func snapshot(now: Date = .now, zone: TimeZone = .current,
                         locale: Locale = .current) -> AlarmSnapshot {
        func reading(_ id: String) -> HaStateReading? {
            guard let value = readings[id], value.entityID == id,
                  AlarmState.fromJson(value.json)?.entityID == id else { return nil }
            return value
        }
        func old(_ reading: HaStateReading) -> Bool {
            let age = now.timeIntervalSince(reading.checkedAt)
            return age > 15 * 60 || age < -60
        }
        func error(_ id: String, reading: HaStateReading?) -> String? {
            if let message = errors[id] { return message }
            if readings[id] != nil && reading == nil { return "Couldn't read security data" }
            if let reading, old(reading) { return alarmOldDataError }
            return nil
        }
        func houseReading(_ id: String) -> AlarmHouseReading {
            let value = readings[id].flatMap { $0.entityID == id ? $0 : nil }
            let door = value.flatMap { doorFromState($0.json) }.flatMap { $0.id == id && $0.kind != .lock ? $0 : nil }
            return AlarmHouseReading(id: id, door: door,
                failed: errors[id] != nil || value.map(old) == true || (value != nil && door == nil))
        }
        let panel = reading(entityID), door = reading(lockID)
        let alarm = panel.flatMap { AlarmState.fromJson($0.json) }
        let lock = door.flatMap { AlarmState.fromJson($0.json) }
        let name = panel.flatMap { friendlyName(ofStateJson: $0.json) } ?? "Home"
        let selected = lockID.hasPrefix("lock.")
        let doorName = lockName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? door.flatMap { friendlyName(ofStateJson: $0.json) } ?? "Door" : lockName
        var snapshot = alarmSnapshot(alarm: alarm, lockState: lock?.state, lockChanged: lock?.lastChanged,
            name: name, error: setup ? "Set up the alarm in Settings" : error(entityID, reading: panel),
            checkedAt: panel?.checkedAt, now: now, zone: zone, locale: locale,
            doorName: doorName, doorSelected: selected, doorError: error(lockID, reading: door),
            doorCheckedAt: door?.checkedAt)
        snapshot.entityID = entityID; snapshot.lockID = lockID
        if !setup, !garageID.isEmpty {
            let garage = reading(garageID)
            snapshot.garage = alarmGarageRow(entityID: garageID, reading: garage,
                error: error(garageID, reading: garage), commandFailure: garageCommandFailure,
                now: now, zone: zone, locale: locale)
        }
        if !setup, !houseIDs.isEmpty {
            snapshot.house = alarmHouseTable(houseIDs.map(houseReading), garageTitle: snapshot.garage?.title,
                limit: alarmHouseRowLimit(hasGarage: snapshot.garage != nil), panelStale: snapshot.stale, now: now,
                triggeredAt: alarm?.state == "triggered" && snapshot.error == nil ? alarm?.lastChanged : nil)
        }
        return snapshot
    }
}

/// Panel, selected lock and selected garage are independent successful readings from one fetch.
/// A failed lock or garage never borrows the panel's freshness; a successful unknown response
/// replaces older security status. `only`: just these of them.
public func fetchAlarmReadings(_ config: HaConfig?, previous: [String: HaStateReading] = [:],
                               now: Date = .now, only: [String]? = nil,
                               request: (@Sendable (String) async throws -> String)? = nil) async -> AlarmFetchResult {
    guard let config, config.isComplete else { return AlarmFetchResult(setup: true) }
    let garageID = garageSelectedID(config) ?? ""
    let houseIDs = alarmHouseDoorIDs(config)
    let ids = [config.entityId] + (config.hasLock ? [config.lockId] : []) + (garageID.isEmpty ? [] : [garageID])
        + houseIDs
    let result = await fetchHaStateReadings(config, ids: only.map { only in ids.filter(only.contains) } ?? ids, previous: previous, now: now) { id in
        let json: String
        if let request { json = try await request(id) }
        else { json = try await HaClient(config).stateJson(id) }
        try validateAlarmReply(json, id: id, garageID: garageID, houseIDs: houseIDs)
        return json
    }
    return AlarmFetchResult(entityID: config.entityId, lockID: config.hasLock ? config.lockId : "",
        lockName: config.lockName, garageID: garageID, readings: result.readings, errors: result.errors,
        houseIDs: houseIDs)
}

/// What the card's "Check again" keys asked for while another of its commands runs, and nothing has read since: read
/// even then, and only that (QA-593). Never the thing the running command is for: its own replies speak for it. A
/// command younger than `settleAfter` draws its ring first, unless the key was tapped after it.
public func alarmAskedMeanwhile(_ context: HaStoreSnapshot, now: Date, settleAfter: TimeInterval) -> [String] {
    if now > .distantPast { return [] }   // PLANTED: as before QA-593, nothing is read while a command runs
    guard let config = context.config, config.isComplete else { return [] }
    let alarm = context.alarmOperation, garageID = garageSelectedID(config)
    let garage = context.doorOperation.flatMap { $0.entityID == garageID ? $0 : nil }
    let running = [alarm.flatMap { $0.pending ? $0.startedAt : nil }, garage.flatMap { $0.pending ? $0.startedAt : nil }].compactMap { $0 }
    func open(_ id: String?, _ asked: Date?) -> String? {
        guard let id, let asked, asked <= now,
              running.allSatisfy({ asked > $0 || now.timeIntervalSince($0) >= settleAfter }) else { return nil }
        let known = [context.readings[id]?.checkedAt, context.failures[id]?.checkedAt].compactMap { $0 }.max()
        return known.map { $0 < asked } ?? true ? id : nil
    }
    // The alarm and the lock share one command, so neither is read while it runs.
    let panel = alarm?.pending == true ? nil : open(config.entityId, context.drawnKeys?.panelCheckedAt)
    let lock = alarm?.pending == true || alarm?.entityID != config.lockId ? nil : open(config.lockId, alarm?.recheckAt)
    let door = garage?.pending == true ? nil : open(garageID, garage?.recheckAt)
    return [panel, lock, door].compactMap { $0 }
}

/// The garage must parse as this garage/gate cover, a house door as this door; the panel and lock
/// as their own entity state.
private func validateAlarmReply(_ json: String, id: String, garageID: String, houseIDs: [String]) throws {
    if id == garageID {
        guard let door = doorFromState(json), door.id == id, door.kind == .garage else {
            throw HaError(garageUnreadableMessage)
        }
        return
    }
    if houseIDs.contains(id) {
        guard let door = doorFromState(json), door.id == id, door.kind != .lock else {
            throw HaError(alarmHouseUnreadableMessage)
        }
        return
    }
    guard let state = AlarmState.fromJson(json), state.entityID == id else {
        throw HaError("Couldn't read \(id.hasPrefix("lock.") ? "door" : "alarm") data")
    }
}

/// A reply that is not the selected house door.
let alarmHouseUnreadableMessage = "Couldn't read door data"

public func fetchAlarmSnapshot(_ config: HaConfig, now: Date = .now) async -> AlarmSnapshot {
    var snapshot = await fetchAlarmReadings(config, now: now).snapshot(now: now)
    snapshot.haConnected = config.carReady
    return snapshot
}
