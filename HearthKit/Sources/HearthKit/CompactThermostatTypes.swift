import Foundation

/// The compact Thermostat widget's size: the small square ("D on the square") or the medium ("D wide").
public enum CompactFamily: Sendable { case small, medium }

/// The outside weather as Home Assistant's `weather.*` entity reports it.
public struct CompactOutside: Sendable, Equatable {
    public var temperature: Double
    /// HA's condition word: "cloudy", "partlycloudy", "clear-night", …
    public var condition: String
    public init(temperature: Double, condition: String) {
        self.temperature = temperature; self.condition = condition
    }
}

/// The header's outside weather, formatted: "cloud.fill", "47°", "Cloudy".
public struct CompactOutsideText: Sendable, Equatable {
    public var glyph: String
    public var value: String
    public var word: String
    public init(glyph: String, value: String, word: String) {
        self.glyph = glyph; self.value = value; self.word = word
    }
}

/// One mode key in the bottom row; `hvacMode` is what `climate.set_hvac_mode` sends.
public struct CompactModeKey: Sendable, Equatable {
    public var hvacMode: String
    public var label: String
    public var glyph: String
    public var lit: Bool
    /// The keys are live (no command pending, the reading not stale); a disabled key is dimmed.
    public var enabled: Bool
    /// A tap sends `climate.set_hvac_mode`: a live key that is not already the mode (I2).
    public var actionable: Bool { enabled && !lit }
    public init(hvacMode: String, label: String, glyph: String, lit: Bool, enabled: Bool) {
        self.hvacMode = hvacMode; self.label = label; self.glyph = glyph; self.lit = lit; self.enabled = enabled
    }
}

public enum CompactBarKind: Sendable, Equatable { case heat, cool, auto, off, other }

/// The setpoint bar: "− Heat to 70° +", "− Auto 68–74° +", or an inert "Off" / "Dry".
public struct CompactBar: Sendable, Equatable {
    public var kind: CompactBarKind
    /// "Heat to" / "Cool to" / "Auto" / "Off" / "Dry".
    public var label: String
    /// "70°" / "68–74°"; nil when the mode has no setpoint or HA reported none.
    public var value: String?
    /// "heatDown" / "coolDown" / "rangeDown"; nil = the − key is inert.
    public var lowerAction: String?
    /// "heatUp" / "coolUp" / "rangeUp"; nil = the + key is inert.
    public var raiseAction: String?
    /// A command is on its way: the bar keeps HA's confirmed label and value, dimmed, with both
    /// keys inert. Its progress and any failure are the status line's alone (P16).
    public var pending: Bool
    public init(kind: CompactBarKind, label: String, value: String?, lowerAction: String?,
                raiseAction: String?, pending: Bool) {
        self.kind = kind; self.label = label; self.value = value
        self.lowerAction = lowerAction; self.raiseAction = raiseAction; self.pending = pending
    }
}

/// The header's status: "Heating", "Auto · Idle", "Off", or the command's feedback.
public struct CompactStatus: Sendable, Equatable {
    public var glyph: String?
    public var word: String
    public var tone: BeaconTone
    public init(glyph: String?, word: String, tone: BeaconTone) {
        self.glyph = glyph; self.word = word; self.tone = tone
    }
}

/// A room sensor: "Upstairs" / "Up" / "71°".
public struct CompactRoom: Sendable, Equatable {
    public var label: String
    public var short: String
    public var value: String
    public init(label: String, short: String, value: String) {
        self.label = label; self.short = short; self.value = value
    }
}

/// The Lock Screen rectangular lines: "Home · Heating", "Heat to 70", ["Up 71°", "Down 68°"].
public struct CompactLockText: Sendable, Equatable {
    public var status: String
    /// "Heat to 70" / "Cool to 72" / "Auto 68–74" (no degree sign); "" on a setup card.
    public var target: String
    public var rooms: [String]
    public init(status: String, target: String, rooms: [String]) {
        self.status = status; self.target = target; self.rooms = rooms
    }
}

/// The Lock Screen circular gauge: the current temperature over the setpoint's span (R9).
public struct CompactGauge: Sendable, Equatable {
    /// The current temperature, clamped into `range`.
    public var value: Double
    public var range: ClosedRange<Double>
    public var glyph: String
    /// The setpoint: "70" / "68–74".
    public var label: String
    public init(value: Double, range: ClosedRange<Double>, glyph: String, label: String) {
        self.value = value; self.range = range; self.glyph = glyph; self.label = label
    }
}

/// Everything the compact Thermostat widget draws, already decided (see `compactThermostatModel`).
public struct CompactThermostatModel: Sendable, Equatable {
    /// "69.5": the number only; the view draws the half-size degree sign.
    public var hero: String?
    /// "69.5°", for accessibility and the Lock Screen.
    public var heroDegrees: String?
    public var status: CompactStatus
    public var outside: CompactOutsideText?
    /// At most two.
    public var rooms: [CompactRoom]
    /// nil = the setup / sign-in / unavailable card.
    public var bar: CompactBar?
    public var modes: [CompactModeKey]
    /// The setup / sign-in / unavailable copy (R7); nil when the thermostat is shown.
    public var message: String?
    public var lockRect: CompactLockText
    /// nil when the mode has no setpoint to measure against (the view draws the reading and a power glyph).
    public var gauge: CompactGauge?
    public init(hero: String?, heroDegrees: String?, status: CompactStatus, outside: CompactOutsideText?,
                rooms: [CompactRoom], bar: CompactBar?, modes: [CompactModeKey], message: String?,
                lockRect: CompactLockText, gauge: CompactGauge?) {
        self.hero = hero; self.heroDegrees = heroDegrees; self.status = status; self.outside = outside
        self.rooms = rooms; self.bar = bar; self.modes = modes; self.message = message
        self.lockRect = lockRect; self.gauge = gauge
    }
}
