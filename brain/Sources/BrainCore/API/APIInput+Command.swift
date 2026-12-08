import Foundation

// `POST /v1/command`'s optional fields: `minutes` (snooze) and `target` (what the owner was
// shown). Like every body, nothing a caller sends is logged or echoed: each refusal names the
// rule only.
extension APIInput {
    static let minutesRule = "minutes must be 15, 30 or 60"
    static let minutesOnlySnooze = "minutes is only for snooze"
    static let targetRule = "target must name a waitlist phase, and stationIds (at most "
        + "\(CommandTarget.maxStations) whole numbers), deviceId (a whole number) or both"
    static let targetOnlyOffers = "target is only for accept, snooze, rejoin, still and done"
    static let targetKeys: Set<String> = ["phase", "stationIds", "deviceId"]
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

    /// Absent or null: no target (an older client). Otherwise only for `BrainCommandKind.targeted`.
    /// A null `stationIds` or `deviceId` is the same as leaving it out (the snapshot's `target`
    /// writes its unknown parts as null).
    static func commandTarget(_ raw: Any?, kind: BrainCommandKind) -> Field<CommandTarget> {
        guard let raw, !(raw is NSNull) else { return (nil, nil) }
        guard BrainCommandKind.targeted.contains(kind) else { return (nil, targetOnlyOffers) }
        guard let given = raw as? [String: Any], Set(given.keys).isSubset(of: targetKeys) else {
            return (nil, targetRule)
        }
        let object = given.filter { !($0.value is NSNull) }
        guard let phase = object["phase"] as? String, phase.wholeMatch(of: phaseShape) != nil,
              object["stationIds"] != nil || object["deviceId"] != nil else { return (nil, targetRule) }
        var stationIds: [Int64]?
        if let rawIds = object["stationIds"] {
            guard let list = rawIds as? [Any], list.count <= CommandTarget.maxStations else { return (nil, targetRule) }
            let ids = list.compactMap(positiveId)
            guard ids.count == list.count else { return (nil, targetRule) }
            stationIds = ids
        }
        var deviceId: Int64?
        if let rawDevice = object["deviceId"] {
            guard let id = positiveId(rawDevice) else { return (nil, targetRule) }
            deviceId = id
        }
        return (CommandTarget(phase: phase, stationIds: stationIds, deviceId: deviceId), nil)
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
