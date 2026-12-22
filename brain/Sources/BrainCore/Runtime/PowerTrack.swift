import Foundation
import HearthCore

// The other port's speed and the live session's power (0.3.9, plan rules 1, 5 and 7). Pure parts:
// what the notification detail and the session detail say, and the rules on the session's power.

/// What an offer's notification detail (`get_notification_detail`) says beyond the snoozes left:
/// the other port of the same charger, and the site's longest charge. Only these keys are read.
struct OfferDetail: Sendable, Equatable {
    /// `response.otherPortDetail.status`; nil when not named or another state.
    let otherPort: CpOtherPort?
    /// `PortQueueConfigMaxChargingTime` (seconds, in `response` or `response.portQueue`).
    let maxChargingSeconds: Int?

    static func from(_ body: String) -> OfferDetail {
        // `try?`: a body that is not JSON names nothing (the snooze count's own read logs its shape).
        guard let root = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any],
              let response = root["response"] as? [String: Any] else {
            return OfferDetail(otherPort: nil, maxChargingSeconds: nil)
        }
        let other = (response["otherPortDetail"] as? [String: Any])?["status"] as? String
        let queue = response["portQueue"] as? [String: Any]
        let limit = SessionPower.number(response[Self.maxChargingKey] ?? queue?[Self.maxChargingKey])
            .flatMap { $0 > 0 && $0 < 86400 * 7 ? Int(exactly: $0.rounded()) : nil }
        return OfferDetail(otherPort: other.flatMap(CpOtherPort.init(chargePoint:)), maxChargingSeconds: limit)
    }

    static let maxChargingKey = "PortQueueConfigMaxChargingTime"
}

/// One power reading of the session.
struct PowerSample: Codable, Sendable, Equatable {
    let at: Date
    let kw: Double
}

/// The parts of a session detail (`charging_status`) the power rules read: the power now, the
/// session's own power series (`update_data[]`), how long it has run, and its charger.
struct SessionPower: Sendable, Equatable {
    let kw: Double?
    let samples: [PowerSample]
    let elapsed: TimeInterval?
    /// The energy the session has added (`energy_kwh`), for F-66's "after energy was delivered".
    var energyKwh: Double?

    /// `readAt`: when the reply was read (its `power_kw` is the power then).
    static func from(_ body: String, readAt: Date) -> SessionPower {
        // `try?`: a body that is not JSON has no power (the phone view maps it, and says so).
        guard let root = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] else {
            return SessionPower(kw: nil, samples: [], elapsed: nil)
        }
        let status = root["charging_status"] as? [String: Any] ?? root
        let kw = number(status["power_kw"]).flatMap(CpNumberLimits.reading)
        var samples = (status["update_data"] as? [Any] ?? []).compactMap { item -> PowerSample? in
            guard let entry = item as? [String: Any], let power = number(entry["power_kw"]).flatMap(CpNumberLimits.reading),
                  let stamp = number(entry["timestamp"]) else { return nil }
            // Epoch milliseconds, or seconds.
            let seconds = stamp > 1e11 ? stamp / 1000 : stamp
            guard CpNumberLimits.isEpoch(seconds) else { return nil }
            return PowerSample(at: Date(timeIntervalSince1970: seconds), kw: power)
        }
        // A sample stamped after the read (ChargePoint's clock ahead of ours) is left out: it would
        // stand last in the series and could hold a stop after the power came back (#279 re-review).
        samples.removeAll { $0.at > readAt }
        if let kw { samples.append(PowerSample(at: readAt, kw: kw)) }
        let ms = number(status["session_time"]) ?? number(status["charging_time"])
        return SessionPower(kw: kw, samples: samples, elapsed: ms.flatMap { CpNumberLimits.sessionLength($0 / 1000) },
                            energyKwh: number(status["energy_kwh"]).flatMap(CpNumberLimits.reading))
    }

    /// A finite JSON number, or a decimal string; never a boolean.
    static func number(_ value: Any?) -> Double? {
        if let text = value as? String { return Double(text).flatMap { $0.isFinite ? $0 : nil } }
        guard let number = value as? NSNumber, APIInput.jsonBoolean(number) == nil, number.doubleValue.isFinite else {
            return nil
        }
        return number.doubleValue
    }
}

/// The rules on a session's power (plan rules 1 and 7).
enum PowerRules {
    /// Slowdown: from at least `slowFrom` kW to at most `slowTo` kW, held `slowFor`, within the
    /// session's first `slowWithin`.
    static let slowFrom = 5.5
    static let slowTo = 4.0
    static let slowFor: TimeInterval = 3 * 60
    static let slowWithin: TimeInterval = 3 * 3600
    /// Measured shared: `measuredRange` kW held `measuredFor`, within the first `measuredWithin`.
    static let measuredRange = 2.5...4.0
    static let measuredFor: TimeInterval = 10 * 60
    static let measuredWithin: TimeInterval = 60 * 60
    /// The move-by alert, this long before the site's limit.
    static let moveByLead: TimeInterval = 15 * 60
    /// QA-107: this near the limit it is told even when power.json could not be saved.
    static let moveByLastChance: TimeInterval = 5 * 60
    /// The most samples kept for one session.
    static let maxSamples = 600

