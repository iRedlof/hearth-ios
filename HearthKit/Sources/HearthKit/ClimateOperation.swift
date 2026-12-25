import Foundation

public enum ClimateOperationPersistencePhase: Sendable, Equatable { case beginSave, finishSave }
public struct ClimateOperationPersistenceFailure: Error {
    public let phase: ClimateOperationPersistencePhase
    public let underlying: any Error
    public init(phase: ClimateOperationPersistencePhase, underlying: any Error) {
        self.phase = phase; self.underlying = underlying
    }
}

public enum ClimateOperationFailureKind: String, Codable, Sendable, Equatable {
    case generic, interrupted
}

/// Command feedback is separate from telemetry: service acknowledgement is not a temperature reading.
public struct ClimateOperation: Codable, Sendable, Equatable {
    public var id: String
    public var entityID: String
    public var action: String
    public var startedAt: Date
    public var error: String?
    public var failureKind: ClimateOperationFailureKind?
    /// The temperature change it sends; nil for a mode, fan or Resume, and before anything was read.
    public var request: ClimateSetpointRequest?
    /// False until just before the command leaves, and again once Home Assistant refused it. True: it may have been
    /// carried out, also when iOS stopped Hearth in between, so it is never sent again (QA-469).
    public var mayHaveArrived: Bool?
    /// What the thermostat was set to before the command.
    public var before: ClimateSettings?
    public var failedAt: Date?
    /// The person's last Check again since it failed.
    public var checkAskedAt: Date?
    public var pending: Bool { error == nil }
    public init(entityID: String, action: String, startedAt: Date, id: String = UUID().uuidString,
                error: String? = nil, failureKind: ClimateOperationFailureKind? = nil,
                request: ClimateSetpointRequest? = nil, mayHaveArrived: Bool? = nil) {
        self.id = id; self.entityID = entityID; self.action = action
        self.startedAt = startedAt; self.error = error
        self.failureKind = error == nil ? nil : failureKind ?? .generic
        self.request = request; self.mayHaveArrived = mayHaveArrived
    }
    private enum CodingKeys: String, CodingKey { case id, entityID, action, startedAt, error, failureKind, request, mayHaveArrived, before, failedAt, checkAskedAt }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        entityID = try values.decode(String.self, forKey: .entityID)
        action = try values.decode(String.self, forKey: .action)
        startedAt = try values.decode(Date.self, forKey: .startedAt)
        error = try values.decodeIfPresent(String.self, forKey: .error)
        let kind = try values.decodeIfPresent(ClimateOperationFailureKind.self, forKey: .failureKind)
        failureKind = error == nil ? nil : kind ?? .generic
        request = try values.decodeIfPresent(ClimateSetpointRequest.self, forKey: .request)
        mayHaveArrived = try values.decodeIfPresent(Bool.self, forKey: .mayHaveArrived)
        before = try values.decodeIfPresent(ClimateSettings.self, forKey: .before)
        failedAt = try values.decodeIfPresent(Date.self, forKey: .failedAt)
        checkAskedAt = try values.decodeIfPresent(Date.self, forKey: .checkAskedAt)
    }
}

public func climateApplyingOperation(_ snapshot: ThermostatSnapshot, _ operation: ClimateOperation?) -> ThermostatSnapshot {
    guard let operation else { return snapshot }
    var result = snapshot
    result.commandPending = operation.pending
    result.commandError = operation.error
    if operation.pending {
        switch operation.action {
        case "heatUp", "heatDown": result.commandFeedback = "Updating heat…"
        case "coolUp", "coolDown": result.commandFeedback = "Updating cool…"
        case "rangeUp", "rangeDown": result.commandFeedback = "Updating Auto…"
        case "mode": result.commandFeedback = "Updating mode…"
        case "fan": result.commandFeedback = "Updating fan…"
        case "resume": result.commandFeedback = "Resuming schedule…"
        default: result.commandFeedback = "Updating…"
        }
        result.canAdjustHeatUp = false; result.canAdjustHeatDown = false
        result.canAdjustCoolUp = false; result.canAdjustCoolDown = false
        result.canShiftRangeUp = false; result.canShiftRangeDown = false
        result.canPickMode = false; result.canPickFan = false; result.canResume = false
    } else {
        result.commandKey = operation.key
        result.commandFeedback = operation.key == .checkAgain ? climateNoAnswer : climateDidntChange
    }
    return result
}
