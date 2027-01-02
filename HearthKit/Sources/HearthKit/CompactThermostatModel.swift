import Foundation

/// The compact widget's glyphs, one per mode, shared by the keys, the status and the gauge.
enum CompactGlyph {
    static let heat = "flame.fill"
    static let cool = "snowflake"
    /// An A in a circle: round arrows would read as "refreshing".
    static let auto = "a.circle"
    static let off = "power"
}

/// The mode keys in the order the widget shows them. Auto is HA `heat_cool` only; HA `auto` never gets a key.
private let compactKeyOrder: [(mode: String, label: String, glyph: String)] = [
    ("heat", "Heat", CompactGlyph.heat), ("cool", "Cool", CompactGlyph.cool),
    ("heat_cool", "Auto", CompactGlyph.auto), ("off", "Off", CompactGlyph.off),
]

/// The Lock Screen gauge spans this many degrees below a heat setpoint, or above a cool one (R9).
private let compactGaugeSpan = 10.0

/// The compact Thermostat widget from one snapshot: honest state only (no optimistic flip). While a
/// command is pending, every value stays as HA reported it and every key is inert.
public func compactThermostatModel(_ snap: ThermostatSnapshot, outside: CompactOutside?,
                                   family: CompactFamily) -> CompactThermostatModel {
    let card = compactIsCard(snap)
    let status = compactStatus(snap, card: card)
    let rooms = compactRooms(snap.sensors)
    let bar = card ? nil : compactBar(snap)
    return CompactThermostatModel(
        hero: snap.current.map(compactNumber),
        heroDegrees: snap.current.map(degrees),
        status: status,
        outside: outside.flatMap(compactOutsideText),
        rooms: rooms,
        bar: bar,
        modes: card ? [] : compactModeKeys(snap, family: family),
        message: card ? snap.status : nil,
        lockRect: CompactLockText(status: "\(snap.name) · \(status.word)", target: compactLockTarget(bar),
                                  rooms: rooms.map { "\($0.short) \($0.value)" }),
        gauge: card ? nil : compactGauge(snap))
}

/// Setup, sign-in, settings and an unavailable thermostat draw a message card: no bar, no keys (R7).
private func compactIsCard(_ snap: ThermostatSnapshot) -> Bool {
    snap.setup || snap.needsSignIn || snap.needsSettings || !CLIMATE_KNOWN_MODES.contains(snap.hvacMode)
}

/// "69.5" / "70": a whole number drops its ".0" (the number `degrees` draws, without the sign).
func compactNumber(_ value: Double) -> String { compactDroppingDegree(degrees(value)) }

/// "70°" → "70", "68–74°" → "68–74"; text without a trailing degree sign is unchanged.
private func compactDroppingDegree(_ text: String) -> String {
    text.hasSuffix("°") ? String(text.dropLast()) : text
}

/// "68–74" (en dash), or nil unless HA reported both ends.
private func compactRangeText(_ snap: ThermostatSnapshot) -> String? {
    guard let low = snap.rangeLow, let high = snap.rangeHigh else { return nil }
    return "\(compactNumber(low))–\(compactNumber(high))"
}

/// The range bar applies to `heat_cool`, and to HA `auto` only when it reports a range.
private func compactShowsRange(_ snap: ThermostatSnapshot) -> Bool {
    snap.hvacMode == "heat_cool" || (snap.hvacMode == "auto" && compactRangeText(snap) != nil)
}

private func compactBar(_ snap: ThermostatSnapshot) -> CompactBar {
    let live = !snap.commandPending && !snap.stale
    func action(_ allowed: Bool, _ name: String) -> String? { live && allowed ? name : nil }
    func bar(_ kind: CompactBarKind, _ label: String, _ value: String? = nil,
             lower: String? = nil, raise: String? = nil) -> CompactBar {
        CompactBar(kind: kind, label: label, value: value, lowerAction: lower, raiseAction: raise,
                   pending: snap.commandPending)
    }
    switch snap.hvacMode {
    case "heat":
        return bar(.heat, "Heat to", snap.target.map(degrees),
                   lower: action(snap.canAdjustHeatDown, "heatDown"), raise: action(snap.canAdjustHeatUp, "heatUp"))
    case "cool":
        return bar(.cool, "Cool to", snap.target.map(degrees),
                   lower: action(snap.canAdjustCoolDown, "coolDown"), raise: action(snap.canAdjustCoolUp, "coolUp"))
    case "off":
        return bar(.off, "Off")
    case _ where compactShowsRange(snap):
        return bar(.auto, "Auto", compactRangeText(snap).map { $0 + "°" },
                   lower: action(snap.canShiftRangeDown, "rangeDown"), raise: action(snap.canShiftRangeUp, "rangeUp"))
    default:
        return bar(.other, climateModeDisplay(snap.hvacMode))
    }
}

