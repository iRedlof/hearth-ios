import Foundation

/// A slot the Thermostat widget is placed in, and what it draws there. The owner asked for the
/// compact design on the small square only (2026-12-14, with the Lock Screen pair); the medium stays
/// the Beacon Thermostat exactly as before it, with its inline Mode/Fan picker, its 15-minute
/// timeline and no outside-weather read (restored 2026-12-15).
public enum ThermostatWidgetSlot: String, CaseIterable, Sendable {
    case small, medium, lockRectangular, lockCircular

    /// The compact Thermostat ("D on the square", the Lock Screen views); false is the Beacon.
    public var drawsCompact: Bool { self != .medium }
    /// Only the small's header shows the outside weather, so only it reads it.
    public var readsOutsideWeather: Bool { self == .small }
    /// The compact keys reload just after a pending command expires; the Beacon keeps its timeline.
    public var reloadsAfterPendingCommand: Bool { drawsCompact }
    /// The Beacon's opened Mode/Fan row is followed by its collapse at the record's expiry.
    public var timelinesInlinePicker: Bool { !drawsCompact }

    /// The ordinary time until the widget reads again.
    static let refreshInterval: TimeInterval = 15 * 60
    /// A thermostat command is expired 90 s after it began. Read just after that, so a command
    /// whose intent died cannot leave the keys inert until the next ordinary refresh.
    static let pendingRefreshInterval: TimeInterval = 100

    /// How long after a drawing the widget reads again.
    public func nextRead(commandPending: Bool) -> TimeInterval {
        reloadsAfterPendingCommand && commandPending ? Self.pendingRefreshInterval : Self.refreshInterval
    }
}
