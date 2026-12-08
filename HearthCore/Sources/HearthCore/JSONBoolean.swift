import Foundation

extension NSNumber {
    /// Whether this `JSONSerialization` value is a JSON `true`/`false` rather than a number.
    /// Darwin keeps the exact CoreFoundation check. swift-corelibs-foundation (Linux) exposes no
    /// CoreFoundation API; its boolean NSNumbers report the `c` (char) type encoding, which a
    /// JSON number (decoded as Int, Int64 or Double) never does.
    var isJSONBoolean: Bool {
        #if canImport(Darwin)
        CFGetTypeID(self) == CFBooleanGetTypeID()
        #else
        String(cString: objCType) == "c"
        #endif
    }
}
