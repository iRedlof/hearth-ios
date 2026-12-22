import Foundation

// `POST /v1/command`'s optional fields: `minutes` (snooze) and `target` (what the owner was
// shown). Like every body, nothing a caller sends is logged or echoed: each refusal names the
// rule only.
extension APIInput {
    static let minutesRule = "minutes must be 10, 15, 30 or 60"
    static let minutesOnlySnooze = "minutes is only for snooze"
    static let targetRule = "target must name a waitlist phase, and stationIds (at most "
        + "\(CommandTarget.maxStations) whole numbers), deviceId (a whole number or null) or both; "
        + "port and startMs are whole numbers or null"
    static let targetOnlyOffers = "target is only for accept, snooze, rejoin, still, done and leave"
    /// An offer command with no target (since 0.2.6; every client sends one).
    static let targetRequired = "Refresh and try again — this command must name the offer you saw"
    static let stopTargetRule = "stop needs target {sessionId}: the charging session it stops"

    /// `stop`'s target, kept apart from an offer's: exactly `{"sessionId": n}`, n a positive whole
    /// number (the snapshot's `stopTarget`). Missing, null or anything else is the rule.
    static func stopTarget(_ raw: Any?) -> Field<StopTarget> {
        guard let object = raw as? [String: Any], Set(object.keys) == ["sessionId"],
              let raw = object["sessionId"], let id = positiveId(raw) else { return (nil, stopTargetRule) }
        return (StopTarget(sessionId: id), nil)
    }
    static let targetKeys: Set<String> = ["phase", "stationIds", "deviceId", "port", "startMs"]
    /// A ChargePoint waitlist phase: capitals and underscores (`ACCEPT_PENDING`).
    nonisolated(unsafe) static let phaseShape = #/[A-Z][A-Z_]{0,39}/#

    typealias Field<Value> = (value: Value?, problem: String?)

    /// Snooze needs one of `BrainCommand.snoozeMinutes`; any other command names none.
    static func commandMinutes(_ raw: Any?, kind: BrainCommandKind) -> Field<Int> {
        guard kind == .snooze else { return raw == nil ? (nil, nil) : (nil, minutesOnlySnooze) }
        guard let raw, let minutes = wholeNumber(raw).flatMap(Int.init(exactly:)),
              BrainCommand.snoozeMinutes.contains(minutes) else { return (nil, minutesRule) }
        return (minutes, nil)
    }

    /// Required for `BrainCommandKind.targeted` (absent or null is `targetRequired`), taken for a leave
    /// (QA-183), and refused for any other. Inside it, `stationIds` left out or null is not checked (the snapshot writes null when
    /// there are too many to name). `deviceId`, `port` and `startMs` left out are not checked; null
    /// means the offer names none, and ChargePoint must still name none (the iPhone's
    /// `sameTargetKey`).
    static func commandTarget(_ raw: Any?, kind: BrainCommandKind) -> Field<CommandTarget> {
        let targeted = BrainCommandKind.targeted.contains(kind)
        guard let raw, !(raw is NSNull) else { return (nil, targeted ? targetRequired : nil) }
        guard targeted || kind == .leave else { return (nil, targetOnlyOffers) }
        guard let object = raw as? [String: Any], Set(object.keys).isSubset(of: targetKeys),
              let phase = object["phase"] as? String, phase.wholeMatch(of: phaseShape) != nil else {
            return (nil, targetRule)
        }
        let rawIds = object["stationIds"].flatMap { $0 is NSNull ? nil : $0 }
        guard rawIds != nil || object["deviceId"] != nil else { return (nil, targetRule) }
        var stationIds: [Int64]?
        if let rawIds {
            guard let list = rawIds as? [Any], list.count <= CommandTarget.maxStations else { return (nil, targetRule) }
            let ids = list.compactMap(positiveId)
            guard ids.count == list.count else { return (nil, targetRule) }
            stationIds = ids
        }
        guard let deviceId = part(object["deviceId"], positiveId),
              let port = part(object["port"], { positiveId($0).flatMap { Int(exactly: $0) } }),
              let startMs = part(object["startMs"], positiveId) else { return (nil, targetRule) }
        return (CommandTarget(phase: phase, stationIds: stationIds, deviceId: deviceId, port: port,
                              startMs: startMs), nil)
    }

    /// The sending phone's install id: left out (an older phone, or the dashboard) is none; only
    /// the iPhone names one.
    static func commandDeviceId(_ raw: Any?, source: BrainRequestSource?) -> Field<String> {
        guard let raw, !(raw is NSNull) else { return (nil, nil) }
        guard source == .iphone else { return (nil, "deviceId is only for source iphone") }
        return installId(raw).map { ($0, nil) } ?? (nil, "deviceId must be a UUID")
    }

    /// One nullable part: left out is unchecked, null is absent; nil when the value is not valid.
    private static func part<Value>(_ raw: Any?, _ read: (Any) -> Value?) -> TargetPart<Value>? {
        guard let raw else { return .unchecked }
        if raw is NSNull { return .absent }
        return read(raw).map(TargetPart.value)
    }

    private static func positiveId(_ raw: Any) -> Int64? {
        guard let value = wholeNumber(raw), value > 0 else { return nil }
        return value
    }

    /// A JSON number with no fraction, never a boolean or a string, within ±2^53 (where a double
    /// is exact on every platform's parser).
    static func wholeNumber(_ raw: Any) -> Int64? {
        guard jsonBoolean(raw) == nil, let number = raw as? NSNumber else { return nil }
        let double = number.doubleValue
        guard double.isFinite, double == double.rounded(), abs(double) <= 9_007_199_254_740_992 else { return nil }
        return Int64(exactly: double)
    }
}