/// R8 / P4 / P6 / P7: what it is doing, else "<Mode> · Idle"; Off; or the command's feedback / error.
/// The tone is the snapshot's (`beaconClimatePair`: heat yellow, cool blue, Auto violet, offline when stale).
private func compactStatus(_ snap: ThermostatSnapshot, card: Bool) -> CompactStatus {
    let tone = snap.tone
    if card || snap.stale { return CompactStatus(glyph: nil, word: snap.status, tone: tone) }
    if snap.commandPending { return CompactStatus(glyph: nil, word: snap.commandFeedback ?? "Updating…", tone: tone) }
    if let error = snap.commandError { return CompactStatus(glyph: nil, word: error, tone: tone) }
    if snap.hvacMode == "off" { return CompactStatus(glyph: CompactGlyph.off, word: "Off", tone: tone) }
    let doing = compactActionWord(snap.hvacAction)
    if compactShowsRange(snap) {
        return CompactStatus(glyph: CompactGlyph.auto, word: "Auto · \(doing ?? "Idle")", tone: tone)
    }
    switch snap.hvacAction {
    case "heating": return CompactStatus(glyph: CompactGlyph.heat, word: "Heating", tone: tone)
    case "cooling": return CompactStatus(glyph: CompactGlyph.cool, word: "Cooling", tone: tone)
    default:
        return CompactStatus(glyph: compactModeGlyph(snap.hvacMode),
                             word: doing ?? "\(climateModeDisplay(snap.hvacMode)) · Idle", tone: tone)
    }
}

/// P7: the action as a word ("Heating", "Drying", "Fan", "Preheating"); nil = idle (idle, off or unreported).
private func compactActionWord(_ action: String?) -> String? {
    guard let action, !["idle", "off", ""].contains(action) else { return nil }
    return action.replacingOccurrences(of: "_", with: " ").capitalizedFirst
}

private func compactModeGlyph(_ mode: String) -> String? {
    if mode == "auto" { return CompactGlyph.auto }
    return compactKeyOrder.first { $0.mode == mode }?.glyph
}

/// Only the modes HA's `hvac_modes` lists, in widget order; the small square has no Auto key.
private func compactModeKeys(_ snap: ThermostatSnapshot, family: CompactFamily) -> [CompactModeKey] {
    let enabled = !snap.commandPending && !snap.stale
    return compactKeyOrder
        .filter { snap.hvacModes.contains($0.mode) && (family == .medium || $0.mode != "heat_cool") }
        .map { CompactModeKey(hvacMode: $0.mode, label: $0.label, glyph: $0.glyph,
                              lit: snap.hvacMode == $0.mode, enabled: enabled) }
}

/// R6: the first two sensors with a reading.
private func compactRooms(_ sensors: [ThermostatSensor]) -> [CompactRoom] {
    sensors.filter(\.isReadable).prefix(2).map { sensor in
        let name = compactRoomLabel(sensor.name)
        return CompactRoom(label: name.label, short: name.short, value: sensor.value)
    }
}

/// R6: "Upstairs Temperature" → ("Upstairs", "Up"); "Living Room Temp" → ("Living Room", "Living").
public func compactRoomLabel(_ name: String) -> (label: String, short: String) {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let label = [" Temperature", " Temp"].reduce(trimmed) { text, suffix in
        guard let range = text.range(of: suffix, options: [.caseInsensitive, .backwards, .anchored]) else { return text }
        return String(text[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
    }
    if let range = label.range(of: "stairs", options: [.caseInsensitive, .backwards, .anchored]),
       range.lowerBound != label.startIndex {
        return (label, String(label[..<range.lowerBound]).trimmingCharacters(in: .whitespaces))
    }
    return (label, label.split(separator: " ").first.map(String.init) ?? label)
}

/// "Heat to 70" / "Auto 68–74" (no degree sign); the mode name alone without a setpoint; "" on a card.
private func compactLockTarget(_ bar: CompactBar?) -> String {
    guard let bar else { return "" }
    guard let value = bar.value else { return bar.label }
    return "\(bar.label) \(compactDroppingDegree(value))"
}

/// R9: heat target−10…target; cool target…target+10; Auto low…high; nil otherwise. The value is clamped.
private func compactGauge(_ snap: ThermostatSnapshot) -> CompactGauge? {
    guard let current = snap.current else { return nil }
    func gauge(_ range: ClosedRange<Double>, _ glyph: String, _ label: String) -> CompactGauge {
        CompactGauge(value: min(max(current, range.lowerBound), range.upperBound),
                     range: range, glyph: glyph, label: label)
    }
    switch snap.hvacMode {
    case "heat":
        return snap.target.map { gauge(($0 - compactGaugeSpan)...$0, CompactGlyph.heat, compactNumber($0)) }
    case "cool":
        return snap.target.map { gauge($0...($0 + compactGaugeSpan), CompactGlyph.cool, compactNumber($0)) }
    case "heat_cool", "auto":
        guard let low = snap.rangeLow, let high = snap.rangeHigh, low < high,
              let label = compactRangeText(snap) else { return nil }
        return gauge(low...high, CompactGlyph.auto, label)
    default:
        return nil
    }
}

private func compactOutsideText(_ outside: CompactOutside) -> CompactOutsideText? {
    guard climateNumber(outside.temperature) != nil else { return nil }
    return CompactOutsideText(glyph: compactWeatherGlyph(outside.condition), value: degrees(outside.temperature),
                              word: compactWeatherWord(outside.condition))
}
