import Foundation
import HearthCore

// QA-68: a join's or a leave's 2xx reply on the brain: the shared verdict, and its shape for the log.
enum CpJoinLeaveReply {
    /// The rule the iPhone shares (`cpJoinLeaveReply`, HearthCore).
    static func verdict(_ body: Data?) -> CpActionReply { cpJoinLeaveReply(body) }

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
