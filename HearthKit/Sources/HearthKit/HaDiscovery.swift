import Foundation

/// One address a found Home Assistant offers, with Android's label for it ("Works anywhere" or
/// "Home Wi-Fi only").
public struct HaAddressChoice: Equatable, Sendable, Identifiable {
    public let label: String
    public let address: String
    public var id: String { address }

    public init(label: String, address: String) {
        self.label = label
        self.address = address
    }

    /// The address without its scheme, as it reads under a choice ("home.example.com").
    public var host: String { haAddressHost(address) }
}

/// A Home Assistant found on this Wi-Fi (Android's `FoundHa`), from the TXT record of its
/// `_home-assistant._tcp` announcement.
public struct FoundHa: Equatable, Sendable, Identifiable {
    public static let worksAnywhere = "Works anywhere"
    public static let homeWifiOnly = "Home Wi-Fi only"

    public let name: String
    public let version: String?
    public let externalUrl: String?
    public let internalUrl: String?
    public let baseUrl: String?

    public init(name: String, version: String? = nil, externalUrl: String? = nil,
                internalUrl: String? = nil, baseUrl: String? = nil) {
        self.name = name
        self.version = version
        self.externalUrl = externalUrl
        self.internalUrl = internalUrl
        self.baseUrl = baseUrl
    }

    public var id: String { (fillAddress ?? anyAddress)?.lowercased() ?? name }

    /// The longest address a TXT record may announce; anything longer is dropped.
    public static let maxAddressLength = 500
    /// The longest name shown for a server; a longer one is cut.
    public static let maxNameLength = 60

    /// From HA's zeroconf TXT record (location_name, version, external_url, internal_url, base_url).
    /// Anyone on the Wi-Fi can announce one, so every value is untrusted: an address is kept only
    /// when it is a short http(s) URL with a host and no user:password@; a name loses control
    /// characters and is cut to `maxNameLength`. Blank values count as absent; addresses lose
    /// their trailing slash.
    public static func fromTxt(serviceName: String, txt: [String: String]) -> FoundHa {
        func value(_ key: String) -> String? {
            let text = txt[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text.isEmpty ? nil : text
        }
        let name = value("location_name").flatMap(safeName) ?? safeName(serviceName) ?? "Home Assistant"
        return FoundHa(name: name,
                       version: value("version").flatMap(safeName),
                       externalUrl: value("external_url").flatMap(safeAddress),
                       internalUrl: value("internal_url").flatMap(safeAddress),
                       baseUrl: value("base_url").flatMap(safeAddress))
    }

    /// An announced address worth offering, or nil.
    static func safeAddress(_ raw: String) -> String? {
        guard raw.count <= maxAddressLength, !raw.contains(where: { $0.isWhitespace }),
              raw.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
              let parts = URLComponents(string: raw),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil else { return nil }
        return raw.trimmedTrailingSlash
    }

    /// An announced name without control characters, cut to `maxNameLength`; nil when nothing is left.
    static func safeName(_ raw: String) -> String? {
        let scalars = raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        let text = String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        return text.count > maxNameLength
            ? String(text.prefix(maxNameLength)).trimmingCharacters(in: .whitespaces) + "…" : text
    }

    /// The address Hearth signs in with: an https one (external, base, then internal), else none.
    /// Sign-in and every widget read go over https only, so an http (home Wi-Fi) address is never
    /// offered: the password and the session would cross the Wi-Fi unprotected.
    public var bestUrl: String? {
        [externalUrl, baseUrl, internalUrl].compactMap { $0 }.first(where: haIsSecureAddress)
    }

    /// The https addresses to offer, each once: the one that works anywhere first, then a home one.
    public var choices: [HaAddressChoice] {
        var anywhere: [String] = []
        for url in [externalUrl, baseUrl].compactMap({ $0 }) where url != internalUrl && !anywhere.contains(url) {
            anywhere.append(url)
        }
        let home = internalUrl.map { [HaAddressChoice(label: Self.homeWifiOnly, address: $0)] } ?? []
        return (anywhere.map { HaAddressChoice(label: Self.worksAnywhere, address: $0) } + home)
            .filter { haIsSecureAddress($0.address) }
    }

    /// What goes in the address field: the https address to sign in with, if it has one.
    public var fillAddress: String? { bestUrl }

    /// Found, but it only announced http addresses: Hearth can't sign in to it until it has an
    /// https one (Home Assistant Cloud or its own), so the screen says that instead of offering it.
    public var homeWifiOnly: Bool { bestUrl == nil && anyAddress != nil }

    /// Any address it announced, secure or not (to tell two servers apart).
    var anyAddress: String? { externalUrl ?? baseUrl ?? internalUrl }
}

/// An https address (the only kind Hearth signs in with).
public func haIsSecureAddress(_ address: String) -> Bool {
    address.lowercased().hasPrefix("https://")
}

/// The found servers worth showing, each once: one with no address can't be used, and the same
/// server answers once per network interface (Wi-Fi, IPv4 and IPv6).
public func uniqueFoundHa(_ found: [FoundHa]) -> [FoundHa] {
    var seen = Set<String>()
    return found.filter { $0.anyAddress != nil && seen.insert($0.id).inserted }
}

/// The address to fill in by itself: only when exactly one server with an https address was found
/// and nothing is typed.
public func haDiscoveryFill(found: [FoundHa], typed: String) -> String? {
    let usable = found.compactMap(\.fillAddress)
    guard usable.count == 1, typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return usable[0]
}

/// Where a Wi-Fi search for Home Assistant is.
public enum HaDiscoveryPhase: Equatable, Sendable {
    case idle
    case searching
    case found([FoundHa])
    case none
    case denied
}

/// How long a search listens: Android's rule, a home server answers almost at once.
public enum HaDiscoveryTiming {
    /// Nothing heard by then: say so and leave the address to type.
    public static let timeoutSeconds: Double = 5
    /// Once something answered, a moment more for any other server, then stop.
    public static let settleSeconds: Double = 1.5
    public static let pollSeconds: Double = 0.3

