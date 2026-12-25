import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// A coherent connection and its successful entity readings, shared by app and widget processes.
public struct HaStateFailure: Codable, Sendable, Equatable {
    public let message: String
    public let checkedAt: Date
    public let reason: HaReadingFailureReason
    public init(message: String, checkedAt: Date, reason: HaReadingFailureReason = .other) {
        self.message = message; self.checkedAt = checkedAt; self.reason = reason
    }
    private enum CodingKeys: String, CodingKey { case message, checkedAt, reason }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        message = try values.decode(String.self, forKey: .message)
        checkedAt = try values.decode(Date.self, forKey: .checkedAt)
        reason = try values.decodeIfPresent(HaReadingFailureReason.self, forKey: .reason) ?? .other
    }
}

/// A failed attempt preserves the successful payload and its original observation time.
public struct HaCollectionCache: Codable, Sendable, Equatable {
    public let payload: String?
    public let observedAt: Date?
    public let error: String?
    public let attemptedAt: Date
}

public struct HaCollectionReadOwner: Sendable, Equatable {
    public let kind: String
    public let scope: String
    public let revision: String
    public let readID: String
    public init(kind: String, scope: String, revision: String, readID: String) {
        self.kind = kind; self.scope = scope; self.revision = revision; self.readID = readID
    }
}

/// A read-only Car route owns both the connection generation and one validated integration prefix.
/// It is deliberately separate from discovery, whose reply is allowed to choose a new vehicle.
public struct HaCarRouteReadOwner: Sendable, Equatable {
    public let scope: String
    public let vehiclePrefix: String
    public let readID: String
    public init(scope: String, vehiclePrefix: String, readID: String) {
        self.scope = scope; self.vehiclePrefix = vehiclePrefix; self.readID = readID
    }
}

public struct HaStoreSnapshot: Sendable {
    public let config: HaConfig?
    public let scope: String
    public let readings: [String: HaStateReading]
    public let climateRevision: String
    public let thermostatSelectionRevision: String?
    public let climateOperation: ClimateOperation?
    public let alarmRevision: String
    public let alarmOperation: AlarmOperation?
    public let failures: [String: HaStateFailure]
    public let collectionRevision: String
    public let collectionCaches: [String: HaCollectionCache]
    public let doorOperation: DoorOperation?
    public let doorActionRevision: String
    public let armCheck: ArmSafetyCheck?
    public let lockCheck: LockSafetyCheck?
    /// By entity.
    public let toldFailures: [String: ToldFailure]
    public let climateKeyTap: ClimateKeyTap?

    /// Also permits an in-memory Settings runtime to supply a coherent, empty-cache context.
    public init(config: HaConfig?, scope: String, readings: [String: HaStateReading] = [:],
                climateRevision: String = "initial", climateOperation: ClimateOperation? = nil,
                alarmRevision: String = "initial", alarmOperation: AlarmOperation? = nil,
                failures: [String: HaStateFailure] = [:], collectionRevision: String = "initial",
                collectionCaches: [String: HaCollectionCache] = [:], doorOperation: DoorOperation? = nil,
                doorActionRevision: String = "initial", thermostatSelectionRevision: String? = nil,
                armCheck: ArmSafetyCheck? = nil, lockCheck: LockSafetyCheck? = nil,
                toldFailures: [String: ToldFailure] = [:], climateKeyTap: ClimateKeyTap? = nil) {
        self.climateKeyTap = climateKeyTap
        self.config = config; self.scope = scope; self.readings = readings
        self.climateRevision = climateRevision; self.climateOperation = climateOperation
        self.armCheck = armCheck
        self.lockCheck = lockCheck
        self.toldFailures = toldFailures
        self.alarmRevision = alarmRevision; self.alarmOperation = alarmOperation
        self.failures = failures; self.collectionRevision = collectionRevision
        self.collectionCaches = collectionCaches; self.doorOperation = doorOperation
        self.doorActionRevision = doorActionRevision
        self.thermostatSelectionRevision = thermostatSelectionRevision
    }
}

/// All readers and writers lock a permanent sidecar. The JSON file may then be replaced atomically
/// without changing the inode on which another process is waiting.
public struct HaStateStore: Sendable {
    private let directory: URL
    private let initialConfig: HaConfig?
    private let initialScope: String
    private let climateWriter: (@Sendable (ClimateOperationPersistencePhase, Data, URL) throws -> Void)?
    #if DEBUG
    private let maximumProbeBytes: Int?
    #endif
    private static let carReadLeaseDuration: TimeInterval = 60
    private struct CarReadLease: Codable {
        // Missing legacy metadata is abandoned ownership; unreadable field types remain corruption.
        var readID: String?
        var startedAt: Date?
        var expiresAt: Date?

