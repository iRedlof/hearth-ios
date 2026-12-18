import Foundation
import Hummingbird

// The push routes' bodies (Phase 3b): the phone's registration and the owner's APNs key. As with
// every body, nothing a caller sends is logged or echoed: each refusal names the rule only.
extension APIInput {
    static let registrationKeys: Set<String> = ["deviceId", "environment", "scope", "alertToken",
                                                "pushToStartToken", "activityTokens", "activityStartedAt",
                                                "widgetToken", "clearTokens"]
    /// `clearTokens` (0.3.30): the token fields this registration clears on purpose. A field left
    /// out or null keeps the stored token (QA-47); only a field named here is cleared.
    /// The most names a `clearTokens` list may hold (duplicates included).
    static let maxClearTokenNames = 16
    static let clearableTokens: [String: PushTokenField] = ["alertToken": .alert, "pushToStartToken": .pushToStart,
                                                            "widgetToken": .widget, "activityTokens": .activities]
    /// The longest scope taken (the phone's Home Assistant account scope is a UUID).
    static let scopeLength = 1...128
    /// An APNs token in hex: device tokens are 64 characters today, Live Activity tokens longer;
    /// Apple asks servers not to fix a length, so any even length in this range is taken.
    static let tokenLength = 64...400
    static let maxActivityTokens = 4
    /// How far after the brain's now an activity's start is taken (`activityStartedAt`): a phone
    /// clock hours ahead must not pin the Live Activity's brain times hours ahead, across a restart
    /// too (`RunRecord.liveStampedAt`).
    static let activityStartLead: TimeInterval = 60

    /// `POST /v1/push/register`: the phone's push state, at `now`, and how it merges with what is
    /// kept (`PushRegistrationMerge`).
    static func pushRegistration(from request: Request, at now: Date)
        async -> Result<(PushDevice, PushRegistrationMerge), InputRefusal> {
        let object: [String: Any]
        switch await jsonObject(request) {
        case .failure(let refused): return .failure(refused)
        case .success(let value): object = value
        }
        guard Set(object.keys).isSubset(of: registrationKeys) else {
            return .failure(.bad("Unknown key in the registration"))
        }
        guard let deviceId = installId(object["deviceId"]) else { return .failure(.bad("deviceId must be a UUID")) }
        guard let environment = (object["environment"] as? String).flatMap(PushEnvironment.init(rawValue:)) else {
            return .failure(.bad("environment must be sandbox or production"))
        }
        guard let scope = object["scope"] as? String, scopeLength.contains(scope.unicodeScalars.count),
              scope.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) }) else {
            return .failure(.bad("scope must be 1 to 128 printable characters"))
        }
        let alert = optionalToken(object["alertToken"], rule: "alertToken must be a hex push token or null")
        let start = optionalToken(object["pushToStartToken"], rule: "pushToStartToken must be a hex push token or null")
        // Since 0.3.2: the WidgetKit push token (iOS 26). A brain before it refuses the key, so the
        // phone sends it only when the snapshot's `capabilities.widgetPush` says it is taken.
        let widget = optionalToken(object["widgetToken"], rule: "widgetToken must be a hex push token or null")
        if let problem = alert.problem ?? start.problem ?? widget.problem { return .failure(.bad(problem)) }
        guard let activities = activityTokens(object["activityTokens"]) else {
            return .failure(.bad("activityTokens must be a list of at most \(maxActivityTokens) hex push tokens"))
        }
        guard let started = activityStartedAt(object["activityStartedAt"]) else {
            return .failure(.bad("activityStartedAt must be seconds since 1970 or null"))
        }
        guard let clears = clearTokens(object["clearTokens"]) else {
            return .failure(.bad("clearTokens must be a list of token field names"))
        }
        // A field both sent and named to clear says two things: refused (naming a field twice is fine).
        let sent: [(PushTokenField, Bool)] = [(.alert, alert.value != nil), (.pushToStart, start.value != nil),
                                              (.widget, widget.value != nil), (.activities, !activities.isEmpty)]
        if let both = sent.first(where: { $0.1 && clears.contains($0.0) }) {
            return .failure(.bad("clearTokens names \(both.0.wireName), which this registration also sends"))
        }
        // `activityTokens` null is "sent, none" (as before 0.3.30); only a left-out key keeps the list.
        let merge = PushRegistrationMerge(clears: clears, activitiesGiven: object["activityTokens"] != nil)
        return .success((PushDevice(deviceId: deviceId, environment: environment, scope: scope, alertToken: alert.value,
                                   pushToStartToken: start.value, activityTokens: activities,
                                   widgetToken: widget.value, registeredAt: now,
                                   activityStartedAt: activities.isEmpty ? nil
                                       : started.map { min($0, now + activityStartLead) }), merge))
    }

    /// `PUT /v1/push/key`: `{keyId, teamId, key}`, the key being the .p8 file's text.
    static func pushKey(from request: Request) async -> Result<ApnsKey, InputRefusal> {
        let object: [String: Any]
        switch await jsonObject(request) {
        case .failure(let refused): return .failure(refused)
        case .success(let value): object = value
        }
        guard let keyId = object["keyId"] as? String, let teamId = object["teamId"] as? String,
              let pem = object["key"] as? String else {
            return .failure(.bad("keyId, teamId and key are required"))
        }
        do {
            return .success(try ApnsKey.validated(keyId: keyId, teamId: teamId, pem: pem))
        } catch {
            return .failure(.bad(error.description))
        }
    }

    /// A phone's install id: a UUID in any case, kept in lowercase.
    static func installId(_ raw: Any?) -> String? {
        (raw as? String).flatMap(UUID.init(uuidString:))?.uuidString.lowercased()
    }

    /// A token in hex, kept in lowercase; nil when it is not one.
    static func token(_ raw: Any?) -> String? {
        guard let text = raw as? String, tokenLength.contains(text.count), text.count.isMultiple(of: 2),
              text.unicodeScalars.allSatisfy({ CharacterSet(charactersIn: "0123456789abcdefABCDEF").contains($0) })
        else { return nil }
        return text.lowercased()
    }

    /// Left out or null: no token. Anything else must be one, else `rule` is the problem.
    private static func optionalToken(_ raw: Any?, rule: String) -> Field<String> {
        guard let raw, !(raw is NSNull) else { return (nil, nil) }
        return token(raw).map { ($0, nil) } ?? (nil, rule)
    }

    /// Left out or null: none (`.some(nil)`); a time in 2001…2100 in seconds since 1970; else nil.
    private static func activityStartedAt(_ raw: Any?) -> Date?? {
        guard let raw, !(raw is NSNull) else { return .some(nil) }
        guard !(raw is Bool), let seconds = (raw as? NSNumber)?.doubleValue, seconds.isFinite,
              (978_307_200...4_102_444_800).contains(seconds) else { return nil }
        return .some(Date(timeIntervalSince1970: seconds))
    }

    /// Left out or null: none; else a list of known field names.
    private static func clearTokens(_ raw: Any?) -> Set<PushTokenField>? {
        guard let raw, !(raw is NSNull) else { return [] }
        guard let names = raw as? [String], names.count <= maxClearTokenNames else { return nil }
        let fields = names.compactMap { clearableTokens[$0] }
        return fields.count == names.count ? Set(fields) : nil
    }

    private static func activityTokens(_ raw: Any?) -> [String]? {
        guard let raw, !(raw is NSNull) else { return [] }
        guard let list = raw as? [Any], list.count <= maxActivityTokens else { return nil }
        let tokens = list.compactMap(token)
        guard tokens.count == list.count else { return nil }
        return tokens.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }
}