    /// The moment the session slowed down and the power then, or nil.
    static func slowdown(_ samples: [PowerSample], start: Date) -> PowerSample? {
        let window = samples.filter { $0.at >= start && $0.at <= start + slowWithin }
        var sawHigh = false
        var runStart: Date?
        for sample in window {
            // F-66: 0 kW is not drawing, never slowed (#279 review: "Charging slowed to 0 kW").
            if sample.kw <= slowTo, tenths(sample.kw) > 0 {
                guard sawHigh else { continue }
                let begun = runStart ?? sample.at
                runStart = begun
                if sample.at.timeIntervalSince(begun) >= slowFor { return PowerSample(at: sample.at, kw: tenths(sample.kw)) }
            } else {
                runStart = nil
                if sample.kw >= slowFrom { sawHigh = true }
            }
        }
        return nil
    }

    /// The power of a run in `measuredRange` held `measuredFor` within the first hour (its mean),
    /// or nil.
    static func measured(_ samples: [PowerSample], start: Date) -> Double? {
        let window = samples.filter { $0.at >= start && $0.at <= start + measuredWithin }
        var run: [PowerSample] = []
        for sample in window {
            guard measuredRange.contains(sample.kw) else {
                run = []
                continue
            }
            run.append(sample)
            if let first = run.first, sample.at.timeIntervalSince(first.at) >= measuredFor {
                return tenths(run.map(\.kw).reduce(0, +) / Double(run.count))
            }
        }
        return nil
    }

    /// `samples` merged into `kept`: by time, one per second, the newest `maxSamples`.
    static func merged(_ kept: [PowerSample], _ samples: [PowerSample]) -> [PowerSample] {
        var byTime: [Int64: PowerSample] = [:]
        for sample in kept + samples { byTime[Int64(sample.at.timeIntervalSince1970.rounded())] = sample }
        return Array(byTime.values.sorted { $0.at < $1.at }.suffix(maxSamples))
    }

    /// F-66's way back (#279 review): a session not drawing power is drawing again only once the
    /// read's own power has been above 0 this long, so a car topping up for a few minutes while it
    /// holds the charger never flaps the card, the Live Activity or the widget.
    static let drawingAgainFor: TimeInterval = CP_DRAWING_AGAIN_SECONDS

    /// F-66: when the session stopped drawing, while it has drawn 0 kW (as shown, to a tenth) for
    /// `CP_NOT_DRAWING_SECONDS` by `now` (the read's time: ChargePoint may answer the same detail
    /// read after read), after energy was delivered (a drawing sample, or energy added). Else nil.
    /// `was`: the stop already followed; it stands until the power has been above 0 for
    /// `drawingAgainFor` (a reply with no power changes nothing).
    static func notDrawingSince(_ samples: [PowerSample], kw: Double?, energyKwh: Double?, at now: Date,
                                was: Date? = nil) -> Date? {
        if let was {
            guard let kw, tenths(kw) > 0 else { return was }
            // Drawing since the first sample after the last one at 0 kW.
            let lastStopped = samples.lastIndex { tenths($0.kw) == 0 }
            let from = lastStopped.map { $0 + 1 < samples.count ? samples[$0 + 1].at : now } ?? samples.first?.at ?? now
            return now.timeIntervalSince(from) >= drawingAgainFor ? nil : was
        }
        guard let kw, tenths(kw) == 0, let last = samples.last, tenths(last.kw) == 0 else { return nil }
        let lastDrawing = samples.lastIndex { tenths($0.kw) > 0 }
        guard lastDrawing != nil || (energyKwh ?? 0) > 0 else { return nil }
        let since = lastDrawing.map { samples[$0 + 1].at } ?? samples[0].at
        return now.timeIntervalSince(since) >= CP_NOT_DRAWING_SECONDS ? since : nil
    }

    static func tenths(_ kw: Double) -> Double { (kw * 10).rounded() / 10 }
}

/// A session's measurement of a charger, kept by the account that made it (measured-chargers.json).
struct MeasuredChargers: Codable, Sendable, Equatable {
    var version = 1
    var byCharger: [String: MeasuredShared] = [:]
}