    public static func shouldStop(elapsed: Double, foundCount: Int) -> Bool {
        elapsed >= timeoutSeconds || (foundCount > 0 && elapsed >= settleSeconds)
    }

    /// The phase a search ends in, with what it heard.
    public static func outcome(_ found: [FoundHa]) -> HaDiscoveryPhase {
        found.isEmpty ? .none : .found(found)
    }
}

/// The Wi-Fi search's words (Android's where it has them).
public enum HaDiscoveryText {
    public static let searching = "Looking for Home Assistant on your Wi-Fi…"
    public static let notFound = "Not found on this Wi-Fi"
    public static let notFoundDetail = "Type the address, or try again on your home Wi-Fi."
    public static let denied = "Hearth isn't allowed to look on this Wi-Fi"
    public static let deniedDetail = "To allow it: Settings → Privacy & Security → Local Network → Hearth. You can still type the address."
    public static let searchAgain = "Search again"
    public static let searchWifi = "Search my Wi-Fi"

    public static func found(_ found: [FoundHa]) -> String {
        let usable = found.filter { !$0.homeWifiOnly }
        if usable.count > 1 { return "Found \(usable.count) Home Assistants · tap yours to sign in" }
        return "Found \(usable.first?.name ?? found.first?.name ?? "Home Assistant")"
    }

    /// A server that announced only http (home Wi-Fi) addresses.
    public static func homeWifiOnly(_ name: String) -> String { "\(name) has only a home Wi-Fi address" }
    public static let homeWifiOnlyDetail = "Hearth signs in over https only, so your password is never sent "
        + "unprotected. Type its https address: Home Assistant shows it under Settings → System → Network."
}

/// An address without its scheme or trailing slash ("home.example.com:8123").
public func haAddressHost(_ address: String) -> String {
    var text = address.trimmedTrailingSlash
    for scheme in ["https://", "http://"] where text.lowercased().hasPrefix(scheme) {
        text.removeFirst(scheme.count)
    }
    return text
}
