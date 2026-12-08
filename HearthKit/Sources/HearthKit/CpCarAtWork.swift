import Foundation

// The Car half of plug-aware Auto. The rest of `CpPlugHold.swift` lives in HearthCore; this one
// reads HearthKit's `Car` model, which is not part of the Foundation-only core.

/// Android `cpCarVerdict` == AtCharger, from the Car widget's own reading taken just now.
/// iOS's car template carries no per-sensor report times, so an awake car's reading counts as
/// fresh; an asleep car counts only within `CP_CAR_FRESH_SECONDS` of falling asleep, and a car
/// whose status is unknown never counts.
public func cpCarAtWork(_ car: Car?, now: Date) -> Bool {
    guard let car, car.pluggedKnown, car.plugged,
          car.place?.caseInsensitiveCompare(CP_CAR_WORK_PLACE) == .orderedSame,
          let awake = car.awake else { return false }
    if awake { return true }
    guard let since = car.since else { return false }
    let age = now.timeIntervalSince(since)
    return age >= 0 && age < CP_CAR_FRESH_SECONDS
}
