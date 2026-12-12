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
struct PowerSample: Sendable, Equatable {
    let at: Date
    let kw: Double
}

/// The parts of a session detail (`charging_status`) the power rules read: the power now, the
/// session's own power series (`update_data[]`), how long it has run, and its charger.
struct SessionPower: Sendable, Equatable {
    let kw: Double?
    let samples: [PowerSample]
    let elapsed: TimeInterval?

    /// `readAt`: when the reply was read (its `power_kw` is the power then).
    static func from(_ body: String, readAt: Date) -> SessionPower {
        // `try?`: a body that is not JSON has no power (the phone view maps it, and says so).
        guard let root = try? JSONSerialization.jsonObject(with: Data(body.utf8)) as? [String: Any] else {
            return SessionPower(kw: nil, samples: [], elapsed: nil)
        }
        let status = root["charging_status"] as? [String: Any] ?? root
        let kw = number(status["power_kw"])
        var samples = (status["update_data"] as? [Any] ?? []).compactMap { item -> PowerSample? in
            guard let entry = item as? [String: Any], let power = number(entry["power_kw"]),
                  let stamp = number(entry["timestamp"]) else { return nil }
            // Epoch milliseconds, or seconds.
            let seconds = stamp > 1e11 ? stamp / 1000 : stamp
            return PowerSample(at: Date(timeIntervalSince1970: seconds), kw: power)
        }
        if let kw { samples.append(PowerSample(at: readAt, kw: kw)) }
        let ms = number(status["session_time"]) ?? number(status["charging_time"])
        return SessionPower(kw: kw, samples: samples, elapsed: ms.map { $0 / 1000 })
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
    /// The most samples kept for one session.
    static let maxSamples = 600

    /// The moment the session slowed down and the power then, or nil.
    static func slowdown(_ samples: [PowerSample], start: Date) -> PowerSample? {
        let window = samples.filter { $0.at >= start && $0.at <= start + slowWithin }
        var sawHigh = false
        var runStart: Date?
        for sample in window {
            if sample.kw <= slowTo {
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

    static func tenths(_ kw: Double) -> Double { (kw * 10).rounded() / 10 }
}

/// The live session's power as the brain follows it (memory only: a restart starts it again
/// from the session detail's own series).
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

    var moveByAlertAt: Date? { moveBy.map { $0 - PowerRules.moveByLead } }

    /// Slowed and still at most `PowerRules.slowTo`: the card's slowed line.
    var showsSlowed: Bool {
        guard slowed != nil, let kw else { return false }
        return kw <= PowerRules.slowTo
    }
}
