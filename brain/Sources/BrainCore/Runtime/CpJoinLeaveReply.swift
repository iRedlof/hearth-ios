import Foundation
import HearthCore

// QA-68: what a join's or a leave's 2xx reply means. `cpClassifyActionReply` (shared with the
// iPhone) takes any 2xx for these, so DataDome's challenge sent with 200, an explicit failure or an
// HTML page read as success. The brain applies this rule on top (the iPhone's own path is
// unchanged until the real success body is confirmed).
enum CpJoinLeaveReply {
    /// The reply to one join or leave that answered 2xx (rulings F-87, F-87a; a deny-list: no real
    /// ChargePoint body has been captured, so nothing that might be its success is turned away):
    /// - DataDome's challenge (`cpBodyIsDataDomeChallenge`) is no proof the action wasn't applied:
    ///   delivery unknown, settled by the re-read (the caller records the block and the gate holds);
    /// - an explicit failure is delivery unknown: `success` a JSON false, or a meaningful `error` /
    ///   `error_message` (`meaningful`), in the top-level object or any object one level down.
    ///   Where `success` is a JSON true, that object's error keys are ignored entirely. Arrays are
    ///   ignored at every level (no shape ChargePoint is known to send nests a verdict in one);
    /// - a body that is not JSON (and not the challenge: HTML and the like) is delivery unknown;
    /// - anything else, `{}` and `{"success": true}` included, or no body at all, is CONFIRMED.
    static func verdict(_ body: Data?) -> CpActionReply {
        guard let body, !body.isEmpty else { return .confirmed }
        if cpBodyIsDataDomeChallenge(body) { return .uncertain(CP_ACTION_UNCERTAIN) }
        // `try?`: a body that is not JSON is delivery unknown.
        guard let parsed = try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed]) else {
            return .uncertain(CP_ACTION_UNCERTAIN)
        }
        guard let root = parsed as? [String: Any] else { return .confirmed }
        if jsonBool(root["success"]) == true { return .confirmed }
        let failed = failure(root) || root.values.contains { ($0 as? [String: Any]).map(failure) ?? false }
        return failed ? .uncertain(CP_ACTION_UNCERTAIN) : .confirmed
    }

    /// One object says it failed: `success` false, or a meaningful error key, unless `success` is true.
    private static func failure(_ object: [String: Any]) -> Bool {
        switch jsonBool(object["success"]) {
        case true?: return false
        case false?: return true
        case nil: return meaningful(object["error"]) || meaningful(object["error_message"])
        }
    }

    /// An error value that says something (F-87a): a non-empty string, a non-empty object, true, or
    /// a non-zero number. null, "", false, 0, {} and arrays say nothing.
    private static func meaningful(_ value: Any?) -> Bool {
        switch value {
        case let text as String: return !text.isEmpty
        case let object as [String: Any]: return !object.isEmpty
        case let number as NSNumber: return isBoolean(number) ? number.boolValue : number.doubleValue != 0
        default: return false
        }
    }

    /// A JSON `true`/`false` (never a number or a string); nil for anything else.
    private static func jsonBool(_ value: Any?) -> Bool? {
        guard let number = value as? NSNumber, isBoolean(number) else { return nil }
        return number.boolValue
    }

    /// A reply's shape for the log: the known key names only (`loggedKeys`, one level down too)
    /// and their JSON types, never a value; every other key is counted as `other×N`, so no ID-like
    /// key name can reach the log. At most `shapeEntries` entries.
    static func shape(_ body: Data) -> String {
        // `try?`: a body that is not JSON is said so.
        guard let parsed = try? JSONSerialization.jsonObject(with: body, options: [.fragmentsAllowed]) else {
            return body.isEmpty ? "empty" : "not JSON"
        }
        guard let root = parsed as? [String: Any] else { return "JSON \(typeName(parsed)), not an object" }
        var paths: [String] = []
        var others = 0
        for key in root.keys.sorted() {
            guard loggedKeys.contains(key) else { others += 1; continue }
            paths.append("\(key):\(typeName(root[key]))")
            guard let child = root[key] as? [String: Any] else { continue }
            for inner in child.keys.sorted() {
                if loggedKeys.contains(inner) { paths.append("\(key).\(inner):\(typeName(child[inner]))") } else { others += 1 }
            }
        }
        others += max(0, paths.count - shapeEntries)
        let listed = paths.prefix(shapeEntries).joined(separator: " ")
        let rest = others > 0 ? " other×\(others)" : ""
        return "keys: " + (listed.isEmpty ? "none" : listed) + rest
    }

    /// The key names a shape may name: the verdict's own and the usual envelope words.
    static let loggedKeys: Set<String> = ["success", "error", "error_message", "errorId", "errorMessage",
                                          "message", "status", "result", "response", "data", "code", "ok"]
    static let shapeEntries = 20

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
