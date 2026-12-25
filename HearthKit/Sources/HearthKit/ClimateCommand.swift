import Foundation

public struct ClimateCommand: Sendable, Equatable {
    public let domain: String
    public let service: String
    public let entityID: String
    public let temperatures: [String: Double]
    public let optionKey: String?
    public let option: String?
}

/// Setpoint actions whose meaning depends on the mode the tap was drawn for (single vs range).
public let CLIMATE_DIRECTIONAL_ACTIONS: Set<String> =
    ["heatUp", "heatDown", "coolUp", "coolDown", "rangeUp", "rangeDown"]
/// Every action a climate intent may run; anything else is refused before reading.
let CLIMATE_ACTIONS: Set<String> = CLIMATE_DIRECTIONAL_ACTIONS.union(["resume", "mode", "fan"])

/// Validates both the displayed action and the latest device capabilities.
public func climateCommand(_ state: ClimateState, entityID: String, action: String,
                           resumeID: String = "", option: String? = nil) -> ClimateCommand? {
    guard entityID.hasPrefix("climate."), state.isAvailable else { return nil }
    switch action {
    case "heatUp", "heatDown", "coolUp", "coolDown":
        let side: ClimateSide = action.hasPrefix("heat") ? .heat : .cool
        guard let values = setpointNudge(state, side: side, by: action.hasSuffix("Up") ? 1 : -1) else { return nil }
        return ClimateCommand(domain: "climate", service: "set_temperature", entityID: entityID,
            temperatures: values, optionKey: nil, option: nil)
    case "rangeUp", "rangeDown":
        // Both ends move together, so the Auto gap is kept; refused when either end would leave the limits.
        guard let next = rangeShift(state, by: action == "rangeUp" ? 1 : -1) else { return nil }
        return ClimateCommand(domain: "climate", service: "set_temperature", entityID: entityID,
            temperatures: ["target_temp_low": next.low, "target_temp_high": next.high], optionKey: nil, option: nil)
    case "resume":
        guard resumeID.hasPrefix("button.") else { return nil }
        return ClimateCommand(domain: "button", service: "press", entityID: resumeID,
            temperatures: [:], optionKey: nil, option: nil)
    case "mode", "fan":
        guard let option, climateOptions(state, kind: action).contains(option),
              option != (action == "fan" ? state.fanMode : state.mode) else { return nil }
        return ClimateCommand(domain: "climate", service: action == "fan" ? "set_fan_mode" : "set_hvac_mode",
            entityID: entityID, temperatures: [:], optionKey: action == "fan" ? "fan_mode" : "hvac_mode", option: option)
    default: return nil
    }
}

/// A scope change during the live read invalidates a command before dispatch.
/// `retrying`: this is Try again. It sends that same change, or nothing when the live read says it is no longer wanted.
/// `willSend` runs last before the send, with the temperature change being sent; false or an error sends nothing.
@discardableResult
public func executeClimateAction(entityID: String, action: String, resumeID: String = "", option: String? = nil,
                                 expectedMode: String? = nil, retrying: ClimateSetpointRequest? = nil,
                                 isCurrent: @Sendable () -> Bool,
                                 read: @Sendable () async throws -> ClimateState?,
                                 willSend: @Sendable (ClimateSetpointRequest?) throws -> Bool = { _ in true },
                                 send: @Sendable (ClimateCommand) async throws -> Void) async throws -> Bool {
    guard CLIMATE_ACTIONS.contains(action), isCurrent() else { return false }
    try Task.checkCancellation()
    guard let state = try await read(), isCurrent() else { return false }
    if CLIMATE_DIRECTIONAL_ACTIONS.contains(action),
       let expectedMode, state.mode != expectedMode { return false }
    let wanted = retrying == nil
        ? climateCommand(state, entityID: entityID, action: action, resumeID: resumeID, option: option)
        : retrying?.command(for: state, entityID: entityID)
    guard let command = wanted else { return false }
    try Task.checkCancellation()
    guard isCurrent(), try willSend(ClimateSetpointRequest(command, from: state)) else { return false }
    try await send(command)
    return true
}
