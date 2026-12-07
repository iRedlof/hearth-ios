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

    public var id: String { fillAddress?.lowercased() ?? name }

    /// From HA's zeroconf TXT record (location_name, version, external_url, internal_url, base_url).
    /// Blank values count as absent; addresses lose their trailing slash.
    public static func fromTxt(serviceName: String, txt: [String: String]) -> FoundHa {
        func value(_ key: String) -> String? {
            let text = txt[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text.isEmpty ? nil : text
        }
        return FoundHa(name: value("location_name") ?? serviceName,
                       version: value("version"),
                       externalUrl: value("external_url")?.trimmedTrailingSlash,
                       internalUrl: value("internal_url")?.trimmedTrailingSlash,
                       baseUrl: value("base_url")?.trimmedTrailingSlash)
    }

    /// The address to use: one that also works away from home (https), if HA has one; else its
    /// internal, then base URL. Android's rule, in Android's order.
    public var bestUrl: String? {
        [externalUrl, baseUrl, internalUrl].compactMap { $0 }.first { $0.lowercased().hasPrefix("https://") }
            ?? internalUrl ?? baseUrl
    }

    /// The addresses to offer, each once: the one that works anywhere first, then the home-only one.
    public var choices: [HaAddressChoice] {
        var anywhere: [String] = []
        for url in [externalUrl, baseUrl].compactMap({ $0 }) where url != internalUrl && !anywhere.contains(url) {
            anywhere.append(url)
        }
        return anywhere.map { HaAddressChoice(label: Self.worksAnywhere, address: $0) }
            + (internalUrl.map { [HaAddressChoice(label: Self.homeWifiOnly, address: $0)] } ?? [])
    }

    /// What goes in the address field: the best URL, or (only an http external one) the first choice.
    public var fillAddress: String? { bestUrl ?? choices.first?.address }
}

/// The found servers worth showing, each once: one with no address can't be used, and the same
/// server answers once per network interface (Wi-Fi, IPv4 and IPv6).
public func uniqueFoundHa(_ found: [FoundHa]) -> [FoundHa] {
    var seen = Set<String>()
    return found.filter { !$0.choices.isEmpty && seen.insert($0.id).inserted }
}

/// The address to fill in by itself: only when exactly one server was found and nothing is typed.
public func haDiscoveryFill(found: [FoundHa], typed: String) -> String? {
    guard found.count == 1, typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
    return found[0].fillAddress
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
        found.count == 1 ? "Found \(found[0].name)" : "Found \(found.count) Home Assistants · pick yours"
    }
}

/// An address without its scheme or trailing slash ("home.example.com:8123").
public func haAddressHost(_ address: String) -> String {
    var text = address.trimmedTrailingSlash
    for scheme in ["https://", "http://"] where text.lowercased().hasPrefix(scheme) {
        text.removeFirst(scheme.count)
    }
    return text
}
