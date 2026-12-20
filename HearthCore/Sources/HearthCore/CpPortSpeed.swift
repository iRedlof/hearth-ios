import Foundation

// "Avoid shared chargers" and the other port's speed (brain 0.3.9, owner-approved mock 2026-12-12).
// A shared charger splits one circuit between its two ports: when both are in use each gets about
// half. These are the lines the card, the widget and the Live Activity draw (`CpPortNote`), built
// once here so every client says the same words.

/// What the other port of the offered charger is doing (`get_notification_detail`'s
/// `otherPortDetail.status`).
public enum CpOtherPort: String, Sendable, Equatable, Codable {
    case inUse
    case available

    /// ChargePoint's word ("inuse", "in_use", "available", any case); nil for any other state.
    public init?(chargePoint status: String) {
        switch status.lowercased().replacingOccurrences(of: "_", with: "") {
        case "inuse", "charging", "occupied": self = .inUse
        case "available": self = .available
        default: return nil
        }
    }
}

/// "6.6" from 6.6, "6" from 6.0: one decimal at most, as ChargePoint shows power.
public func cpKwText(_ kw: Double) -> String {
    let tenths = (kw * 10).rounded() / 10
    return tenths == tenths.rounded() ? String(Int(tenths)) : String(format: "%.1f", tenths)
}

/// Half of a port's power, rounded to 0.1 kW: what each port of a shared charger gets with both
/// ports in use.
public func cpSharedHalfKw(_ portKw: Double) -> Double { (portKw / 2 * 10).rounded() / 10 }

/// The offer's speed line:
/// - shared, other port in use: "Other port in use · about 3.3 kW" (slowed);
/// - shared, other port free: "Other port free · full 6.6 kW";
/// - known not shared: "Full 6.6 kW";
/// - anything unknown (sharing, or the port's power): no line.
/// `shared` nil: not known. `otherPort` nil: not known (a shared charger then gets no line).
public func cpOfferPortNote(shared: Bool?, otherPort: CpOtherPort?, portKw: Double?) -> CpPortNote? {
    guard let portKw, portKw > 0, portKw.isFinite, let shared else { return nil }
    guard shared else { return CpPortNote("Full \(cpKwText(portKw)) kW", slowed: false) }
    switch otherPort {
    case .inUse?: return CpPortNote("Other port in use · about \(cpKwText(cpSharedHalfKw(portKw))) kW", slowed: true)
    case .available?: return CpPortNote("Other port free · full \(cpKwText(portKw)) kW", slowed: false)
    case nil: return nil
    }
}

/// The live session's line: "Charging · 6.6 kW · move by 2:15 PM" (the move-by part only when the
/// site's limit is known), or once it slowed, "Charging slowed to 3.3 kW · other port in use" (the
/// other port part only when known). nil with no power read.
/// The joins inside "move by 2:15 PM" and "other port in use" are no-break spaces, so a narrow
/// line wraps between the parts, never inside one.
public func cpChargingPortNote(kw: Double?, moveBy: String?, slowed: Bool, otherPortInUse: Bool) -> CpPortNote? {
    guard let kw, kw.isFinite, kw >= 0 else { return nil }
    let nbsp = "\u{00A0}"
    if slowed {
        let other = otherPortInUse ? " · other\(nbsp)port\(nbsp)in\(nbsp)use" : ""
        return CpPortNote("Charging slowed to \(cpKwText(kw)) kW\(other)", slowed: true)
    }
    return CpPortNote("Charging · \(cpKwText(kw)) kW\(cpMoveByPart(moveBy))", slowed: false)
}

/// F-66: an open session that has drawn 0 kW this long, after energy was delivered, is not drawing
/// power (QA-44 / QA-76; Hearth Brain 0.3.41 follows it from the session's own readings).
public let CP_NOT_DRAWING_SECONDS: TimeInterval = 5 * 60

/// F-66's way back: a session not drawing power is drawing again only once its power has been
/// above 0 this long (so a car topping up for a few minutes never flaps the card or the widget).
public let CP_DRAWING_AGAIN_SECONDS: TimeInterval = 5 * 60

/// F-66b (owner-approved 2026-12-20): the not-drawing state held this long is told once per session.
public let CP_NOT_DRAWING_ALERT_SECONDS: TimeInterval = 15 * 60

/// F-66b's alert, once per session, under the done-charging setting:
/// "Not drawing power for 15 min" / "MG - 29 P3 · 0 kW since 2:15 PM. Move your car when you're done."
/// Never "car full": it could be a pause or a schedule.
public func cpNotDrawingAlert(since: String, charger: String) -> CpAlertContent {
    CpAlertContent(title: "Not drawing power for \(Int(CP_NOT_DRAWING_ALERT_SECONDS / 60)) min",
                   body: "\(charger) · 0 kW since \(since). Move your car when you're done.", id: "cp.notDrawing")
}

/// F-66's line: "Not drawing power · 0 kW", with " · move by 2:15 PM" as on the charging line when
/// the site's limit is known. Never "car full": it could be a pause or a schedule.
public func cpNotDrawingPortNote(moveBy: String?) -> CpPortNote {
    CpPortNote("Not drawing power · 0 kW\(cpMoveByPart(moveBy))", slowed: false, notDrawing: true)
}

/// " · move by 2:15 PM" (no-break spaces inside it), or nothing with no time.
private func cpMoveByPart(_ moveBy: String?) -> String {
    let nbsp = "\u{00A0}"
    return moveBy.map { " · move\(nbsp)by\(nbsp)\($0.replacingOccurrences(of: " ", with: nbsp))" } ?? ""
}

/// The move-by alert, 15 minutes before the site's limit: "Move your car by 2:15 PM".
public func cpMoveByAlert(by: String, charger: String) -> CpAlertContent {
    CpAlertContent(title: "Move your car by \(by)", body: "\(charger) · the site's charging limit ends then.",
                   id: "cp.moveBy")
}

/// The slowdown alert, once a session: "Charging slowed to 3.3 kW · other port in use".
public func cpSlowedAlert(kw: Double, otherPortInUse: Bool, charger: String) -> CpAlertContent {
    let other = otherPortInUse ? " · other port in use" : ""
    return CpAlertContent(title: "Charging slowed to \(cpKwText(kw)) kW\(other)", body: charger, id: "cp.slowed")
}
