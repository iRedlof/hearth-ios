import Foundation
import HearthCore

// QA-68: what a join's or a leave's 2xx reply means. `cpClassifyActionReply` (shared with the
// iPhone) takes any 2xx for these, so DataDome's challenge sent with 200, an explicit failure or an
// HTML page read as success. The brain applies this rule on top (the iPhone's own path is
// unchanged until the real success body is confirmed).
enum CpJoinLeaveReply {
    /// The reply to one join or leave that answered 2xx (ruling F-87, a deny-list: no real
    /// ChargePoint body has been captured, so nothing that might be its success is turned away):
    /// - DataDome's challenge (`cpBodyIsDataDomeChallenge`) was not acted on: NOT SENT;
    /// - an explicit failure (`success` a JSON false, or an `error` / `error_message` key at the
    ///   top level or one level down) is delivery unknown, settled by the action's re-read;
    /// - a body that is not JSON (and not the challenge: HTML and the like) is delivery unknown;
    /// - anything else, `{}` and `{"success": true}` included, or no body at all, is CONFIRMED,
    ///   as before. Each reply's `shape` is logged, so the first real ones can tighten this.
    static func verdict(_ body: Data?) -> CpActionReply {
        guard let body, !body.isEmpty else { return .confirmed }
        if cpBodyIsDataDomeChallenge(body) { return .refused(CP_ACTION_NOT_SENT) }
        // `try?`: a body that is not JSON is delivery unknown.
        guard let parsed = try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed]) else {
            return .uncertain(CP_ACTION_UNCERTAIN)
        }
        guard let object = parsed as? [String: Any] else { return .confirmed }
        let failed = explicitFalse(object["success"]) || hasError(object)
            || object.values.contains { ($0 as? [String: Any]).map(hasError) ?? false }
        return failed ? .uncertain(CP_ACTION_UNCERTAIN) : .confirmed
    }

    private static func hasError(_ object: [String: Any]) -> Bool {
        object["error"] != nil || object["error_message"] != nil
    }

    /// A JSON `false` (never a number 0 or a string).
    private static func explicitFalse(_ value: Any?) -> Bool {
        guard let number = value as? NSNumber, isBoolean(number) else { return false }
        return !number.boolValue
    }

    /// A reply's shape for the log: its keys (one level down too) and their JSON types, never a
    /// value; a key that is not a short name is written `<key>`.
    static func shape(_ body: Data) -> String {
        // `try?`: a body that is not JSON is said so.
        guard let parsed = try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed]) else {
            return body.isEmpty ? "empty" : "not JSON"
        }
        guard let root = parsed as? [String: Any] else { return "JSON \(typeName(parsed)), not an object" }
        var paths: [String] = []
        for key in root.keys.sorted() {
            paths.append("\(safe(key)):\(typeName(root[key]))")
            if let child = root[key] as? [String: Any] {
                for inner in child.keys.sorted() { paths.append("\(safe(key)).\(safe(inner)):\(typeName(child[inner]))") }
            }
        }
        return "keys: " + (paths.isEmpty ? "none" : paths.prefix(20).joined(separator: " "))
    }

    private static func safe(_ key: String) -> String {
        key.range(of: #"^[A-Za-z_][A-Za-z0-9_-]{0,30}$"#, options: .regularExpression) != nil ? key : "<key>"
    }

    /// A JSON `true`/`false` rather than a number (as HearthCore's `isJSONBoolean`).
    private static func isBoolean(_ number: NSNumber) -> Bool {
        #if canImport(Darwin)
        CFGetTypeID(number) == CFBooleanGetTypeID()
        #else
        String(cString: number.objCType) == "c"
        #endif
    }

    private static func typeName(_ value: Any?) -> String {
        switch value {
        case nil, is NSNull: return "null"
        case let number as NSNumber: return isBoolean(number) ? "boolean" : "number"
        case is String: return "string"
        case is [Any]: return "array"
        case is [String: Any]: return "object"
        default: return "other"
        }
    }
}
