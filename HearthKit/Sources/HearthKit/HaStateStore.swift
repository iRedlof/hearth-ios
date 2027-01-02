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
    /// Arm in Disarm's place on the Alarm card (`KeyHold`).
    public let armHold: KeyHold?
    /// Disarm in the place of "Check again" there.
    public let disarmHold: KeyHold?
    /// The front door's Unlock and the garage's Open in another key's place.
    public let lockHold: KeyHold?
    public let garageHold: KeyHold?
    /// The garage's Close there.
    public let closeHold: KeyHold?
    /// The front door's Lock in Unlock's place.
    public let relockHold: KeyHold?
    /// What accepted Arms still owe (`ArmNotice`).
    public let armNotices: [ArmNotice]
    /// When the last Arm or Disarm ended, however it ended: its card is drawn again for two minutes (`addingAlarmStep`).
    public let alarmEndedAt: Date?
    /// When the front door's last step ended: its card is drawn again a few times (`lockEndRedraws`). Not set by the end of a
    /// Safety alerts' retry, nor when a command from the doors list ends a step older than 90 s.
    public let lockEndedAt: Date?
    /// Safety alerts' Lock retry that a Disarm ended.
    public let lockRetryLeft: LockRetryLeft?
    /// An Arm the home never answered.
    public let lateArm: LateArm?
    /// A Disarm stopped a Goodnight.
    public let goodnightStopped: GoodnightStopMark?

    /// Also permits an in-memory Settings runtime to supply a coherent, empty-cache context.
    public init(config: HaConfig?, scope: String, readings: [String: HaStateReading] = [:],
                climateRevision: String = "initial", climateOperation: ClimateOperation? = nil,
                alarmRevision: String = "initial", alarmOperation: AlarmOperation? = nil,
                failures: [String: HaStateFailure] = [:], collectionRevision: String = "initial",
                collectionCaches: [String: HaCollectionCache] = [:], doorOperation: DoorOperation? = nil,
                doorActionRevision: String = "initial", thermostatSelectionRevision: String? = nil, armHold: KeyHold? = nil,
                disarmHold: KeyHold? = nil,
                lockHold: KeyHold? = nil, garageHold: KeyHold? = nil, closeHold: KeyHold? = nil, relockHold: KeyHold? = nil,
                armNotices: [ArmNotice] = [], alarmEndedAt: Date? = nil, lockEndedAt: Date? = nil,
                lockRetryLeft: LockRetryLeft? = nil, lateArm: LateArm? = nil, goodnightStopped: GoodnightStopMark? = nil) {
        self.config = config; self.scope = scope; self.readings = readings
        self.climateRevision = climateRevision; self.climateOperation = climateOperation
        self.alarmRevision = alarmRevision; self.alarmOperation = alarmOperation
        self.failures = failures; self.collectionRevision = collectionRevision
        self.collectionCaches = collectionCaches; self.doorOperation = doorOperation
        self.doorActionRevision = doorActionRevision
        self.thermostatSelectionRevision = thermostatSelectionRevision
        self.armHold = armHold; self.disarmHold = disarmHold; self.lockHold = lockHold; self.garageHold = garageHold
        self.closeHold = closeHold; self.relockHold = relockHold
        self.armNotices = armNotices; self.alarmEndedAt = alarmEndedAt; self.lockEndedAt = lockEndedAt
        self.lockRetryLeft = lockRetryLeft; self.lateArm = lateArm; self.goodnightStopped = goodnightStopped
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
        /// When Goodnight's last Close left, per garage.
        var goodnightCloses: [String: Date]?
        var armHold: KeyHold?
        var disarmHold: KeyHold?
        var lockHold: KeyHold?
        var garageHold: KeyHold?
        var closeHold: KeyHold?
        var relockHold: KeyHold?
        var armNotices: [ArmNotice] = []
        var alarmEndedAt: Date?
        var lockEndedAt: Date?
        var lockRetryLeft: LockRetryLeft?
        var disarmRevisions: DisarmRevisions?
        var lateArm: LateArm?
        /// A Disarm stopped a Goodnight, for the card (`GoodnightStopMark`).
        var goodnightStopped: GoodnightStopMark?
        /// A Disarm had no answer and "Check again" brought the key back: the next one is `AlarmOperation.afterUnanswered`.
        var disarmUnanswered: Bool?
        /// The last Disarm the card's key began, for a Goodnight that is still running (`GoodnightDisarmWatch`).
        var disarmBegun: String?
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
            case collectionRevision, collectionCaches, collectionReads, carRouteReadPrefix, carReadLease, doorOperation, doorActionRevision, armHold, disarmHold, lockHold, garageHold, armNotices, alarmEndedAt, lockEndedAt
            case closeHold, relockHold, goodnightCloses, lockRetryLeft, disarmRevisions, lateArm, disarmUnanswered, disarmBegun, goodnightStopped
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
            alarmRevision = try values.decodeIfPresent(String.self, forKey: .alarmRevision) ?? "legacy"
            alarmOperation = try values.decodeIfPresent(AlarmOperation.self, forKey: .alarmOperation)
            failures = try values.decodeIfPresent([String: HaStateFailure].self, forKey: .failures) ?? [:]
            collectionRevision = try values.decodeIfPresent(String.self, forKey: .collectionRevision) ?? "legacy"
            collectionCaches = try values.decodeIfPresent([String: HaCollectionCache].self, forKey: .collectionCaches) ?? [:]
            collectionReads = try values.decodeIfPresent([String: String].self, forKey: .collectionReads) ?? [:]
            carRouteReadPrefix = try values.decodeIfPresent(String.self, forKey: .carRouteReadPrefix)
            carReadLease = try values.decodeIfPresent(CarReadLease.self, forKey: .carReadLease)
            doorOperation = try values.decodeIfPresent(DoorOperation.self, forKey: .doorOperation)
            // A deterministic legacy value remains stable across processes and is persisted on the next mutation.
            // Old collection-revision callbacks do not accidentally become fresh command origins.
            doorActionRevision = try values.decodeIfPresent(String.self, forKey: .doorActionRevision)
                ?? "door-action-legacy:\(scope):\(collectionRevision)"
            guard !doorActionRevision.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            // Like the notices below: unreadable, it costs only itself.
            goodnightCloses = try? values.decodeIfPresent([String: Date].self, forKey: .goodnightCloses)
            armHold = try values.decodeIfPresent(KeyHold.self, forKey: .armHold)
            disarmHold = try values.decodeIfPresent(KeyHold.self, forKey: .disarmHold)
            lockHold = try values.decodeIfPresent(KeyHold.self, forKey: .lockHold)
            garageHold = try values.decodeIfPresent(KeyHold.self, forKey: .garageHold)
            closeHold = try? values.decodeIfPresent(KeyHold.self, forKey: .closeHold)
            relockHold = try? values.decodeIfPresent(KeyHold.self, forKey: .relockHold)
            // One this version can't read must not cost the home's whole record.
            armNotices = (try? values.decodeIfPresent([ArmNotice].self, forKey: .armNotices)) ?? []
            alarmEndedAt = try? values.decodeIfPresent(Date.self, forKey: .alarmEndedAt)
            lockEndedAt = try? values.decodeIfPresent(Date.self, forKey: .lockEndedAt)
            lockRetryLeft = try? values.decodeIfPresent(LockRetryLeft.self, forKey: .lockRetryLeft)
            disarmRevisions = try? values.decodeIfPresent(DisarmRevisions.self, forKey: .disarmRevisions)
            lateArm = try? values.decodeIfPresent(LateArm.self, forKey: .lateArm)
            goodnightStopped = try? values.decodeIfPresent(GoodnightStopMark.self, forKey: .goodnightStopped)
            disarmUnanswered = try? values.decodeIfPresent(Bool.self, forKey: .disarmUnanswered)
            disarmBegun = try? values.decodeIfPresent(String.self, forKey: .disarmBegun)
        }
        /// Before each write: once the card's Disarm has ended, however it ended, Goodnight's notices know when.
        mutating func noteDisarmEnd() {
            if let operation = alarmOperation, operation.pending, operation.action == AlarmAction.disarm.rawValue { return }
            // An end without a time of its own, as when another door is chosen meanwhile: now.
            armNotices = armNotices.map { notice in
                notice.disarmEnded(at: alarmEndedAt.flatMap { $0 > notice.disarmedAt ?? .distantPast ? $0 : nil } ?? .now)
            }
        }
        /// Before each write: this phone's own Arm has left (`KeyHold.ownArmSent`), or the alarm has read armed or disarmed since.
        mutating func noteOwnArm() {
            if let arm = alarmOperation, arm.pending, AlarmAction(rawValue: arm.action)?.isArm == true, let sent = arm.dispatchedAt {
                disarmHold = (disarmHold ?? KeyHold()).ownArm(sent: sent)
            }
            guard let sent = disarmHold?.ownArmSent, let id = config?.entityId, let reading = readings[id], reading.checkedAt >= sent,
                  let state = alarmObservation(reading, entityID: id)?.state, state == "disarmed" || state.hasPrefix("armed_") else { return }
            disarmHold = disarmHold?.ownArm(sent: nil)
        }
        var snapshot: HaStoreSnapshot {
            HaStoreSnapshot(config: config, scope: scope, readings: readings,
                climateRevision: climateRevision, climateOperation: climateOperation,
                alarmRevision: alarmRevision, alarmOperation: alarmOperation, failures: failures,
                collectionRevision: collectionRevision, collectionCaches: collectionCaches, doorOperation: doorOperation,
                doorActionRevision: doorActionRevision, thermostatSelectionRevision: thermostatSelectionRevision, armHold: armHold,
                disarmHold: disarmHold, lockHold: lockHold, garageHold: garageHold, closeHold: closeHold, relockHold: relockHold, armNotices: armNotices, alarmEndedAt: alarmEndedAt,
                lockEndedAt: lockEndedAt, lockRetryLeft: lockRetryLeft, lateArm: lateArm, goodnightStopped: goodnightStopped)
        }
        var holds: AlarmKeyHolds {
            get {
                var holds = AlarmKeyHolds()
                holds.arm = armHold ?? holds.arm; holds.disarm = disarmHold ?? holds.disarm
                holds.lock = lockHold ?? holds.lock; holds.garage = garageHold ?? holds.garage
                holds.close = closeHold ?? holds.close; holds.relock = relockHold ?? holds.relock
                return holds
            }
            set { armHold = newValue.arm; disarmHold = newValue.disarm; lockHold = newValue.lock; garageHold = newValue.garage; closeHold = newValue.close; relockHold = newValue.relock }
        }
        /// The card's next number in the course of its Lock or Unlock: a Disarm still counts from the ones before it.
        mutating func renumberInDoorStep() {
            let old = alarmRevision
            alarmRevision = UUID().uuidString
            disarmRevisions = .inDoorStep(newest: alarmRevision, before: old, disarmRevisions)
        }
        /// A tap on a key that can be held: whether it is, which then lasts longer.
        static func held(_ hold: inout KeyHold?, at date: Date, unnoted: TimeInterval? = nil) -> Bool {
            guard let next = hold?.newTapped(at: date, unnoted: unnoted) else { return false }
            hold = next
            return true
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

    public func doorServiceGate(entityID: String, waits: Bool = true) -> HaDoorServiceGate {
        HaDoorServiceGate(directory: directory, entityID: entityID, waits: waits)
    }

    func disarmMark() throws -> HaDisarmMark {
        HaDisarmMark(operationID: try locked { try read().disarmBegun })
    }

    /// Whether Goodnight's Close may leave now: no card's command for this garage is running or left less than a minute
    /// ago, and no Close of Goodnight's. Written down before the request leaves, so a second run sees it.
    func claimGoodnightClose(_ entityID: String, now: Date) throws -> Bool {
        try locked {
            var stored = try read()
            func recent(_ date: Date, _ limit: TimeInterval = 60) -> Bool { abs(now.timeIntervalSince(date)) < limit }
            if let card = stored.doorOperation, card.entityID == entityID,
               let left = card.dispatchedAt ?? (card.pending || card.delivered ? card.startedAt : nil),
               recent(left, card.pending ? 90 : 60) { return false }
            let closes = (stored.goodnightCloses ?? [:]).filter { recent($0.value) }
            guard closes[entityID] == nil else { return false }
            stored.goodnightCloses = closes.merging([entityID: now]) { $1 }
            try write(stored)
            return true
        }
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
        }
        if stored.config?.climateId != config?.climateId || stored.config?.resumeId != config?.resumeId
            || config == nil || !haSameConnection(stored.config, config) {
            stored.climateRevision = UUID().uuidString
            stored.climateOperation = nil
        }
        if connectionChanged || stored.config?.entityId != config?.entityId {
            stored.armNotices = stored.armNotices.map { $0.deciding(.silent) }
        }
        if stored.config?.entityId != config?.entityId || stored.config?.lockId != config?.lockId
            || config == nil || !haSameConnection(stored.config, config) {
            stored.alarmRevision = UUID().uuidString
            stored.alarmOperation = nil
            stored.lockRetryLeft = nil
            stored.lateArm = nil
            stored.goodnightStopped = nil
            stored.disarmUnanswered = nil
            stored.disarmHold = stored.disarmHold?.ownArm(sent: nil)
        }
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
            let recoveryMessage = kind == "car" && failure.code == 401 && !beaconNeedsSignIn(message)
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
            // Close has just come where another key stood: nothing is written.
            if action == .close, stored.closeHold?.holds(at: now) == true { return nil }
            if action == .open {
                if Stored.held(&stored.garageHold, at: now, unnoted: KeyHold.doorHolds) { try write(stored); return nil }
            } else if action != .lock { stored.garageHold = (stored.garageHold ?? KeyHold()).oldTapped() }
            if action == .open || action == .stop { stored.closeHold = (stored.closeHold ?? KeyHold()).oldTapped() }
            if var counterpart = stored.alarmOperation, counterpart.pending, counterpart.entityID == entityID {
                let age = now.timeIntervalSince(counterpart.startedAt)
                guard age > 90 || age < 0 else { return nil }
                counterpart.error = "Update interrupted · Refresh to check"
                stored.alarmOperation = counterpart
                stored.renumberInDoorStep()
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
                collectionReads: stored.collectionReads, armNotices: stored.armNotices, alarmEndedAt: stored.alarmEndedAt,
                lockEndedAt: stored.lockEndedAt, armHold: stored.armHold, disarmHold: stored.disarmHold, lockHold: stored.lockHold,
                garageHold: stored.garageHold, closeHold: stored.closeHold, relockHold: stored.relockHold, disarmRevisions: stored.disarmRevisions, lateArm: stored.lateArm,
                disarmUnanswered: stored.disarmUnanswered, goodnightStopped: stored.goodnightStopped)
            let result = try body(&state)
            if result.changed {
                stored.readings = state.readings; stored.failures = state.failures
                stored.doorOperation = state.doorOperation; stored.doorActionRevision = state.doorActionRevision
                stored.alarmOperation = state.alarmOperation; stored.alarmRevision = state.alarmRevision
                stored.collectionReads = state.collectionReads
                stored.armNotices = state.armNotices; stored.alarmEndedAt = state.alarmEndedAt; stored.armHold = state.armHold
                stored.disarmHold = state.disarmHold
                stored.lockEndedAt = state.lockEndedAt; stored.lockHold = state.lockHold; stored.garageHold = state.garageHold
                stored.closeHold = state.closeHold; stored.relockHold = state.relockHold
                stored.disarmRevisions = state.disarmRevisions
                stored.lateArm = state.lateArm; stored.disarmUnanswered = state.disarmUnanswered
                stored.goodnightStopped = state.goodnightStopped
                try write(stored)
            }
            return (stored.snapshot, result.value)
        }
    }

    /// A single transaction rejects duplicate taps and actions from a previously rendered card.
    public func beginClimateOperation(expectedScope: String, expectedRevision: String, entityID: String,
                                      action: String, resumeID: String? = nil, now: Date = .now,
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
            stored.climateOperation = ClimateOperation(entityID: entityID, action: action, startedAt: now)
            stored.climateRevision = UUID().uuidString
            do { try write(stored, climatePhase: .beginSave) }
            catch { throw ClimateOperationPersistenceFailure(phase: .beginSave, underlying: error) }
            return stored.snapshot
        }
    }

    public func finishClimateOperation(expectedScope: String, operationID: String,
                                       error: String?, failureKind: ClimateOperationFailureKind = .generic,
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
                stored.climateOperation = operation
                stored.climateRevision = UUID().uuidString
                try write(stored)
            }
            return stored.snapshot
        }
    }

    /// Alarm and door share one operation: two conflicting security taps cannot execute together. Only a Disarm takes the place of a
    /// running Lock or Unlock: one that hasn't left then never leaves, and its task writes nothing more.
    /// `jammedRetry`: the tap is the gated Try again of this door's own failed Unlock that left it
    /// jammed; accepted only within its window (`lockJammedUnlockRetryAllowed`), checked here
    /// under the command lock, and marked on the new operation for the send.
    /// `seen`: the alarm as this tap has just read it, because its Disarm rests (`beginAlarmTap`). Kept only if the Disarm begins.
    public func beginAlarmOperation(expectedScope: String, expectedRevision: String, entityID: String,
                                    action: String, jammedRetry: Bool = false, owesNotice: Bool = false,
                                    seen: HaStateReading? = nil, now: Date = .now) throws -> HaStoreSnapshot? {
        try locked {
            var stored = try read()
            let isDisarm = action == AlarmAction.disarm.rawValue, isDoor = LockAction(rawValue: action) != nil
            let running = stored.alarmOperation.flatMap { $0.pending ? $0 : nil }, overtakes = isDisarm && running?.stepAction != nil
            guard stored.scope == expectedScope,
                  stored.alarmRevision == expectedRevision
                    || (isDisarm && stored.disarmRevisions?.accepts(expectedRevision, newest: stored.alarmRevision) == true),
                  let config = stored.config, config.isComplete, running == nil || overtakes,
                  // Safety alerts' Lock retry runs: taps wait for it ("Still locking", F-59), at
                  // most `widgetSafetyRetryStaleAfter` (a retry iOS killed never blocks for good).
                  // Only a Disarm takes its place: no Lock of it leaves after that.
                  isDisarm || !alarmRetryActive(stored.alarmOperation, now: now),
                  !isDoor || stored.lockRetryLeft?.holdsDoor(at: now) != true,
                  (AlarmAction(rawValue: action) != nil && config.entityId == entityID)
                    || (LockAction(rawValue: action) != nil && config.hasLock && config.lockId == entityID) else { return nil }
            if jammedRetry {
                guard action == LockAction.unlock.rawValue,
                      lockJammedUnlockRetryAllowed(stored.alarmOperation, entityID: entityID, now: now) else { return nil }
            }
            let panelAction = AlarmAction(rawValue: action)
            if panelAction == .disarm, let seen, seen.entityID == entityID, stored.readings[entityID].map({ $0.checkedAt <= seen.checkedAt }) ?? true {
                stored.readings[entityID] = seen
                stored.failures.removeValue(forKey: entityID)
            }
            if panelAction == .disarm, stored.snapshot.disarmRests(at: now) { return nil }     // nothing is written
            if action == LockAction.lock.rawValue, stored.relockHold?.holds(at: now) == true { return nil }       // the same
            let held = switch action {
            case LockAction.unlock.rawValue: Stored.held(&stored.lockHold, at: now, unnoted: KeyHold.doorHolds)
            case LockAction.lock.rawValue, AlarmAction.disarm.rawValue: false
            default: Stored.held(&stored.armHold, at: now)
            }
            if held { try write(stored); return nil }
            if panelAction == .disarm { stored.armHold = (stored.armHold ?? KeyHold()).oldTapped() }
            // However late the card comes that has Disarm where Arm is tapped now, it rests from then on.
            if panelAction?.isArm == true { stored.disarmHold = (stored.disarmHold ?? KeyHold()).oldTapped() }
            else if panelAction != nil { stored.disarmHold = stored.disarmHold?.forgettingOld() }
            if action == LockAction.lock.rawValue { stored.lockHold = (stored.lockHold ?? KeyHold()).oldTapped() }
            if action == LockAction.unlock.rawValue { stored.relockHold = (stored.relockHold ?? KeyHold()).oldTapped() }
            if var counterpart = stored.doorOperation, counterpart.pending, counterpart.entityID == entityID {
                let age = now.timeIntervalSince(counterpart.startedAt)
                guard age > 90 || age < 0 else { return nil }
                counterpart.endedAt = now
                counterpart.error = "Update interrupted · Refresh to check"
                stored.doorOperation = counterpart
                stored.collectionReads.removeValue(forKey: "doors")
            }
            if isDoor {
                stored.lockRetryLeft = nil
            } else if let lock = stored.alarmOperation, alarmRetryActive(lock, now: now) || (overtakes && lock.dispatchedAt != nil) {
                stored.lockRetryLeft = LockRetryLeft(lock, at: now)
            }
            var operation = AlarmOperation(entityID: entityID, action: action, startedAt: now)
            if jammedRetry {
                operation.jammedRetry = true
                operation.jammedRetryUntil = stored.alarmOperation?.endedAt?.addingTimeInterval(unlockRetryWindow)
            }
            if let panelAction {
                if panelAction.isArm || stored.snapshot.lateArmIsOver(at: now) { stored.lateArm = nil }
                // Behind such a record only the siren's card has Disarm, any other has "Check again". A newer reading may be in the store already,
                // and that card still on screen with the same number: so what the store reads now decides nothing here.
                if panelAction == .disarm, let last = stored.alarmOperation, last.isUnsentDisarm || last.isUnansweredDisarm {
                    operation.onlyGoingOff = true
                }
                if panelAction == .disarm, stored.disarmUnanswered == true || stored.alarmOperation?.isUnansweredDisarm == true { operation.afterUnanswered = true }
                stored.disarmUnanswered = nil
                stored.disarmHold = stored.disarmHold?.ownArm(sent: nil)
                if panelAction == .disarm { stored.disarmBegun = operation.id }
                // The first Disarm stopped it; another one of the same run changes nothing about that.
                if panelAction == .disarm, let stopped = stored.armNotices.first(where: { $0.decision == nil && $0.sentAt == nil && $0.runs(at: now) }),
                   stored.goodnightStopped?.run != stopped.operationID {
                    stored.goodnightStopped = GoodnightStopMark(run: stopped.operationID, at: now)
                }
                stored.armNotices = stored.armNotices.map { $0.overtaken(at: now, byDisarm: panelAction == .disarm) }
                if panelAction.isArm, owesNotice {
                    stored.armNotices.append(ArmNotice(operation, exitDelay: stored.readings[entityID].flatMap { alarmExitDelay($0.json) }))
                }
            }
            stored.alarmOperation = operation
            let old = stored.alarmRevision
            stored.alarmRevision = UUID().uuidString
            if isDoor { stored.disarmRevisions = DisarmRevisions(newest: stored.alarmRevision, before: old) }       // the card before is still on screen
            try write(stored)
            return stored.snapshot
        }
    }

    /// The Alarm widget hands over these cards: whether a key that is held takes another's place with them. Written only when that changes.
    @discardableResult public func noteAlarmKeys(_ cards: [(at: Date, card: AlarmSnapshot)], now: Date = .now) throws -> AlarmKeyHolds {
        try locked {
            var stored = try read()
            let next = stored.holds.drawing(cards, now: now)
            guard next != stored.holds else { return next }
            stored.holds = next
            try write(stored)
            return next
        }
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
                                     error: String?, now: Date = .now) throws -> HaStoreSnapshot? {
        try locked {
            var stored = try read()
            guard stored.scope == expectedScope, var operation = stored.alarmOperation,
                  operation.id == operationID, operation.pending else { return nil }
            let isDoorStep = operation.stepAction != nil
            if isDoorStep { stored.lockEndedAt = now }
            if let error {
                operation.error = error.isEmpty ? "Couldn't confirm · Refresh to check" : error
                stored.alarmOperation = operation
            } else { stored.alarmOperation = nil }
            if isDoorStep { stored.renumberInDoorStep() } else { stored.alarmRevision = UUID().uuidString }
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
                stored.lockEndedAt = now
                stored.alarmOperation = operation
                stored.renumberInDoorStep()
                try write(stored)
            } else if var operation = stored.alarmOperation, operation.retrying == true, !alarmRetryActive(operation, now: now) {
                // A Safety retry that iOS ended mid-run: the card is the lock's again (N1).
                operation.retrying = false
                stored.alarmOperation = operation
                stored.renumberInDoorStep()
                try write(stored)
            } else if var operation = stored.alarmOperation, operation.pending,
               now.timeIntervalSince(operation.startedAt) > alarmStepLimit {
                stored.lateArm = LateArm.after(operation, answered: operation.dispatchedAt == nil, at: now, stored.lateArm)
                operation.endUnanswered()
                stored.alarmEndedAt = now
                stored.alarmOperation = operation
                // While the alarm goes off the picture planned for this moment has Disarm again (`disarmAgain`). Its number stays, or the first
                // tap on it would be refused: the key's action comes through here before it begins.
                let goesOff = stored.readings[operation.entityID].flatMap { alarmObservation($0, entityID: operation.entityID) }?.state == "triggered"
                if !operation.isUnansweredDisarm || !goesOff { stored.alarmRevision = UUID().uuidString }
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
        if stored.thermostatSelectionRevision == nil {
            stored.thermostatSelectionRevision = UUID().uuidString
            try write(stored)
        }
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
        stored.noteOwnArm()
        stored.noteDisarmEnd()
        stored.goodnightStopped = stored.goodnightStopped?.settled(by: stored.readings, config: stored.config)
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
