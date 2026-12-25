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

/// How long a failed command's words and key stay on the card: ChargePoint's and the tile cards' own time.
public let climateFailureShownFor: TimeInterval = CpBrainCommandFeedback.failureShownFor

/// What a thermostat is set to: a later reading with another one ends a failed change's words.
public struct ClimateSettings: Codable, Sendable, Equatable {
    public let mode: String
    public let fan: String?
    public let setpoints: [String: Double]
    init(_ state: ClimateState) { mode = state.mode; fan = state.fanMode; setpoints = climateSetpoints(state) }
}

public extension ClimateOperation {
    /// The key after it failed: Check again when it may have been carried out, Try again for a temperature that wasn't
    /// set; nil while it runs, and for a mode, fan or Resume that wasn't done, whose own key is on the card.
    var key: ClimateCommandKey? {
        guard !pending else { return nil }
        // Nil: saved by a Hearth that didn't note the send, so it may have been carried out.
        guard mayHaveArrived == false else { return .checkAgain }
        guard CLIMATE_DIRECTIONAL_ACTIONS.contains(action), let request else { return nil }
        return .tryAgain(operationID: id, action: action, spoken: "\(widgetTryAgain), set \(request.spoken(action))")
    }

    /// When the card stops showing that it failed.
    var failureEnds: Date? { pending ? nil : (failedAt ?? startedAt).addingTimeInterval(climateFailureShownFor) }

    /// The failure's time is up, or the clock was moved back past it.
    func failureIsOver(at now: Date) -> Bool {
        guard let failureEnds else { return false }
        return now >= failureEnds || now < (failedAt ?? startedAt).addingTimeInterval(-widgetDispatchSkewTolerance)
    }

    /// A reading made after the change ends its failure: the thermostat is set differently now, or the person pressed
    /// Check again on one that may have been carried out, and this is the answer.
    func failureIsOver(by reading: HaStateReading) -> Bool {
        guard !pending, reading.entityID == entityID, reading.checkedAt > startedAt,
              let state = ClimateState.fromJson(reading.json), state.isAvailable else { return false }
        if key == .checkAgain, let checkAskedAt, reading.checkedAt >= checkAskedAt { return true }
        if let request { return !request.isUnchanged(state) }
        return before.map { $0 != ClimateSettings(state) } ?? false
    }
}

public extension ThermostatLiveEnvelope {
    /// The same readings once the failed change's words have had their time.
    func withoutFailure(now: Date) -> ThermostatLiveEnvelope {
        var evidence = evidence
        evidence.operation = nil
        return ThermostatLiveEnvelope(evidence: evidence, now: now)
    }
}

/// One drawing of the widget's timeline. `date` nil: the first, drawn from now on.
public struct ThermostatDrawing: Sendable, Equatable {
    public let date: Date?
    public let showsChoices: Bool
    public let showsFailure: Bool
}

/// The drawings of one reading: the opened choices close and a failed change's words go at their own times, without
/// another reload.
public func thermostatDrawings(now: Date, choicesEnd: Date?, failureEnds: Date?) -> [ThermostatDrawing] {
    let ends = Set([choicesEnd, failureEnds].compactMap { $0 }.filter { $0 > now }).sorted()
    return ([nil] + ends.map(Optional.some)).map { date in
        let time = date ?? now
        return ThermostatDrawing(date: date, showsChoices: choicesEnd.map { time < $0 } ?? false,
                                 showsFailure: failureEnds.map { time < $0 } ?? false)
    }
}

/// The medium card's key row, in order.
public enum ThermostatControlSlot: Sendable, Hashable { case mode, fan, resume, failure }

public extension ThermostatSnapshot {
    /// The key after a failed change takes Fan's place, or Mode's without a fan: what stands there afterwards only
    /// opens choices, so a second tap sends nothing. Never Resume's, which would undo the temperature just set.
    var controlSlots: [ThermostatControlSlot] {
        var slots: [ThermostatControlSlot] = [.mode] + (hasFanControl ? [.fan] : []) + (hasResumeControl ? [.resume] : [])
        if commandKey != nil { slots[slots.firstIndex(of: .fan) ?? 0] = .failure }
        return slots
    }
}
