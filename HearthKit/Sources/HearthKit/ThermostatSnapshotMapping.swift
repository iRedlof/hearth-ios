import Foundation

/// Maps the raw `ClimateState` (+ discovered sensors / resume) onto the `ThermostatSnapshot` the view renders.
public func thermostatSnapshot(_ s: ClimateState?, name: String, now: Date, stale: Bool,
                               checkedAt: Date?, sensors: [ThermostatSensor] = [], canResume: Bool = false,
                               zone: TimeZone = .current, locale: Locale = .current) -> ThermostatSnapshot {
    let view = climateViewFor(s)
    let (heat, cool) = setpoints(s)
    let historical = stale || s?.isAvailable == false
    var snapshot = ThermostatSnapshot(
        name: name,
        checkedAt: checkedAt.map { climateClock($0, zone, locale) } ?? "—",
        roomTemp: degrees(s?.current),
        roomSub: climateNumber(s?.current) == nil ? "No reading" : historical ? "Last known" : "In the room",
        humidity: s?.humidity.flatMap { h in
            guard h.isFinite, h >= 0, h <= 100, let n = Int(exactly: h.rounded()) else { return nil }
            return "\(n)% humidity"
        },
        status: stale ? "Last known" : view.headline,
        tone: beaconClimatePair(s?.mode, stale: historical),
        heatSetpoint: heat,
        coolSetpoint: cool,
        mode: s.map { climateModeDisplay($0.mode) } ?? "—",
        fan: s?.fanMode?.capitalizedFirst,
        canResume: canResume && !historical && s?.isAvailable == true,
        sensors: sensors)
    snapshot.stale = historical
    snapshot.hasResumeControl = canResume
    snapshot.hasFanControl = s.map { $0.fanMode != nil || !climateAdvertisedOptions($0, kind: "fan").isEmpty } ?? false
    if let s { snapshot = withRawClimate(snapshot, s) }
    if let s, !historical {
        snapshot.canShiftRangeUp = rangeShift(s, by: 1) != nil
        snapshot.canShiftRangeDown = rangeShift(s, by: -1) != nil
        snapshot.canAdjustHeatUp = setpointNudge(s, side: .heat, by: 1) != nil
        snapshot.canAdjustHeatDown = setpointNudge(s, side: .heat, by: -1) != nil
        snapshot.canAdjustCoolUp = setpointNudge(s, side: .cool, by: 1) != nil
        snapshot.canAdjustCoolDown = setpointNudge(s, side: .cool, by: -1) != nil
        snapshot.canPickMode = climateNextOption(s, kind: "mode") != nil
        snapshot.canPickFan = climateNextOption(s, kind: "fan") != nil
    }
    return snapshot
}

/// The raw HA climate fields the compact widget reads, copied onto the snapshot.
private func withRawClimate(_ snapshot: ThermostatSnapshot, _ s: ClimateState) -> ThermostatSnapshot {
    var result = snapshot
    result.hvacMode = s.mode
    result.hvacModes = climateAdvertisedOptions(s, kind: "mode")
    result.hvacAction = s.action
    result.current = climateNumber(s.current)
    result.target = climateNumber(s.target)
    result.rangeLow = climateNumber(s.low)
    result.rangeHigh = climateNumber(s.high)
    return result
}

private func setpoints(_ s: ClimateState?) -> (heat: String?, cool: String?) {
    guard let s, !s.isOff else { return (nil, nil) }
    if s.isRange { return (s.low.map(degrees), s.high.map(degrees)) }
    if s.mode == "heat" { return (s.target.map(degrees), nil) }
    if s.mode == "cool" { return (nil, s.target.map(degrees)) }
    return (nil, nil)
}

/// The plain mode names the card shows ("heat_cool" reads "Auto"); shared with the inline choice chips.
func climateModeDisplay(_ mode: String) -> String {
    if let m = CLIMATE_MODES.first(where: { $0.mode == mode }) { return m.name }
    switch mode {
    case "auto": return "Auto"
    case "fan_only": return "Fan"
    case "dry": return "Dry"
    default: return mode.capitalizedFirst
    }
}

private func climateClock(_ date: Date, _ zone: TimeZone, _ locale: Locale) -> String {
    HearthTimeFormatter.shortTime(date, locale: locale, timeZone: zone)
}
