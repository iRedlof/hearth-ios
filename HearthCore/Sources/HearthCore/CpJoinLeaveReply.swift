import Foundation

// What a join's or a leave's 2xx reply means (QA-68), one rule for the iPhone's own ChargePoint path
// and the brain. ChargePoint's real replies are a 200 with an EMPTY body (seen live 2026-12-19).

/// The reply to one join or leave that answered 2xx (rulings F-87, F-87a; a deny-list, since
/// ChargePoint's real reply has no body that could prove it):
/// - DataDome's challenge (`cpBodyIsDataDomeChallenge`) is no proof the action wasn't applied:
///   delivery unknown, settled by the re-read (on the brain, the caller records the block and the gate holds);
/// - an explicit failure is delivery unknown: `success` a JSON false, or a meaningful `error` /
///   `error_message` (`meaningful`), in the top-level object or any object one level down.
///   Where `success` is a JSON true, that object's error keys are ignored entirely. Arrays are
///   ignored at every level (no shape ChargePoint is known to send nests a verdict in one);
/// - a body that is not JSON (and not the challenge: HTML and the like) is delivery unknown;
/// - anything else, `{}` and `{"success": true}` included, or no body at all, is CONFIRMED.
public func cpJoinLeaveReply(_ body: Data?) -> CpActionReply {
    guard let body, !body.isEmpty else { return .confirmed }
    if cpBodyIsDataDomeChallenge(body) { return .uncertain(CP_ACTION_UNCERTAIN) }
    // `try?`: a body that is not JSON is delivery unknown.
    guard let parsed = try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed]) else {
        return .uncertain(CP_ACTION_UNCERTAIN)
    }
    guard let root = parsed as? [String: Any] else { return .confirmed }
    if jsonBool(root["success"]) == true { return .confirmed }
    let failed = replyFailed(root) || root.values.contains { ($0 as? [String: Any]).map(replyFailed) ?? false }
    return failed ? .uncertain(CP_ACTION_UNCERTAIN) : .confirmed
}

/// One object says it failed: `success` false, or a meaningful error key, unless `success` is true.
private func replyFailed(_ object: [String: Any]) -> Bool {
    switch jsonBool(object["success"]) {
    case true?: return false
    case false?: return true
    case nil: return meaningful(object["error"]) || meaningful(object["error_message"])
    }
}

/// An error value that says something (F-87a): a non-empty string, a non-empty object, true, or
/// a non-zero number. null, "", false, 0, {} and arrays say nothing.
private func meaningful(_ value: Any?) -> Bool {
    switch value {
    case let text as String: return !text.isEmpty
    case let object as [String: Any]: return !object.isEmpty
    case let number as NSNumber: return number.isJSONBoolean ? number.boolValue : number.doubleValue != 0
    default: return false
    }
}

/// A JSON `true`/`false` (never a number or a string); nil for anything else.
private func jsonBool(_ value: Any?) -> Bool? {
    guard let number = value as? NSNumber, number.isJSONBoolean else { return nil }
    return number.boolValue
}

/// Whether a 2xx body IS DataDome's challenge (QA-60 review), the one strict matcher the gate, the
/// charging detail and the public map share. A 2xx is a challenge only when:
/// - it parses as a JSON object whose top-level `url` is on a captcha-delivery.com host (the JSON
///   challenge), and has none of ChargePoint's payload keys (`cpPayloadKeys`); or
/// - it is not JSON and carries the captcha-delivery.com script or iframe.
/// A body that merely names DataDome (a station called "DataDome Plaza") never is: a 2xx tripping
/// the gate holds every account for 10 min or more.
public func cpBodyIsDataDomeChallenge(_ data: Data) -> Bool {
    // `try?`: a body that is not JSON is checked for the page's script or iframe below.
    if let parsed = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) {
        guard let root = parsed as? [String: Any], cpPayloadKeys.isDisjoint(with: root.keys),
              let url = root["url"] as? String, let host = URL(string: url)?.host?.lowercased() else { return false }
        return host == "captcha-delivery.com" || host.hasSuffix(".captcha-delivery.com")
    }
    let page = String(decoding: data, as: UTF8.self)
    return page.range(of: cpChallengeTag, options: [.regularExpression, .caseInsensitive]) != nil
}

/// The top-level keys of the ChargePoint replies the brain reads: a body with any of them is a
/// payload, never a challenge.
private let cpPayloadKeys: Set<String> = ["charging_status", "user_status", "station_list", "map_data", "user",
                                  "positionInline", "inline", "waitlist", "station"]

/// DataDome's page: a script or iframe whose `src` is on a captcha-delivery.com host.
private let cpChallengeTag = #"<(script|iframe)\b[^>]*\bsrc\s*=\s*["']?(https?:)?//([a-z0-9-]+\.)*captcha-delivery\.com[/"'\s>]"#
