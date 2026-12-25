import Foundation

/// A temperature change as it was asked: what it sends, and what the thermostat was set to then. Try again sends
/// exactly this, and only while the thermostat is still set as it was (QA-469).
public struct ClimateSetpointRequest: Codable, Sendable, Equatable {
    /// The `hvac_mode` it was made for.
    public let mode: String
    /// The setpoints Home Assistant showed before it, by their service keys.
    public let from: [String: Double]
    /// The setpoints it sends.
    public let temperatures: [String: Double]

    public init(mode: String, from: [String: Double], temperatures: [String: Double]) {
        self.mode = mode; self.from = from; self.temperatures = temperatures
    }

    /// Nil for a command that sets no temperature.
    init?(_ command: ClimateCommand, from state: ClimateState) {
        let from = climateSetpoints(state)
        guard !command.temperatures.isEmpty, !from.isEmpty else { return nil }
        self.init(mode: state.mode, from: from, temperatures: command.temperatures)
    }

    /// The same change once more, or nil when there is nothing to send: the thermostat already has these
    /// temperatures, or its temperature or mode was changed since.
    func command(for state: ClimateState, entityID: String) -> ClimateCommand? {
        guard entityID.hasPrefix("climate."), state.canSetTemperature, isUnchanged(state), temperatures != from,
              temperatures.values.allSatisfy({ (state.min...state.max).contains($0) }) else { return nil }
        return ClimateCommand(domain: "climate", service: "set_temperature", entityID: entityID,
                              temperatures: temperatures, optionKey: nil, option: nil)
    }

    /// The thermostat is still set as it was before the change.
    func isUnchanged(_ state: ClimateState) -> Bool { state.mode == mode && climateSetpoints(state) == from }

    /// What `action` asked for, in words: "heat to 71°", "Auto to 69° to 75°".
    func spoken(_ action: String) -> String {
        let low = temperatures["target_temp_low"], high = temperatures["target_temp_high"], one = temperatures["temperature"]
        if action.hasPrefix("heat") { return "heat to \(degrees(one ?? low))" }
        if action.hasPrefix("cool") { return "cool to \(degrees(one ?? high))" }
        return "Auto to \(degrees(low)) to \(degrees(high))"
    }
}

/// The setpoints a thermostat reports in its mode, by the keys `climate.set_temperature` takes.
func climateSetpoints(_ state: ClimateState) -> [String: Double] {
    let values = state.isRange ? ["target_temp_low": state.low, "target_temp_high": state.high] : ["temperature": state.target]
    return values.compactMapValues { $0 }
}

/// The key a card draws after a temperature change that wasn't confirmed.
public enum ClimateCommandKey: Sendable, Equatable {
    /// It wasn't done: the key sends it once more. `spoken` names the temperature.
    case tryAgain(operationID: String, action: String, spoken: String)
    /// It may have been sent: the key only reads.
    case checkAgain
}

public let climateDidntChange = "Didn't change"
public let climateNoAnswer = "No answer from the thermostat"

/// Whether Home Assistant answered a sent command with a definite no. A timeout, a 5xx and a 401 are none: it may
/// have been carried out (`widgetSendFailure`).
public func climateWasRefused(_ error: any Error) -> Bool {
    if case .refused = widgetSendFailure(error) { return true }
    return false
}

public extension ClimateOperation {
    /// The key of a failed temperature change; nil while it runs, and for a mode, fan or Resume.
    var key: ClimateCommandKey? {
        guard !pending, CLIMATE_DIRECTIONAL_ACTIONS.contains(action) else { return nil }
        // One saved before Hearth kept the request may have been sent, so it is never sent again.
        guard let request, mayHaveArrived != true else { return .checkAgain }
        return .tryAgain(operationID: id, action: action, spoken: "\(widgetTryAgain), set \(request.spoken(action))")
    }
}

public extension HaStoreSnapshot {
    /// The climate operation a card shows. A temperature change that failed is over once a later reading shows the
    /// thermostat set differently: it arrived after all, or someone set it since.
    var shownClimateOperation: ClimateOperation? {
        guard let operation = climateOperation, operation.key != nil,
              let reading = readings[operation.entityID], reading.checkedAt > operation.startedAt,
              let state = ClimateState.fromJson(reading.json), state.isAvailable else { return climateOperation }
        return operation.request?.isUnchanged(state) == true ? operation : nil
    }
}
