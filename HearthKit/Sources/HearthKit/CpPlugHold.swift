import Foundation

// Plug-aware Auto ("Car's plug holds snooze"), ported from Android `ChargePointAutoPlug.kt` /
// `ChargePointAutoCar.kt`. Pure: no clock of its own. The car counts as at the charger only when
// Home Assistant says its cable is in and it is in the Work zone, from a reading that is not old;
// anything else leaves Auto exactly as it was. Being plugged in only ever removes the hold's snooze,
// with one note in its place.

/// Home Assistant's zone for the office, as the Car widget names it (`device_tracker.location`).
public let CP_CAR_WORK_PLACE = "Work"
/// A car reading this old can't hold off Auto's snooze: the Tesla may be asleep and is never woken.
public let CP_CAR_FRESH_SECONDS: TimeInterval = 5 * 60

/// The car is read only for an armed run in a hold whose deadline is still ahead (Android `cpHoldReadsCar`).
public func cpHoldReadsCar(armed: Bool, phase: String, untilMs: Int64?, now: Int64) -> Bool {
    guard armed, CP_HELD.contains(phase), let untilMs else { return false }
    return untilMs > now
}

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

/// On by default once a Car is set up; never without one. `stored`: the switch as set (nil: never touched).
public func cpPlugAwareEnabled(stored: Bool?, carSetUp: Bool) -> Bool { carSetUp && (stored ?? true) }

/// The snooze Auto would take, held off while the car is plugged in at Work: the first time for this
/// hold one `pluggedIn` alert, after that nothing. Every other step, or a car not at the charger,
/// is returned unchanged. `notedUntil`: the hold deadline already told about.
public func cpPlugHold(_ step: CpAutoStep, carAtCharger: Bool, untilMs: Int64?,
                       notedUntil: Int64?) -> (step: CpAutoStep, notedUntil: Int64?) {
    guard carAtCharger, case .snooze = step, let untilMs else { return (step, notedUntil) }
    if notedUntil == untilMs { return (.idle, notedUntil) }
    // The run is kept as it was: the snooze is not spent, so it is still there if the car leaves.
    return (.alert(.pluggedIn, cpRunBeforeSnooze(step)), untilMs)
}

/// The run a `.snooze` step started from (it carries the run with the snooze already marked spent).
private func cpRunBeforeSnooze(_ step: CpAutoStep) -> CpRun {
    guard case .snooze(let run) = step else { return CpRun() }
    var before = run
    before.snoozeUsed = false
    return before
}

/// The ChargePoint page's "Car's plug holds snooze" subtitle (Android `cpPlugRowText`).
public func cpPlugRowSubtitle(auto: Bool, carSetUp: Bool, on: Bool, carName: String?) -> String {
    if !auto { return "Turn on Auto-waitlist first" }
    if !carSetUp { return "Needs the Car widget" }
    if on { return "Uses \(carName.map { $0.isEmpty ? "your car" : $0 } ?? "your car")’s plug in Home Assistant" }
    return "Off · Auto snoozes near the deadline unless charging started"
}

/// The "Plug automation" row's subtitle on iPhone: Android's automation pings the phone with a
/// broadcast intent, which iOS has no equivalent for, so the plug is read at each refresh instead.
public let CP_PLUG_AUTOMATION_IOS = "Not needed on iPhone · Hearth reads the plug at each refresh"
