import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The ChargePoint cookies the brain carries between calls. Sign-in sets `coulomb_sess` (Max-Age
/// 7200, rolled by every reply), `auth-session` (180 days) and `datadome` (1 year, the bot-check
/// clearance). Every other cookie is dropped. Values are secrets: `description`, `debugDescription`
/// and `dump` list cookie names only.
public struct CpCookieJar: Sendable, Codable, Equatable {
    /// Kept cookie names, in the order `header` sends them.
    public static let keptNames = ["coulomb_sess", "auth-session", "datadome"]

    public private(set) var cookies: [String: String]

    public init() { cookies = [:] }

    public init(from decoder: Decoder) throws {
        let stored = try decoder.container(keyedBy: CodingKeys.self).decode([String: String].self, forKey: .cookies)
        cookies = stored.filter { Self.keptNames.contains($0.key) && !$0.value.isEmpty }
    }

    /// Take the kept cookies from a reply's `Set-Cookie` header(s). The header name is matched
    /// case-insensitively (Linux Foundation capitalises it differently), and several cookies folded
    /// into one comma-joined value are all read. A kept cookie set to an empty value is removed.
    public mutating func absorb(_ r: HTTPURLResponse) {
        for header in Self.setCookieValues(r) {
            for (name, value) in Self.keptCookies(in: header) {
                if value.isEmpty { cookies[name] = nil } else { cookies[name] = value }
            }
        }
    }

    /// The `Cookie` request header for the kept cookies (empty when there are none). A value
    /// that is not a plain cookie value (`cpIsCookieValue`: a jar decoded from disk can carry
    /// `;`, `,`, CR or LF) is left out, so a stored value can never inject a cookie or a header.
    public var header: String {
        Self.keptNames.compactMap { name in
            cookies[name].flatMap { cpIsCookieValue($0) ? "\(name)=\($0)" : nil }
        }.joined(separator: "; ")
    }

    /// This jar with `kept` laid over it: kept names only; an empty value removes the cookie.
    public func merging(_ kept: [String: String]) -> CpCookieJar {
        var jar = self
        for (name, value) in kept where Self.keptNames.contains(name) {
            jar.cookies[name] = value.isEmpty ? nil : value
        }
        return jar
    }

    /// This jar without the cookie `name`.
    public func removing(_ name: String) -> CpCookieJar {
        var jar = self
        jar.cookies[name] = nil
        return jar
    }

    /// The value the reply leaves the kept cookie `name` with, as `absorb` reads it (the last one
    /// set; empty: removed); nil when the reply does not set it.
    static func lastSet(_ name: String, by r: HTTPURLResponse) -> String? {
        setCookieValues(r).flatMap { keptCookies(in: $0) }.last { $0.name == name }?.value
    }

    private static func setCookieValues(_ r: HTTPURLResponse) -> [String] {
        r.allHeaderFields.compactMap { key, value in
            guard let name = key as? String, name.lowercased() == "set-cookie" else { return nil }
            return value as? String
        }
    }

    /// Every kept `name=value` in a (possibly comma-folded) `Set-Cookie` value, in header order.
    /// A cookie name starts the header or follows the `,` that folds cookies together, so neither
    /// an attribute nor a cookie whose name merely ends in a kept name is mistaken for one.
    static func keptCookies(in header: String) -> [(name: String, value: String)] {
        var found: [(position: String.Index, name: String, value: String)] = []
        for name in keptNames {
            var search = header.startIndex..<header.endIndex
            while let match = header.range(of: "\(name)=", range: search) {
                search = match.upperBound..<header.endIndex
                guard startsCookie(header, at: match.lowerBound) else { continue }
                let raw = header[match.upperBound...].prefix { $0 != ";" && $0 != "," }
                let value = raw.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                found.append((match.lowerBound, name, value))
            }
        }
        return found.sorted { $0.position < $1.position }.map { ($0.name, $0.value) }
    }

    private static func startsCookie(_ header: String, at index: String.Index) -> Bool {
        var cursor = index
        while cursor > header.startIndex {
            cursor = header.index(before: cursor)
            let character = header[cursor]
            if character == "," { return true }
            if character != " " && character != "\t" { return false }
        }
        return true
    }
}

extension CpCookieJar: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private var redacted: String {
        "CpCookieJar(\(Self.keptNames.filter { cookies[$0] != nil }.joined(separator: ", ")))"
    }
    public var description: String { redacted }
    public var debugDescription: String { redacted }
    public var customMirror: Mirror {
        Mirror(self, children: ["names": Self.keptNames.filter { cookies[$0] != nil }], displayStyle: .struct)
    }
}