/// What a restart must not lose of the live session (power.json, in the account's folder): what
/// was told, so no alert is told twice, and what the told lines were drawn from.
struct PowerKept: Codable, Sendable, Equatable {
    var version = 1
    let sessionId: Int64
    let deviceId: Int64?
    let startedAt: Date?
    let otherInUse: Bool?
    let siteMaxCharging: Int?
    let slowed: PowerSample?
    let slowTold: Bool
    let moveByTold: Bool
    let measuredDone: Bool
    /// F-66b (0.3.41): the session's one not-drawing alert was told. Absent in a 0.3.40 file.
    var notDrawingTold: Bool?

    func told(_ alert: ChargingAlert) -> Bool {
        switch alert {
        case .moveBy: moveByTold
        case .notDrawing: notDrawingTold == true
        }
    }
}

/// The charging alerts that wait for power.json (`AccountRuntime.keepTold`); its words in the log.
enum ChargingAlert: String, Sendable {
    case moveBy = "move by"
    case notDrawing = "not drawing"
}

/// The live session's power as the brain follows it. Its series is memory only (a restart reads
/// it again from the session detail's own `update_data`); what was told is kept (`PowerKept`).
struct PowerTrack: Sendable, Equatable {
    var sessionId: Int64?
    /// The charger, from the reading's identity.
    var deviceId: Int64?
    var startedAt: Date?
    var kw: Double?
    var samples: [PowerSample] = []
    /// When and at what power the session slowed down.
    var slowed: PowerSample?
    var slowTold = false
    /// Session start + the site's longest charge; nil when the limit is not known.
    var moveBy: Date?
    var moveByTold = false
    /// The measurement was made (or ruled out) for this session.
    var measuredDone = false
    /// The other port of the charger, as the offer's detail named it: true in use, false free.
    var otherInUse: Bool?
    /// The session detail last folded in (the same one is not folded twice).
    var lastBody: String?
    /// The site's longest charge when this session began (kept with it).
    var siteMaxCharging: Int?
    /// The energy the last detail said the session added.
    var energyKwh: Double?
    /// F-66: since when the session has drawn no power (`PowerRules.notDrawingSince`), as of its
    /// last read. Memory only: a restart reads the series again.
    var notDrawingSince: Date?
    /// F-66b: the session's one not-drawing alert was told (kept, so a restart never tells it twice).
    var notDrawingTold = false
    /// The alerts said to be held for a save in this session (QA-107). Memory only.
    var heldTold: Set<ChargingAlert> = []

    mutating func setTold(_ alert: ChargingAlert, _ told: Bool) {
        switch alert {
        case .moveBy: moveByTold = told
        case .notDrawing: notDrawingTold = told
        }
    }

    /// F-66b: when the not-drawing state, earned `CP_NOT_DRAWING_SECONDS` after the stop, has held
    /// `CP_NOT_DRAWING_ALERT_SECONDS`; nil while drawing, or once told.
    var notDrawingAlertAt: Date? {
        guard !notDrawingTold, let since = notDrawingSince else { return nil }
        return since + CP_NOT_DRAWING_SECONDS + CP_NOT_DRAWING_ALERT_SECONDS
    }

    init(sessionId: Int64? = nil, deviceId: Int64? = nil, otherInUse: Bool? = nil, siteMaxCharging: Int? = nil) {
        self.sessionId = sessionId
        self.deviceId = deviceId
        self.otherInUse = otherInUse
        self.siteMaxCharging = siteMaxCharging
    }

    init(kept: PowerKept) {
        self.init(sessionId: kept.sessionId, deviceId: kept.deviceId, otherInUse: kept.otherInUse,
                  siteMaxCharging: kept.siteMaxCharging)
        startedAt = kept.startedAt
        slowed = kept.slowed
        slowTold = kept.slowTold
        moveByTold = kept.moveByTold
        measuredDone = kept.measuredDone
        notDrawingTold = kept.notDrawingTold ?? false
        if let start = kept.startedAt, let limit = kept.siteMaxCharging { moveBy = start + TimeInterval(limit) }
    }

    /// What is kept of it; nil with no session.
    var kept: PowerKept? {
        sessionId.map {
            PowerKept(sessionId: $0, deviceId: deviceId, startedAt: startedAt, otherInUse: otherInUse,
                      siteMaxCharging: siteMaxCharging, slowed: slowed, slowTold: slowTold, moveByTold: moveByTold,
                      measuredDone: measuredDone, notDrawingTold: notDrawingTold ? true : nil)
        }
    }

    var moveByAlertAt: Date? { moveBy.map { $0 - PowerRules.moveByLead } }

    /// Slowed and still at most `PowerRules.slowTo`, but drawing: the card's slowed line. 0 kW is
    /// never slowed (F-66 ruling): a stop reads "Charging · 0 kW" until it is not drawing.
    var showsSlowed: Bool {
        guard slowed != nil, let kw, PowerRules.tenths(kw) > 0 else { return false }
        return kw <= PowerRules.slowTo
    }
}
