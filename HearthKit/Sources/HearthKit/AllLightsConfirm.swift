import Foundation

/// What a call asked Home Assistant for, as a re-read should show it: the switch state and, for
/// the brightness bar, the level sent.
public struct AllLightsTarget: Equatable, Sendable {
    public let on: Bool
    public let percent: Int?
    public init(on: Bool, percent: Int?) {
        self.on = on; self.percent = percent
    }
}

/// How far a re-read level may sit from the level sent and still confirm it: Home Assistant
/// reports brightness on 0…255, so a percent can come back one off.
let allLightsPercentTolerance = 1

/// Whether a re-read shows what the call asked for (ruling P21): the switch state matches and, for
/// the brightness bar, the level is within `allLightsPercentTolerance`. A light that is gone or
/// unavailable, or that reports no level, has nothing more to wait for and counts as settled.
public func allLightsTargetReached(_ light: Light?, target: AllLightsTarget) -> Bool {
    guard let light, light.available else { return true }
    guard light.on == target.on else { return false }
    guard let sent = target.percent, let level = light.percent else { return true }
    return abs(level - sent) <= allLightsPercentTolerance
}