        func isActive(readID: String, now: Date) -> Bool {
            guard !readID.isEmpty, self.readID == readID,
                  let startedAt, let expiresAt,
                  startedAt.timeIntervalSinceReferenceDate.isFinite,
                  expiresAt.timeIntervalSinceReferenceDate.isFinite,
                  expiresAt.timeIntervalSince(startedAt) == HaStateStore.carReadLeaseDuration else { return false }
            return startedAt <= now && now < expiresAt
        }
    }
    private struct Stored: Codable {
        var version = 1
        var config: HaConfig?
        var scope: String
        var readings: [String: HaStateReading]
        var climateRevision: String
        var thermostatSelectionRevision: String?
        var climateOperation: ClimateOperation?
        var alarmRevision: String
        var alarmOperation: AlarmOperation?
        var failures: [String: HaStateFailure]
        var collectionRevision: String
        var collectionCaches: [String: HaCollectionCache]
        var collectionReads: [String: String]
        var carRouteReadPrefix: String?
        var carReadLease: CarReadLease?
        var doorOperation: DoorOperation?
        var doorActionRevision: String
        /// An Arm's owed alert. Only a newer Arm or Disarm takes it over, never a Lock.
        var armCheck: ArmSafetyCheck?
        /// A Lock's. Only a newer Lock or Unlock takes it over.
        var lockCheck: LockSafetyCheck?
        var toldFailures: [String: ToldFailure]?
        /// By entity: the last command a person gave it.
        var personCommands: [String: PersonCommand]?
        /// When `personCommands` was found unreadable: until then a person may have given any command.
        var personCommandsLostAt: Date?
        var hearthArm: HearthArm?
        var climateKeyTap: ClimateKeyTap?
        init(config: HaConfig?, scope: String, readings: [String: HaStateReading],
             climateRevision: String = UUID().uuidString, climateOperation: ClimateOperation? = nil,
             alarmRevision: String = UUID().uuidString, alarmOperation: AlarmOperation? = nil,
             failures: [String: HaStateFailure] = [:],
             collectionRevision: String = UUID().uuidString, collectionCaches: [String: HaCollectionCache] = [:],
             collectionReads: [String: String] = [:], carRouteReadPrefix: String? = nil, doorOperation: DoorOperation? = nil,
             doorActionRevision: String = UUID().uuidString) {
            self.config = config; self.scope = scope; self.readings = readings
            self.climateRevision = climateRevision; self.climateOperation = climateOperation
            self.thermostatSelectionRevision = UUID().uuidString
            self.alarmRevision = alarmRevision; self.alarmOperation = alarmOperation
            self.failures = failures
            self.collectionRevision = collectionRevision; self.collectionCaches = collectionCaches
            self.collectionReads = collectionReads
            self.carRouteReadPrefix = carRouteReadPrefix
            self.carReadLease = nil
            self.doorOperation = doorOperation
            self.doorActionRevision = doorActionRevision
        }
        private enum CodingKeys: String, CodingKey {
            case version, config, scope, readings, climateRevision, thermostatSelectionRevision, climateOperation, alarmRevision, alarmOperation, failures
            case collectionRevision, collectionCaches, collectionReads, carRouteReadPrefix, carReadLease, doorOperation, doorActionRevision, armCheck, lockCheck, toldFailures, personCommands, personCommandsLostAt, hearthArm, climateKeyTap
        }
        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            version = try values.decode(Int.self, forKey: .version)
            config = try values.decodeIfPresent(HaConfig.self, forKey: .config)
            scope = try values.decode(String.self, forKey: .scope)
            readings = try values.decode([String: HaStateReading].self, forKey: .readings)
            climateRevision = try values.decodeIfPresent(String.self, forKey: .climateRevision) ?? "legacy"
            if values.contains(.thermostatSelectionRevision) {
                let revision = try values.decode(String.self, forKey: .thermostatSelectionRevision)
                guard UUID(uuidString: revision) != nil else { throw CocoaError(.fileReadCorruptFile) }
                thermostatSelectionRevision = revision
            } else { thermostatSelectionRevision = nil }
            climateOperation = try values.decodeIfPresent(ClimateOperation.self, forKey: .climateOperation)
            climateKeyTap = try values.decodeIfPresent(ClimateKeyTap.self, forKey: .climateKeyTap)
            alarmRevision = try values.decodeIfPresent(String.self, forKey: .alarmRevision) ?? "legacy"
            alarmOperation = try values.decodeIfPresent(AlarmOperation.self, forKey: .alarmOperation)
            failures = try values.decodeIfPresent([String: HaStateFailure].self, forKey: .failures) ?? [:]
            collectionRevision = try values.decodeIfPresent(String.self, forKey: .collectionRevision) ?? "legacy"
            collectionCaches = try values.decodeIfPresent([String: HaCollectionCache].self, forKey: .collectionCaches) ?? [:]
            collectionReads = try values.decodeIfPresent([String: String].self, forKey: .collectionReads) ?? [:]
            carRouteReadPrefix = try values.decodeIfPresent(String.self, forKey: .carRouteReadPrefix)
            carReadLease = try values.decodeIfPresent(CarReadLease.self, forKey: .carReadLease)
            doorOperation = try values.decodeIfPresent(DoorOperation.self, forKey: .doorOperation)
            // One that can't be read must not take the alarm's controls with it. Its alert is with the system and still comes.
            armCheck = try? values.decodeIfPresent(ArmSafetyCheck.self, forKey: .armCheck)
            lockCheck = try? values.decodeIfPresent(LockSafetyCheck.self, forKey: .lockCheck)
            toldFailures = try? values.decodeIfPresent([String: ToldFailure].self, forKey: .toldFailures)
            // These two only order Goodnight and the person's taps. One that can't be read, such as after a field
            // was added, must not take the alarm's controls with it. Without the taps Goodnight sends nothing to
            // those devices (`personCommand`); without its Arm, a Disarm goes as always.
            personCommandsLostAt = try? values.decodeIfPresent(Date.self, forKey: .personCommandsLostAt)
            do { personCommands = try values.decodeIfPresent([String: PersonCommand].self, forKey: .personCommands) } catch {
                personCommands = nil
                personCommandsLostAt = .distantFuture       // `read` knows better
            }
            hearthArm = try? values.decodeIfPresent(HearthArm.self, forKey: .hearthArm)
            // A deterministic legacy value remains stable across processes and is persisted on the next mutation.
            // Old collection-revision callbacks do not accidentally become fresh command origins.
            doorActionRevision = try values.decodeIfPresent(String.self, forKey: .doorActionRevision)
                ?? "door-action-legacy:\(scope):\(collectionRevision)"
            guard !doorActionRevision.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        }
        /// Without an unchanged Arm's line that the panel has moved on from (`armLeftPassed`), and without a failed
        /// Arm the panel shows as armed after all. While that Arm's own check is open it stays: its retry and its
        /// alert need it, and the check's end takes it away. Armed another way, it is only marked (`seenArmed`).
        var standingAlarmOperation: AlarmOperation? {
            guard var operation = alarmOperation else { return nil }
            let reading = readings[operation.entityID]
            if armLeftPassed(operation, reading: reading) { return nil }
            switch armShown(operation, reading: reading) {
            case .armed where armCheck?.operationID != operation.id: return nil
            case .otherMode: operation.seenArmed = true
            default: break
            }
            return operation
        }
        var snapshot: HaStoreSnapshot {
            HaStoreSnapshot(config: config, scope: scope, readings: readings,
                climateRevision: climateRevision, climateOperation: climateOperation,
                alarmRevision: alarmRevision, alarmOperation: standingAlarmOperation, failures: failures,
                collectionRevision: collectionRevision, collectionCaches: collectionCaches, doorOperation: doorOperation,
                doorActionRevision: doorActionRevision, thermostatSelectionRevision: thermostatSelectionRevision,
                armCheck: armCheck, lockCheck: lockCheck, toldFailures: toldFailures ?? [:],
                climateKeyTap: climateKeyTap)
        }
    }

    public init(directory: URL, initialConfig: HaConfig? = nil, initialScope: String = "initial",
                climateWriter: (@Sendable (ClimateOperationPersistencePhase, Data, URL) throws -> Void)? = nil) {
        self.directory = directory; self.initialConfig = initialConfig; self.initialScope = initialScope
        self.climateWriter = climateWriter
        #if DEBUG
        self.maximumProbeBytes = nil
        #endif
    }

    #if DEBUG
    /// Private DEBUG probes must never reseed a missing state or synchronously decode unbounded bytes.
    /// All existing store methods reach this policy through the same locked read transaction.
    public init(existingProbeDirectory: URL, maximumProbeBytes: Int) {
        self.directory = existingProbeDirectory; self.initialConfig = nil; self.initialScope = "initial"
        self.climateWriter = nil
        self.maximumProbeBytes = maximumProbeBytes
    }
    #endif

    public func snapshot() throws -> HaStoreSnapshot {
        try locked { try read().snapshot }
    }

    public func doorServiceGate(entityID: String) -> HaDoorServiceGate {
        HaDoorServiceGate(directory: directory, entityID: entityID)
    }

    /// Network and discovery failures settle only their captured read, exactly like successful replies.
    public func failCollectionRead(_ owner: HaCollectionReadOwner, error: String, now: Date) throws -> HaStoreSnapshot? {
        try mergeCollection(owner.kind, reply: .failure(HaError(error)), expectedScope: owner.scope,
            expectedRevision: owner.revision, readID: owner.readID, now: now)
    }

    /// Apply a Settings field edit to the current account record, preserving concurrent discovery.
    public func editConfig(expectedScope: String, edit: (inout HaConfig) -> Void) throws -> HaStoreSnapshot? {
        try locked {
            var stored = try read()
            guard stored.scope == expectedScope, var config = stored.config else { return nil }
            edit(&config)
            applyConfig(config, to: &stored)
            try write(stored)
            return stored.snapshot
        }
    }

    /// Account changes rotate the persisted generation even when signing back into the same account.
    /// Picker edits preserve the account scope and independently cached entity readings.
    @discardableResult public func saveConfig(_ config: HaConfig?) throws -> HaStoreSnapshot {
        try locked {
            var stored = try read()
            applyConfig(config, to: &stored)
            try write(stored)
            return stored.snapshot
        }
    }

    private func applyConfig(_ config: HaConfig?, to stored: inout Stored) {
        let connectionChanged = config == nil || !haSameConnection(stored.config, config)
        if connectionChanged || stored.config?.climateId != config?.climateId
            || stored.config?.resumeId != config?.resumeId || stored.config?.sensorIds != config?.sensorIds {
            stored.thermostatSelectionRevision = UUID().uuidString
        }
        if connectionChanged {
            stored.scope = UUID().uuidString
            stored.readings = [:]
            stored.failures = [:]
            stored.personCommands = nil
            stored.personCommandsLostAt = nil
            stored.hearthArm = nil
        }
        if stored.config?.climateId != config?.climateId || stored.config?.resumeId != config?.resumeId
            || config == nil || !haSameConnection(stored.config, config) {
            stored.climateRevision = UUID().uuidString
            stored.climateOperation = nil
        }
        if stored.config?.entityId != config?.entityId || stored.config?.lockId != config?.lockId
            || config == nil || !haSameConnection(stored.config, config) {
            stored.alarmRevision = UUID().uuidString
            stored.alarmOperation = nil
        }
        if connectionChanged || stored.config?.entityId != config?.entityId { stored.armCheck = nil }
        if connectionChanged || stored.config?.lockId != config?.lockId { stored.lockCheck = nil }
        if connectionChanged { stored.toldFailures = nil }
        stored.toldFailures = stored.toldFailures?.filter { $0.key == config?.entityId || $0.key == config?.lockId }
        if config == nil || haCollectionSelectionChanged(stored.config, config) {
            let carCache = connectionChanged ? nil : stored.collectionCaches["car"]
            let carRead = connectionChanged ? nil : stored.collectionReads["car"]
            stored.collectionRevision = UUID().uuidString
            stored.collectionCaches = carCache.map { ["car": $0] } ?? [:]
            stored.collectionReads = carRead.map { ["car": $0] } ?? [:]
            if connectionChanged { clearCarRead(&stored) }
            stored.doorOperation = nil
            stored.doorActionRevision = UUID().uuidString
        }
        stored.config = config
    }

    /// Explicit sign-out/recovery discards an unreadable record and revokes every older request.
    /// Ordinary reads and merges never recover automatically or re-import legacy credentials.
    @discardableResult public func replaceConfig(_ config: HaConfig?) throws -> HaStoreSnapshot {
        try locked {
            let stored = Stored(config: config, scope: UUID().uuidString, readings: [:])
            try write(stored)
            return stored.snapshot
        }
    }

    /// nil explicitly means an obsolete request. It never activates the requesting generation.
    public func merge(_ readings: [String: HaStateReading], expectedScope: String,
                      expectedClimateRevision: String? = nil, expectedAlarmRevision: String? = nil,
                      expectedCollectionRevision: String? = nil,
                      expectedThermostatSelectionRevision: String? = nil,
                      failures: [String: String] = [:],
                      failureReasons: [String: HaReadingFailureReason] = [:],
                      checkedAt: Date = .now) throws -> HaStoreSnapshot? {
        try locked {
            var stored = try read()
            guard stored.scope == expectedScope else { return nil }
            guard expectedThermostatSelectionRevision.map({ $0 == stored.thermostatSelectionRevision }) ?? true
                else { return nil }
            guard expectedCollectionRevision.map({ $0 == stored.collectionRevision }) ?? true else { return nil }
            let rejectClimate = stored.climateOperation?.pending == true
                || expectedClimateRevision.map({ $0 != stored.climateRevision }) == true
            let rejectAlarm = stored.alarmOperation?.pending == true
                || expectedAlarmRevision.map({ $0 != stored.alarmRevision }) == true
            let alarmEntities = Set([stored.config?.entityId, stored.config?.lockId].compactMap { $0 })
            for (id, value) in readings where value.entityID == id {
                if id == stored.config?.climateId && rejectClimate { continue }
                if alarmEntities.contains(id) && rejectAlarm { continue }
                if stored.readings[id].map({ $0.checkedAt <= value.checkedAt }) ?? true {
                    stored.readings[id] = value
                    // Gone for good, so it can't come back when the old temperature does (QA-469).
                    if stored.climateOperation?.failureIsOver(by: value) == true { stored.climateOperation = nil }
                }
                if stored.failures[id].map({ $0.checkedAt <= value.checkedAt }) ?? false {
                    stored.failures.removeValue(forKey: id)
                }
            }
            for (id, message) in failures where !message.isEmpty {
                if id == stored.config?.climateId && rejectClimate { continue }
                if alarmEntities.contains(id) && rejectAlarm { continue }
                guard stored.readings[id].map({ $0.checkedAt <= checkedAt }) ?? true,
                      stored.failures[id].map({ $0.checkedAt <= checkedAt }) ?? true else { continue }
                stored.failures[id] = HaStateFailure(message: message, checkedAt: checkedAt,
                    reason: failureReasons[id] ?? .other)
            }
            try write(stored)
            return stored.snapshot
        }
    }

    public func beginCollectionRead(_ kind: String, expectedScope: String, expectedRevision: String,
                                    now: Date = .now) throws -> String? {
        if kind == "car" { try requireFiniteCarReadClock(now) }
        return try locked {
            var stored = try read()
            // Auto-discovered Car has no alarm/door selection; only its account generation owns it.
            let revision = kind == "car" ? stored.scope : stored.collectionRevision
            guard ["doors", "activity", "batteries", "lights", "car"].contains(kind),
                  stored.scope == expectedScope, revision == expectedRevision else { return nil }
            guard kind != "doors" || stored.doorOperation?.pending != true else { return nil }
            let readID = UUID().uuidString
            stored.collectionReads[kind] = readID
            if kind == "car" {
                stored.carRouteReadPrefix = nil
                stored.carReadLease = try newCarReadLease(readID: readID, now: now)
            }
            try write(stored)
            return readID
        }
    }

    /// One locked context check for route opening/reactivation. A newer same-car observation is
    /// compatible; account, missing/unidentified Car and different vehicle contexts are not.
    public func carRouteContext(expectedScope: String, expectedVehiclePrefix: String) throws -> HaStoreSnapshot? {
        try locked {
            let stored = try read()
            guard let prefix = normalizedCarVehiclePrefix(expectedVehiclePrefix),
                  carRouteMatches(stored, scope: expectedScope, prefix: prefix) else { return nil }
            return stored.snapshot
        }
    }

    /// Does not displace an active widget discovery or route lease; abandoned ownership is recovered
    /// under the lock. Ordinary discovery can supersede this owner without rebinding the route.
    public func beginCarRouteRead(expectedScope: String, expectedVehiclePrefix: String,
                                 now: Date = .now) throws -> HaCarRouteReadOwner? {
        try requireFiniteCarReadClock(now)
        return try locked {
            var stored = try read()
            guard let prefix = normalizedCarVehiclePrefix(expectedVehiclePrefix),
                  carRouteMatches(stored, scope: expectedScope, prefix: prefix) else { return nil }
            try recoverAbandonedCarRead(&stored, now: now)
            guard stored.collectionReads["car"] == nil else { return nil }
            let readID = UUID().uuidString
            stored.collectionReads["car"] = readID
            stored.carRouteReadPrefix = prefix
            stored.carReadLease = try newCarReadLease(readID: readID, now: now)
            try write(stored)
            return HaCarRouteReadOwner(scope: expectedScope, vehiclePrefix: prefix, readID: readID)
        }
    }

    /// Prefix validation, latest cache identity and request ownership are checked at the same commit
    /// point. An invalid target reply settles as a failure while keeping only same-target history.
    public func mergeCarRouteRead(_ owner: HaCarRouteReadOwner, reply: Result<String, HaError>,
                                 now: Date = .now) throws -> HaStoreSnapshot? {
        try requireFiniteCarReadClock(now)
        return try locked {
            var stored = try read()
            guard normalizedCarVehiclePrefix(owner.vehiclePrefix) == owner.vehiclePrefix,
                  carRouteMatches(stored, scope: owner.scope, prefix: owner.vehiclePrefix),
                  !owner.readID.isEmpty, stored.collectionReads["car"] == owner.readID,
                  stored.carRouteReadPrefix == owner.vehiclePrefix else { return nil }
            try recoverAbandonedCarRead(&stored, now: now)
            guard stored.collectionReads["car"] == owner.readID else { return nil }
            let checkedReply: Result<String, HaError>
            if case .success(let raw) = reply {
                if let identity = carReplyIdentity(raw) {
                    if !identity.found {
                        checkedReply = .failure(HaError("This car was not found · Refresh the widget to check"))
                    } else if identity.vehiclePrefix == owner.vehiclePrefix {
                        checkedReply = reply
                    } else {
                        checkedReply = .failure(HaError(identity.vehiclePrefix == nil
                            ? "Car could not be identified · Refresh the widget to check"
                            : "Car reply did not match this widget · Refresh the widget to check"))
                    }
                } else { checkedReply = .failure(HaError("Couldn't read car data")) }
            } else { checkedReply = reply }
            try settleCollection("car", reply: checkedReply, stored: &stored, now: now)
            return stored.snapshot
        }
    }

    public func failCarRouteRead(_ owner: HaCarRouteReadOwner, error: String, now: Date) throws -> HaStoreSnapshot? {
        try mergeCarRouteRead(owner, reply: .failure(HaError(error)), now: now)
    }

    private func carRouteMatches(_ stored: Stored, scope: String, prefix: String) -> Bool {
        guard stored.scope == scope, stored.config?.carReady == true,
              let cache = stored.collectionCaches["car"], let payload = cache.payload,
              let readings = try? JSONDecoder().decode(CarReadingsCache.self, from: Data(payload.utf8)),
              cache.observedAt == readings.checkedAt,
              let identity = carReplyIdentity(readings.current), identity.found,
              identity.vehiclePrefix == prefix else { return false }
        return true
    }

    private func requireFiniteCarReadClock(_ now: Date) throws {
        guard now.timeIntervalSinceReferenceDate.isFinite else { throw HaError("Invalid Car refresh time") }
    }

    private func newCarReadLease(readID: String, now: Date) throws -> CarReadLease {
        let expiresAt = now.addingTimeInterval(Self.carReadLeaseDuration)
        guard expiresAt.timeIntervalSinceReferenceDate.isFinite,
              expiresAt.timeIntervalSince(now) == Self.carReadLeaseDuration else {
            throw HaError("Invalid Car refresh time")
        }
        return CarReadLease(readID: readID, startedAt: now, expiresAt: expiresAt)
    }

    private func clearCarRead(_ stored: inout Stored) {
        stored.collectionReads.removeValue(forKey: "car")
        stored.carRouteReadPrefix = nil
        stored.carReadLease = nil
    }

    /// Recovery changes ownership only, leaving successful telemetry and all observation dates intact.
    private func recoverAbandonedCarRead(_ stored: inout Stored, now: Date) throws {
        if let readID = stored.collectionReads["car"],
           stored.carReadLease?.isActive(readID: readID, now: now) == true { return }
        guard stored.collectionReads["car"] != nil || stored.carRouteReadPrefix != nil
            || stored.carReadLease != nil else { return }
        clearCarRead(&stored)
        try write(stored)
    }

    public func adoptDoorDiscovery(_ ids: [String], expectedScope: String, expectedRevision: String,
                                   readID: String) throws -> HaStoreSnapshot? {
        try locked {
            var stored = try read()
            guard stored.scope == expectedScope, stored.collectionRevision == expectedRevision,
                  !readID.isEmpty, stored.collectionReads["doors"] == readID,
                  var config = stored.config, config.carReady,
                  !config.doorsChosen, config.doorIds.isEmpty else { return nil }
            var seen = Set<String>()
            let selected = ids.filter { doorKindForID($0) != nil && seen.insert($0).inserted }
            guard !selected.isEmpty else { return stored.snapshot }
            config.doorIdsJson = String(data: try JSONEncoder().encode(selected), encoding: .utf8) ?? "[]"
            stored.config = config
            stored.collectionRevision = UUID().uuidString
            stored.doorActionRevision = UUID().uuidString
            let carCache = stored.collectionCaches["car"]
            let carRead = stored.collectionReads["car"]
            stored.collectionCaches = carCache.map { ["car": $0] } ?? [:]
            // Door discovery adopts its selection; account-owned Car is unrelated to that selection.
            stored.collectionReads = ["doors": readID]
            if let carRead { stored.collectionReads["car"] = carRead }
            try write(stored)
            return stored.snapshot
        }
    }

    public func mergeCollection(_ kind: String, reply: Result<String, HaError>, expectedScope: String,
                                expectedRevision: String, readID: String, now: Date = .now) throws -> HaStoreSnapshot? {
        if kind == "car" { try requireFiniteCarReadClock(now) }
        return try locked {
            var stored = try read()
            let revision = kind == "car" ? stored.scope : stored.collectionRevision
            guard stored.scope == expectedScope, revision == expectedRevision,
                  !readID.isEmpty, stored.collectionReads[kind] == readID,
                  kind != "car" || stored.carRouteReadPrefix == nil else { return nil }
            if kind == "car" {
                try recoverAbandonedCarRead(&stored, now: now)
                guard stored.collectionReads["car"] == readID else { return nil }
            }
            try settleCollection(kind, reply: reply, stored: &stored, now: now)
            return stored.snapshot
        }
    }

    /// The caller has already authorized scope, read owner and any route target under the sidecar lock.
    private func settleCollection(_ kind: String, reply: Result<String, HaError>, stored: inout Stored,
                                  now: Date) throws {
        let previous = stored.collectionCaches[kind]
        switch reply {
        case .success(let payload):
            if kind == "car" {
                do {
                    let previousReadings = previous?.payload.flatMap {
                        try? JSONDecoder().decode(CarReadingsCache.self, from: Data($0.utf8))
                    }
                    let readings = try carReadingsAfterReply(payload, previous: previousReadings, checkedAt: now)
                    let data = try JSONEncoder().encode(readings)
                    guard let encoded = String(data: data, encoding: .utf8) else { throw HaError("Couldn't save car data") }
                    stored.collectionCaches[kind] = HaCollectionCache(payload: encoded, observedAt: now, error: nil, attemptedAt: now)
                } catch {
                    stored.collectionCaches[kind] = HaCollectionCache(payload: previous?.payload, observedAt: previous?.observedAt,
                        error: friendlyError(error), attemptedAt: now)
                }
            } else {
                stored.collectionCaches[kind] = HaCollectionCache(payload: payload, observedAt: now, error: nil, attemptedAt: now)
            }
        case .failure(let failure):
            let message = failure.message.isEmpty ? "Couldn't read your home" : failure.message
            let recoveryMessage = kind == "car" && haSignedOut(failure) && !beaconNeedsSignIn(message)
                ? "Sign-in rejected: \(message)" : message
            stored.collectionCaches[kind] = HaCollectionCache(payload: previous?.payload, observedAt: previous?.observedAt,
                error: recoveryMessage, attemptedAt: now)
        }
        // A completion is single use; duplicate delivery cannot restamp the same observation.
        stored.collectionReads.removeValue(forKey: kind)
        if kind == "car" { clearCarRead(&stored) }
        try write(stored)
    }

    public func beginDoorOperation(expectedScope: String, expectedRevision: String, entityID: String,
                                   action: String, replacingID: String? = nil, now: Date = .now) throws -> HaStoreSnapshot? {
        try locked {
            var stored = try read()
            guard stored.scope == expectedScope, stored.doorActionRevision == expectedRevision,
                  let config = stored.config, config.carReady, doorsSelectedIDs(config).contains(entityID),
                  let action = DoorAction(rawValue: action),
                  (action == .lock ? doorKindForID(entityID) == .lock : doorKindForID(entityID) == .garage)
            else { return nil }
            if let pending = stored.doorOperation, pending.pending {
                guard action == .stop, pending.entityID == entityID,
                      replacingID == pending.id,
                      ["open", "close"].contains(pending.action),
                      now.timeIntervalSince(pending.startedAt) >= 0,
                      now.timeIntervalSince(pending.startedAt) <= 90 else { return nil }
            } else if replacingID != nil { return nil }
            if var counterpart = stored.alarmOperation, counterpart.pending, counterpart.entityID == entityID {
                let age = now.timeIntervalSince(counterpart.startedAt)
                guard age > 90 || age < 0 else { return nil }
                counterpart.error = "Update interrupted · Refresh to check"
                stored.alarmOperation = counterpart
                stored.alarmRevision = UUID().uuidString
            }
            stored.doorActionRevision = UUID().uuidString
            // A Close's owed "Garage didn't close" survives a tap that replaces it (N4).
            let owing: String? = stored.doorOperation.flatMap { previous in
                previous.closeAlertDue == true && previous.closeAlertDone != true ? previous.id : previous.carriedCloseAlertFrom
            }
            var next = DoorOperation(entityID: entityID, action: action.rawValue, startedAt: now,
                actionRevision: stored.doorActionRevision)
            next.carriedCloseAlertFrom = owing
            stored.doorOperation = next
            stored.personCommands = (stored.personCommands ?? [:]).adding(action.rawValue, to: entityID, at: now)
            stored.collectionReads.removeValue(forKey: "doors")
            try write(stored)
            return stored.snapshot
        }
    }
    public func claimDoorDispatch(expectedScope: String, operationID: String) throws -> HaStoreSnapshot? {
        try locked {
            var stored = try read()
            guard stored.scope == expectedScope, var operation = stored.doorOperation,
                  operation.id == operationID, operation.pending, !operation.delivered,
                  operation.actionRevision == stored.doorActionRevision else { return nil }
            operation.delivered = true
            stored.doorOperation = operation
            try write(stored)
            return stored.snapshot
        }
    }
    public func observeDoorOperation(expectedScope: String, operationID: String,
                                     reading: HaStateReading) throws -> HaStoreSnapshot? {
        try locked {
            var stored = try read()
            guard stored.scope == expectedScope, let operation = stored.doorOperation, operation.pending,
                  operation.id == operationID, reading.entityID == operation.entityID,
                  reading.checkedAt >= operation.startedAt,
                  let parsed = doorFromState(reading.json), parsed.id == operation.entityID,
                  stored.config.map({ doorsSelectedIDs($0).contains(operation.entityID) }) == true else { return nil }
            if stored.readings[reading.entityID].map({ $0.checkedAt <= reading.checkedAt }) ?? true {
                stored.readings[reading.entityID] = reading
                if stored.failures[reading.entityID].map({ $0.checkedAt <= reading.checkedAt }) ?? false {
                    stored.failures.removeValue(forKey: reading.entityID)
                }
            }
            try write(stored)
            return stored.snapshot
        }
    }
    public func finishDoorOperation(expectedScope: String, operationID: String, error: String?,
                                    now: Date = .now) throws -> HaStoreSnapshot? {
        try locked {
            var stored = try read()
            guard stored.scope == expectedScope, var operation = stored.doorOperation,
                  operation.id == operationID, operation.pending else { return nil }
            operation.endedAt = now
            operation.error = error.map { $0.isEmpty ? "Couldn't confirm · Refresh to check" : $0 }
            stored.doorOperation = operation
            try write(stored)
            return stored.snapshot
        }
    }
    public func expireDoorOperation(now: Date = .now) throws -> HaStoreSnapshot {
        try locked {
            var stored = try read()
            if var operation = stored.doorOperation, operation.pending, let step = operation.stepAction,
               now >= operation.startedAt, now.timeIntervalSince(operation.startedAt) > step.timing.deadline + widgetStepExpiryGrace {
                // A garage step past its deadline that nothing settled: no answer, held in place
                // (its own wait ended with the extension), never "interrupted".
                let outcome = garageWindowOutcome(step, reading: stored.readings[operation.entityID],
                                                  entityID: operation.entityID, dispatchedAt: operation.dispatchedAt,
                                                  sendUncertain: operation.sendUncertain == true)
                operation.endedAt = now
                operation.outcome = outcome
                operation.error = widgetHeldLine(step, outcome).forms[0]
                garageCloseEnding(&operation, outcome: outcome, now: now)
                stored.doorOperation = operation
                stored.collectionReads.removeValue(forKey: "doors")
                try write(stored)
            } else if var operation = stored.doorOperation, operation.pending,
               now.timeIntervalSince(operation.startedAt) > 90 || now < operation.startedAt {
                operation.endedAt = now
                operation.error = "Update interrupted · Refresh to check"
                stored.doorOperation = operation
                stored.collectionReads.removeValue(forKey: "doors")
                try write(stored)
            }
            return stored.snapshot
        }
    }

    /// One locked read-modify-write of the card's command operations, for the widget progress
    /// steps (`HaStateStore+Progress.swift`). It is written only when `body` reports a change.
    func transactCommands<T>(_ body: (inout HaCommandState) throws -> (changed: Bool, value: T))
        throws -> (snapshot: HaStoreSnapshot, value: T) {
        try locked {
            var stored = try read()
            var state = HaCommandState(scope: stored.scope, config: stored.config, readings: stored.readings,
                failures: stored.failures, doorOperation: stored.doorOperation, doorActionRevision: stored.doorActionRevision,
                alarmOperation: stored.alarmOperation, alarmRevision: stored.alarmRevision,
                collectionReads: stored.collectionReads, armCheck: stored.armCheck, lockCheck: stored.lockCheck,
                toldFailures: stored.toldFailures)
            let result = try body(&state)
            if result.changed {
                stored.readings = state.readings; stored.failures = state.failures
                stored.doorOperation = state.doorOperation; stored.doorActionRevision = state.doorActionRevision
                stored.alarmOperation = state.alarmOperation; stored.alarmRevision = state.alarmRevision
                stored.collectionReads = state.collectionReads; stored.armCheck = state.armCheck
                stored.lockCheck = state.lockCheck; stored.toldFailures = state.toldFailures
                try write(stored)
            }
            return (stored.snapshot, result.value)
        }
    }

    /// A single transaction rejects duplicate taps and actions from a previously rendered card.
    /// `retryOf`: the failed temperature change this tap sends once more, itself or not at all.
    public func beginClimateOperation(expectedScope: String, expectedRevision: String, entityID: String,
                                      action: String, resumeID: String? = nil, retryOf: String? = nil, now: Date = .now,
                                      expectedThermostatSelectionRevision: String? = nil) throws -> HaStoreSnapshot? {
        try locked {
            var stored = try read()
            guard stored.scope == expectedScope, stored.climateRevision == expectedRevision,
                  expectedThermostatSelectionRevision == nil ||
                    stored.thermostatSelectionRevision == expectedThermostatSelectionRevision,
                  let config = stored.config, config.hasClimate, config.climateId == entityID,
                  stored.climateOperation?.pending != true,
                  // The intents' own list, so a new action (Auto's rangeUp / rangeDown) cannot be left out.
                  CLIMATE_ACTIONS.contains(action),
                  action != "resume" || (resumeID?.hasPrefix("button.") == true && config.resumeId == resumeID) else { return nil }
            let shown = stored.readings[entityID].flatMap { ClimateState.fromJson($0.json) }
            let request: ClimateSetpointRequest?
            if let retryOf {
                guard let failed = stored.climateOperation, failed.id == retryOf, failed.action == action,
                      failed.entityID == entityID, case .tryAgain? = failed.key, !failed.failureIsOver(at: now) else { return nil }
                request = failed.request
                // What is drawn from here on is after the tap.
                stored.climateKeyTap?.backAt = nil
            } else {
                // What the card showed: the live read before the send replaces it, and may fail.
                request = shown.flatMap { state in
                    climateCommand(state, entityID: entityID, action: action).flatMap { ClimateSetpointRequest($0, from: state) }
                }
            }
            var operation = ClimateOperation(entityID: entityID, action: action, startedAt: now, request: request, mayHaveArrived: false)
            operation.before = shown.map(ClimateSettings.init)
            stored.climateOperation = operation
            stored.climateRevision = UUID().uuidString
            do { try write(stored, climatePhase: .beginSave) }
            catch { throw ClimateOperationPersistenceFailure(phase: .beginSave, underlying: error) }
            return stored.snapshot
        }
    }

    /// Noted before the command leaves, so one that may have been sent is never offered again. False: no longer
    /// this card's command, so it must not be sent.
    public func climateOperationWillSend(expectedScope: String, operationID: String,
                                         command: ClimateCommand, state: ClimateState) throws -> Bool {
        try locked {
            var stored = try read()
            guard stored.scope == expectedScope, var operation = stored.climateOperation,
                  operation.id == operationID, operation.pending else { return false }
            operation.request = ClimateSetpointRequest(command, from: state)
            operation.before = ClimateSettings(state); operation.mayHaveArrived = true
            stored.climateOperation = operation
            try write(stored)
            return true
        }
    }

    /// Try again was pressed, or Mode / Fan soon after it: what comes in its place takes no tap for a while, also when
    /// this one sends nothing. False: this tap itself came too soon after the last, so it does nothing.
    public func climateKeyTapped(expectedScope: String, now: Date = .now) throws -> Bool {
        try locked {
            var stored = try read()
            guard stored.scope == expectedScope, stored.climateKeyTap?.isTooSoon(at: now) != true else { return false }
            stored.climateKeyTap = Self.climateKeyTap(stored, now: now)
            try write(stored)
            return true
        }
    }

    private static func climateKeyTap(_ stored: Stored, now: Date) -> ClimateKeyTap {
        let state = stored.config.flatMap { stored.readings[$0.climateId] }.flatMap { ClimateState.fromJson($0.json) }
        return ClimateKeyTap(place: state?.hasFan == true ? "fan" : "mode", tappedAt: now)
    }

    /// The medium card is about to be drawn: the first drawing after the tap that has the next key in its place.
    public func noteThermostatDrawn(_ card: ThermostatSnapshot, now: Date = .now) throws {
        guard !card.commandPending, card.commandKey != .checkAgain else { return }
        try locked {
            var stored = try read()
            guard stored.scope == card.requestScope, let tap = stored.climateKeyTap, tap.backAt == nil, tap.tappedAt <= now else { return }
            stored.climateKeyTap?.backAt = now
            try write(stored)
        }
    }

    /// Check again was pressed: the next good reading answers a change that may have been carried out.
    public func noteClimateCheck(expectedScope: String, now: Date = .now) throws {
        try locked {
            var stored = try read()
            guard stored.scope == expectedScope, var operation = stored.climateOperation, operation.key == .checkAgain else { return }
            operation.checkAskedAt = now
            stored.climateOperation = operation
            if stored.climateKeyTap?.isTooSoon(at: now) != true { stored.climateKeyTap = Self.climateKeyTap(stored, now: now) }
            try write(stored)
        }
    }

    /// `refused`: Home Assistant answered that it didn't do it (`climateWasRefused`).
    public func finishClimateOperation(expectedScope: String, operationID: String,
                                       error: String?, failureKind: ClimateOperationFailureKind = .generic, refused: Bool = false, now: Date = .now,
                                       expectedThermostatSelectionRevision: String? = nil) throws -> HaStoreSnapshot? {
        try locked {
            var stored = try read()
            guard stored.scope == expectedScope,
                  expectedThermostatSelectionRevision == nil ||
                    stored.thermostatSelectionRevision == expectedThermostatSelectionRevision,
                  var operation = stored.climateOperation,
                  operation.id == operationID, operation.pending else { return nil }
            if let error {
                operation.error = error.isEmpty ? "Couldn't update thermostat" : error
                operation.failureKind = failureKind
                if refused { operation.mayHaveArrived = false }
                operation.failedAt = now
                stored.climateOperation = operation
            } else { stored.climateOperation = nil }
            stored.climateRevision = UUID().uuidString
            do { try write(stored, climatePhase: .finishSave) }
            catch { throw ClimateOperationPersistenceFailure(phase: .finishSave, underlying: error) }
            return stored.snapshot
        }
    }

    /// An interrupted extension cannot leave every control disabled indefinitely. Never retries a command.
    public func expireClimateOperation(now: Date = .now) throws -> HaStoreSnapshot {
        try locked {
            var stored = try read()
            if var operation = stored.climateOperation, operation.pending,
               now.timeIntervalSince(operation.startedAt) > 90 {
                operation.error = "Update interrupted · Refresh to check"
                operation.failureKind = .interrupted
                operation.failedAt = now
                stored.climateOperation = operation
                stored.climateRevision = UUID().uuidString
                try write(stored)
            } else if stored.climateOperation?.failureIsOver(at: now) == true {
                // Its words have had their time. The drawn − / + stay good: nothing about the thermostat changed.
                stored.climateOperation = nil
                try write(stored)
            }
            return stored.snapshot
        }
    }

    /// Alarm and door share one operation: two conflicting security taps cannot execute together.
    /// `jammedRetry`: the tap is the gated Try again of this door's own failed Unlock that left it
    /// jammed; accepted only within its window (`lockJammedUnlockRetryAllowed`), checked here
    /// under the command lock, and marked on the new operation for the send.
    public func beginAlarmOperation(expectedScope: String, expectedRevision: String, entityID: String,
                                    action: String, jammedRetry: Bool = false, now: Date = .now) throws -> HaStoreSnapshot? {
        try locked {
            var stored = try read()
            guard stored.scope == expectedScope, stored.alarmRevision == expectedRevision,
                  let config = stored.config, config.isComplete, stored.alarmOperation?.pending != true,
                  // Safety alerts' Lock retry runs: taps wait for it ("Still locking", F-59), at
                  // most `widgetSafetyRetryStaleAfter` (a retry iOS killed never blocks for good).
                  !alarmRetryActive(stored.alarmOperation, now: now),
                  (AlarmAction(rawValue: action) != nil && config.entityId == entityID)
                    || (LockAction(rawValue: action) != nil && config.hasLock && config.lockId == entityID) else { return nil }
            if jammedRetry {
                guard action == LockAction.unlock.rawValue,
                      lockJammedUnlockRetryAllowed(stored.alarmOperation, entityID: entityID, now: now) else { return nil }
            }
            if var counterpart = stored.doorOperation, counterpart.pending, counterpart.entityID == entityID {
                let age = now.timeIntervalSince(counterpart.startedAt)
                guard age > 90 || age < 0 else { return nil }
                counterpart.endedAt = now
                counterpart.error = "Update interrupted · Refresh to check"
                stored.doorOperation = counterpart
                stored.collectionReads.removeValue(forKey: "doors")
            }
            var operation = AlarmOperation(entityID: entityID, action: action, startedAt: now)
            if jammedRetry {
                operation.jammedRetry = true
                operation.jammedRetryUntil = stored.alarmOperation?.endedAt?.addingTimeInterval(unlockRetryWindow)
            }
            stored.alarmOperation = operation
            if AlarmAction(rawValue: action) != nil { stored.armCheck = nil } else { stored.lockCheck = nil }
            stored.toldFailures?[entityID] = nil
            stored.alarmRevision = UUID().uuidString
            stored.personCommands = (stored.personCommands ?? [:]).adding(action, to: entityID, at: now)
            try write(stored)
            return stored.snapshot
        }
    }

    /// The command a person gave `entityID` at or after `since`. Throws when that can't be read: then
    /// nothing may be sent to it.
    public func personCommand(_ entityID: String, since: Date) throws -> PersonCommand? {
        try locked { try Self.personCommand(entityID, since: since, in: read()) }
    }

    private static func personCommand(_ entityID: String, since: Date, in stored: Stored) throws -> PersonCommand? {
        if let command = stored.personCommands?[entityID], command.at >= since { return command }
        if let lost = stored.personCommandsLostAt, lost >= since { throw CocoaError(.fileReadCorruptFile) }
        return nil
    }

    /// Lets Hearth's own Arm `id` leave now, and keeps that it did. false: a person commanded the panel at or
    /// after `since`. The same Arm may ask again.
    public func claimHearthArm(_ id: String, entityID: String, target: String, since: Date, now: Date = .now) throws -> Bool {
        try locked {
            var stored = try read()
            if try Self.personCommand(entityID, since: since, in: stored) != nil { return false }
            stored.hearthArm = HearthArm(id: id, entityID: entityID, target: target, sentAt: now)
            try write(stored)
            return true
        }
    }

    /// How that Arm's request ended. nil: it never left.
    public func endHearthArm(_ id: String, _ ending: HearthArm.Ending?) throws {
        try locked {
            var stored = try read()
            guard var arm = stored.hearthArm, arm.id == id else { return }
            arm.ending = ending
            stored.hearthArm = ending == nil ? nil : arm
            try write(stored)
        }
    }

    public func hearthArm(_ entityID: String) throws -> HearthArm? {
        try locked { try read().hearthArm.flatMap { $0.entityID == entityID ? $0 : nil } }
    }

    /// Only the command's own validated live replies can update its telemetry while pending.
    public func observeAlarmOperation(expectedScope: String, operationID: String,
                                      reading: HaStateReading) throws -> HaStoreSnapshot? {
        try locked {
            var stored = try read()
            guard stored.scope == expectedScope, let operation = stored.alarmOperation,
                  operation.id == operationID, operation.pending,
                  alarmObservation(reading, entityID: operation.entityID) != nil else { return nil }
            let id = operation.entityID
            if stored.readings[id].map({ $0.checkedAt <= reading.checkedAt }) ?? true {
                stored.readings[id] = reading
            }
            if stored.failures[id].map({ $0.checkedAt <= reading.checkedAt }) ?? false {
                stored.failures.removeValue(forKey: id)
            }
            try write(stored)
            return stored.snapshot
        }
    }

    public func failAlarmOperationRead(expectedScope: String, operationID: String,
                                       message: String, checkedAt: Date = .now) throws -> HaStoreSnapshot? {
        try locked {
            var stored = try read()
            guard stored.scope == expectedScope, let operation = stored.alarmOperation,
                  operation.id == operationID, operation.pending else { return nil }
            let id = operation.entityID
            if (stored.readings[id].map({ $0.checkedAt <= checkedAt }) ?? true)
                && (stored.failures[id].map({ $0.checkedAt <= checkedAt }) ?? true) {
                stored.failures[id] = HaStateFailure(message: message, checkedAt: checkedAt)
            }
            try write(stored)
            return stored.snapshot
        }
    }

    public func finishAlarmOperation(expectedScope: String, operationID: String,
                                     error: String?) throws -> HaStoreSnapshot? {
        try locked {
            var stored = try read()
            guard stored.scope == expectedScope, var operation = stored.alarmOperation,
                  operation.id == operationID, operation.pending else { return nil }
            if let error {
                operation.error = error.isEmpty ? "Couldn't confirm · Refresh to check" : error
                stored.alarmOperation = operation
            } else { stored.alarmOperation = nil }
            stored.alarmRevision = UUID().uuidString
            try write(stored)
            return stored.snapshot
        }
    }

    /// Extension termination cannot leave the card pending forever; expiry never repeats a POST.
    public func expireAlarmOperation(now: Date = .now) throws -> HaStoreSnapshot {
        try locked {
            var stored = try read()
            if var operation = stored.alarmOperation, operation.pending, let step = operation.stepAction,
               now.timeIntervalSince(operation.startedAt) > step.timing.deadline + widgetStepExpiryGrace {
                // A lock step past its deadline that nothing settled: what the newest reading says
                // (jammed, the wrong end), else no answer; held in place.
                let outcome = lockWindowOutcome(step, reading: stored.readings[operation.entityID],
                                                entityID: operation.entityID, dispatchedAt: operation.dispatchedAt)
                operation.outcome = outcome
                operation.endedAt = now
                operation.error = widgetHeldLine(step, outcome).forms[0]
                stored.alarmOperation = operation
                stored.alarmRevision = UUID().uuidString
                try write(stored)
            } else if var operation = stored.alarmOperation, operation.retrying == true, !alarmRetryActive(operation, now: now) {
                // A Safety retry that iOS ended mid-run: the card is the lock's again (N1).
                operation.retrying = false
                stored.alarmOperation = operation
                stored.alarmRevision = UUID().uuidString
                try write(stored)
            } else if var operation = stored.alarmOperation, operation.pending,
               now.timeIntervalSince(operation.startedAt) > 90 {
                operation.error = "Update interrupted · Refresh to check"
                stored.alarmOperation = operation
                stored.alarmRevision = UUID().uuidString
                try write(stored)
            }
            return stored.snapshot
        }
    }

    private var file: URL { directory.appendingPathComponent("ha-state.json") }
    private func read() throws -> Stored {
        #if DEBUG
        if let maximumProbeBytes {
            let stored = try JSONDecoder().decode(Stored.self,
                from: readExistingProbeState(maximumBytes: maximumProbeBytes))
            guard stored.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
            return stored
        }
        #endif
        guard FileManager.default.fileExists(atPath: file.path) else {
            let initial = Stored(config: initialConfig, scope: initialScope, readings: [:])
            try write(initial)
            return initial
        }
        var stored = try JSONDecoder().decode(Stored.self, from: Data(contentsOf: file))
        guard stored.version == 1 else { throw CocoaError(.fileReadCorruptFile) }
        // Only a missing legacy key migrates. Persist under the same lock before exporting an origin.
        let migrates = stored.thermostatSelectionRevision == nil
        if migrates { stored.thermostatSelectionRevision = UUID().uuidString }
        // No tap in it can be newer than the file. Kept, so a run that starts after that isn't held up.
        let lost = stored.personCommandsLostAt == .distantFuture
        if lost {
            stored.personCommandsLostAt = try FileManager.default.attributesOfItem(atPath: file.path)[.modificationDate] as? Date ?? Date()
        }
        if migrates || lost { try write(stored) }
        return stored
    }
    #if DEBUG
    /// Called only by read() while ha-state.lock is held. Opening never creates or follows a link.
    private func readExistingProbeState(maximumBytes: Int) throws -> Data {
        guard maximumBytes > 0, maximumBytes <= 4 * 1024 * 1024 else { throw CocoaError(.fileReadCorruptFile) }
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard (info.st_mode & mode_t(S_IFMT)) == mode_t(S_IFREG) else { throw CocoaError(.fileReadCorruptFile) }
        // The actual read is limit+1 even if the file grows after fstat; no unbounded Data initializer.
        var data = Data(count: maximumBytes + 1)
        var received = 0
        while received < data.count {
            let remaining = data.count - received
            let amount = data.withUnsafeMutableBytes { bytes in
                #if canImport(Darwin)
                Darwin.read(descriptor, bytes.baseAddress!.advanced(by: received), remaining)
                #else
                Glibc.read(descriptor, bytes.baseAddress!.advanced(by: received), remaining)
                #endif
            }
            if amount < 0 {
                if errno == EINTR { continue }
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            if amount == 0 { break }
            received += amount
        }
        guard received <= maximumBytes else { throw CocoaError(.fileReadCorruptFile) }
        data.count = received
        return data
    }
    #endif
    private func write(_ stored: Stored, climatePhase: ClimateOperationPersistencePhase? = nil) throws {
        let staged = directory.appendingPathComponent(".ha-state-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: staged) }
        var stored = stored
        stored.alarmOperation = stored.standingAlarmOperation
        let data = try JSONEncoder().encode(stored)
        if let climatePhase, let climateWriter { try climateWriter(climatePhase, data, staged) }
        else { try data.write(to: staged, options: .withoutOverwriting) }
        try protect(staged, permissions: 0o600)
        // Protection is established before this single commit point. A failure leaves old data intact.
        guard rename(staged.path, file.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
    private func protect(_ url: URL, permissions: Int) throws {
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: permissions]
        #if os(iOS)
        attributes[.protectionKey] = FileProtectionType.completeUntilFirstUserAuthentication
        #endif
        try FileManager.default.setAttributes(attributes, ofItemAtPath: url.path)
    }
    private func locked<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try protect(directory, permissions: 0o700)
        let lockURL = directory.appendingPathComponent("ha-state.lock")
        let descriptor = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(descriptor) }
        try protect(lockURL, permissions: 0o600)
        while flock(descriptor, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        return try body()
    }
}
