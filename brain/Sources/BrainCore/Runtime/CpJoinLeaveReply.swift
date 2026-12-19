import Foundation
import HearthCore

// QA-68: what a join's or a leave's 2xx reply means. `cpClassifyActionReply` (shared with the
// iPhone) takes any 2xx for these, so DataDome's challenge sent with 200, an error body or an HTML
// page read as success. The brain applies this stricter rule on top (the iPhone's own path is
// unchanged until the real success body is confirmed).
enum CpJoinLeaveReply {
    /// The reply to one join or leave that answered 2xx:
    /// - `{"success": true}` (a JSON boolean, no error key) confirms. That is cp-fake's model; no
    ///   real ChargePoint body has been captured (Android and the daemon read the status only), so
    ///   every reply's `shape` is logged to confirm it;
    /// - DataDome's challenge (`cpBodyIsDataDomeChallenge`) was not acted on: not sent;
    /// - anything else is delivery unknown, never a refusal: the action's re-read settles it.
    static func verdict(_ body: Data?) -> CpActionReply {
        guard let body else { return .uncertain(CP_ACTION_UNCERTAIN) }
        if cpBodyIsDataDomeChallenge(body) { return .refused(CP_ACTION_NOT_SENT) }
        // `try?`: a body that is not a JSON object is not the success shape.
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              errorKeys.isDisjoint(with: object.keys),
              (try? JSONDecoder().decode(Success.self, from: body))?.success == true else {
            return .uncertain(CP_ACTION_UNCERTAIN)
        }
        return .confirmed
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

    private struct Success: Decodable { let success: Bool }
    private static let errorKeys: Set<String> = ["error", "error_message", "errorId", "errorMessage", "errors"]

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
