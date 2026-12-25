import Foundation

/// How long the place of a tapped Try again or Check again takes no tap: a second and third quick tap there would open
/// Fan or Mode and pick one, possibly Off (QA-469). The time a Lights tile waits after its tap (QA-367).
let climateKeyQuietTime: TimeInterval = 1.5

/// The last tap on the key after a failed change, and when the key that follows it was first drawn. Drawing that again
/// never starts the time again (as `AlarmDrawnKeys`, QA-273).
public struct ClimateKeyTap: Codable, Sendable, Equatable {
    /// The key that stands there otherwise: "fan", or "mode" without a fan.
    public let place: String
    public let tappedAt: Date
    public var backAt: Date?

    public enum Opening: Sendable, Equatable {
        case nothing
        /// The choices take no tap at first either. iOS doesn't say when a tap was made, only when its action starts,
        /// so one that starts within the same time again may still belong to the quick taps.
        case opensQuietly
        case opens
    }

    init(place: String, tappedAt: Date) { self.place = place; self.tappedAt = tappedAt }

    /// A time after `now`: the clock was set back. It never blocks.
    private func isWithin(_ limit: TimeInterval, of now: Date) -> Bool {
        (0..<limit).contains(now.timeIntervalSince(max(tappedAt, backAt ?? tappedAt)))
    }

    public func isTooSoon(at now: Date) -> Bool { isWithin(climateKeyQuietTime, of: now) }

    /// What a tap on Mode or Fan does.
    public func opening(_ kind: String, at now: Date) -> Opening {
        guard kind == place else { return .opens }
        return isTooSoon(at: now) ? .nothing : isWithin(2 * climateKeyQuietTime, of: now) ? .opensQuietly : .opens
    }
}

extension ClimateState {
    /// The card has a Fan key.
    var hasFan: Bool { fanMode != nil || !climateAdvertisedOptions(self, kind: "fan").isEmpty }
}
