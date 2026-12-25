import Foundation

public struct ThermostatSensor: Sendable, Equatable {
    public var name: String
    public var value: String
    public var id: String
    public var stale: Bool
    public init(name: String, value: String, id: String? = nil, stale: Bool = false) {
        self.name = name; self.value = value; self.id = id ?? name; self.stale = stale
    }
    /// The value a sensor shows when it has no usable reading.
    public static let noReading = "—"
    /// The sensor has a reading to show (it may still be last-known).
    public var isReadable: Bool { value != Self.noReading }
}

/// Everything the Thermostat Beacon view renders, already formatted (mirrors CarSnapshot/AlarmSnapshot).
public struct ThermostatSnapshot: Sendable, Equatable {
    public var name: String            // "Thermostat"
    public var checkedAt: String       // "9:41 AM"
    public var roomTemp: String        // "71°"
    public var roomSub: String         // "In the room"
    public var humidity: String?       // "52% humidity"
    public var status: String          // the climateViewFor headline: "Cooling to 70°" / "Holding 64–70°"
    public var tone: BeaconTone
    public var heatSetpoint: String?   // "64°" (nil when the mode has no heat target)
    public var coolSetpoint: String?   // "70°"
    public var mode: String            // "Heat" / "Cool" / "Auto" / "Off" / "Fan" / "Dry"
    public var fan: String?            // "Auto" / "On"
    public var canResume: Bool
    public var sensors: [ThermostatSensor]
    public var setup: Bool = false
    /// Home Assistant is connected (so a setup card asks to choose the thermostat, not to connect).
    public var haConnected = false
    public var stale: Bool = false
    public var error: String?
    public var needsSettings: Bool = false
    public var needsSignIn: Bool = false
    public var canAdjustHeatUp: Bool = false
    public var canAdjustHeatDown: Bool = false
    public var canAdjustCoolUp: Bool = false
    public var canAdjustCoolDown: Bool = false
    public var canPickMode: Bool = false
    public var canPickFan: Bool = false
    public var hasFanControl: Bool = false
    public var hasResumeControl: Bool = false
    public var entityID: String = ""
    public var resumeID: String = ""
    public var requestScope: String = ""
    public var climateRevision: String = ""
    public var commandPending: Bool = false
    public var commandFeedback: String?
    public var commandError: String?
    /// The key after a temperature change that wasn't confirmed; nil otherwise.
    public var commandKey: ClimateCommandKey?
    /// VoiceOver's words for it: that it failed, then why.
    public var commandFailureSpoken: String? {
        guard commandKey != nil, let commandFeedback else { return nil }
        return [commandFeedback, commandError].compactMap { $0 }.joined(separator: ". ")
    }
    /// Raw opening evidence survives snapshot-only publication without reconstructing its origin.
    public var evidence: ThermostatRawEvidence?
    // Raw climate fields for the compact widget (`compactThermostatModel`), as Home Assistant reported them.
    /// HA `state`: "heat" / "heat_cool" / …; "" when nothing was read.
    public var hvacMode: String = ""
    /// The advertised `hvac_modes`, cleaned (see `climateAdvertisedOptions`).
    public var hvacModes: [String] = []
    public var hvacAction: String?
    public var current: Double?
    public var target: Double?
    public var rangeLow: Double?
    public var rangeHigh: Double?
    /// The Auto range can move one step at both ends (see `rangeShift`); false when historical.
    public var canShiftRangeUp: Bool = false
    public var canShiftRangeDown: Bool = false

    public init(name: String, checkedAt: String, roomTemp: String, roomSub: String, humidity: String?,
                status: String, tone: BeaconTone, heatSetpoint: String?, coolSetpoint: String?,
                mode: String, fan: String?, canResume: Bool, sensors: [ThermostatSensor]) {
        self.name = name; self.checkedAt = checkedAt; self.roomTemp = roomTemp; self.roomSub = roomSub
        self.humidity = humidity; self.status = status; self.tone = tone; self.heatSetpoint = heatSetpoint
        self.coolSetpoint = coolSetpoint; self.mode = mode; self.fan = fan; self.canResume = canResume
        self.hasFanControl = fan != nil; self.hasResumeControl = canResume
        self.sensors = sensors
    }

    /// The medium Beacon's gallery / placeholder thermostat.
    public static let sample = ThermostatSnapshot(
        name: "Thermostat", checkedAt: "9:41 AM", roomTemp: "71°", roomSub: "In the room",
        humidity: "52% humidity", status: "Holding 64–70°", tone: .violet,
        heatSetpoint: "64°", coolSetpoint: "70°", mode: "Auto", fan: "Auto", canResume: true,
        sensors: [ThermostatSensor(name: "Outside", value: "44°"),
                  ThermostatSensor(name: "Bedroom", value: "72°"),
                  ThermostatSensor(name: "Thermo", value: "72°")])

    /// The compact small and Lock Screen gallery / placeholder thermostat: the approved compact mock's
    /// fixture (Heat, heating to 70, reading 69.5°, Upstairs 71° / Downstairs 68°), mapped like a real
    /// reading so every field agrees, raw fields included.
    public static let compactSample: ThermostatSnapshot = {
        let state = ClimateState(mode: "heat", action: "heating", current: 69.5, humidity: 52, target: 70,
                                 low: nil, high: nil, fanMode: "auto", fanModes: ["auto", "on"],
                                 modes: ["heat", "cool", "heat_cool", "off"], min: 45, max: 95, step: 1,
                                 lastChanged: nil)
        var snapshot = thermostatSnapshot(state, name: "Thermostat", now: Date(timeIntervalSince1970: 0),
            stale: false, checkedAt: nil,
            sensors: [ThermostatSensor(name: "Upstairs", value: "71°"),
                      ThermostatSensor(name: "Downstairs", value: "68°")],
            canResume: true)
        snapshot.checkedAt = "9:41 AM"
        return snapshot
    }()
}

/// What a widget tap is bound to: the selection and raw HA mode the drawn snapshot came from.
/// The runtime refuses the tap when the live selection or mode no longer matches.
public extension ThermostatSnapshot {
    /// "" when the snapshot carries no opening evidence (placeholder, setup).
    var intentSelectionRevision: String { evidence?.origin?.selectionRevision ?? "" }
    /// The thermostat's raw `state` in the drawn evidence; "" when it wasn't read.
    var intentObservedMode: String {
        evidence.flatMap { $0.readings[$0.entityID] }.flatMap { ClimateState.fromJson($0.json)?.mode } ?? ""
    }
}
