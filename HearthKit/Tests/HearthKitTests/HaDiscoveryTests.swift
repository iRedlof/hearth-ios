import Foundation
import Testing
@testable import HearthKit

@Suite("Home Assistant on this Wi-Fi: Android's FoundHa")
struct HaDiscoveryTests {
    private let both = FoundHa(name: "Our Home", externalUrl: "https://home.example.com",
                               internalUrl: "http://192.168.1.20:8123")

    @Test("TXT record → name, version and addresses; blanks are absent, trailing slashes go")
    func fromTxt() {
        let ha = FoundHa.fromTxt(serviceName: "Home", txt: [
            "location_name": "Our Home", "version": "2026.12.1",
            "external_url": "https://home.example.com/", "internal_url": "http://192.168.1.20:8123",
            "base_url": "  ", "uuid": "abc",
        ])
        #expect(ha == FoundHa(name: "Our Home", version: "2026.12.1", externalUrl: "https://home.example.com",
                              internalUrl: "http://192.168.1.20:8123", baseUrl: nil))
    }

    @Test("untrusted addresses: too long, user:pass@, no host, unparseable or another scheme are dropped")
    func untrustedAddresses() {
        func parsed(_ url: String) -> String? {
            FoundHa.fromTxt(serviceName: "Home", txt: ["external_url": url]).externalUrl
        }
        #expect(parsed("https://home.example.com:8123/") == "https://home.example.com:8123")
        #expect(parsed("http://192.168.1.20:8123") == "http://192.168.1.20:8123")
        #expect(parsed("https://" + String(repeating: "a", count: 490) + ".com") == nil)   // > 500
        #expect(parsed("https://admin:secret@home.example.com") == nil)
        #expect(parsed("https://user@home.example.com") == nil)
        #expect(parsed("https://") == nil)
        #expect(parsed("home.example.com") == nil)          // no scheme, no host
        #expect(parsed("javascript://home.example.com") == nil)
        #expect(parsed("ftp://home.example.com") == nil)
        #expect(parsed("https://home example.com") == nil)
        #expect(parsed("https://home.example.com/\u{0}x") == nil)
        let all = FoundHa.fromTxt(serviceName: "Home", txt: ["internal_url": "file:///etc", "base_url": "https://u:p@b.com"])
        #expect(all.internalUrl == nil && all.baseUrl == nil)
        #expect(uniqueFoundHa([all]).isEmpty)   // nothing usable announced: not listed
    }

    @Test("untrusted names: control characters stripped, cut to 60, blank falls back")
    func untrustedNames() {
        let long = String(repeating: "Lake House ", count: 10)
        let cut = FoundHa.fromTxt(serviceName: "Home", txt: ["location_name": long]).name
        #expect(cut.count <= FoundHa.maxNameLength + 1)
        #expect(cut.hasSuffix("…"))
        #expect(FoundHa.fromTxt(serviceName: "Home", txt: ["location_name": "Our\u{7}\u{1B}[31m Home\n"]).name
                == "Our[31m Home")
        #expect(FoundHa.fromTxt(serviceName: "Home", txt: ["location_name": "\u{0}\u{1}"]).name == "Home")
        #expect(FoundHa.fromTxt(serviceName: "\u{0}", txt: [:]).name == "Home Assistant")
    }

    @Test("no location_name: the Bonjour service name")
    func serviceNameFallback() {
        #expect(FoundHa.fromTxt(serviceName: "Home", txt: ["location_name": ""]).name == "Home")
        #expect(FoundHa.fromTxt(serviceName: "Home", txt: [:]).name == "Home")
    }

    @Test("bestUrl: an https address only (external, base, then internal); http is never offered")
    func bestUrl() {
        #expect(both.bestUrl == "https://home.example.com")
        #expect(FoundHa(name: "a", internalUrl: "https://ha.lan", baseUrl: "http://b:8123").bestUrl == "https://ha.lan")
        #expect(FoundHa(name: "a", externalUrl: "http://x", internalUrl: "http://i", baseUrl: "https://b").bestUrl
                == "https://b")
        #expect(FoundHa(name: "a", internalUrl: "http://i:8123", baseUrl: "http://b:8123").bestUrl == nil)
        #expect(FoundHa(name: "a", externalUrl: "http://x").fillAddress == nil)
        #expect(FoundHa(name: "a").bestUrl == nil)
    }

    @Test("home Wi-Fi only: found, but only http addresses, so nothing to fill and it says why")
    func homeWifiOnly() {
        let local = FoundHa(name: "Cabin", internalUrl: "http://cabin.local:8123")
        #expect(local.homeWifiOnly)
        #expect(local.fillAddress == nil)
        #expect(local.choices.isEmpty)
        #expect(!both.homeWifiOnly)
        #expect(!FoundHa(name: "a").homeWifiOnly)
        #expect(haDiscoveryFill(found: [local], typed: "") == nil)
        #expect(HaDiscoveryText.homeWifiOnly("Cabin") == "Cabin has only a home Wi-Fi address")
        #expect(HaDiscoveryText.homeWifiOnlyDetail.contains("https"))
    }

    @Test("choices: https addresses only, Works anywhere first, each once")
    func choices() {
        #expect(both.choices == [HaAddressChoice(label: "Works anywhere", address: "https://home.example.com")])
        #expect(FoundHa(name: "a", externalUrl: "https://e", internalUrl: "https://ha.lan").choices == [
            HaAddressChoice(label: "Works anywhere", address: "https://e"),
            HaAddressChoice(label: "Home Wi-Fi only", address: "https://ha.lan"),
        ])
        // base equal to external: once
        #expect(FoundHa(name: "a", externalUrl: "https://e", baseUrl: "https://e").choices.map(\.address) == ["https://e"])
        #expect(FoundHa(name: "a", internalUrl: "http://i").choices.isEmpty)
        #expect(FoundHa(name: "a").choices.isEmpty)
    }

    @Test("dedupe: the same server on two interfaces is one; one with no address is dropped")
    func dedupe() {
        // A home-Wi-Fi-only server is kept, so the screen can say why it can't be used.
        let cabin = FoundHa(name: "Cabin", internalUrl: "http://cabin.local:8123")
        let empty = FoundHa(name: "Nothing")
        let upper = FoundHa(name: "Our Home", externalUrl: "HTTPS://HOME.EXAMPLE.COM")
        #expect(uniqueFoundHa([both, empty, cabin, both, upper, cabin]) == [both, cabin])
        #expect(uniqueFoundHa([]).isEmpty)
    }

    @Test("fill: only one server and nothing typed")
    func fill() {
        let cabin = FoundHa(name: "Cabin", internalUrl: "http://cabin.local:8123")
        #expect(haDiscoveryFill(found: [both], typed: "") == "https://home.example.com")
        #expect(haDiscoveryFill(found: [both], typed: "  ") == "https://home.example.com")
        #expect(haDiscoveryFill(found: [both], typed: "https://mine") == nil)
        // the home-Wi-Fi-only cabin can't be signed in to, so the one usable server still fills
        #expect(haDiscoveryFill(found: [both, cabin], typed: "") == "https://home.example.com")
        #expect(haDiscoveryFill(found: [both, FoundHa(name: "Lake", internalUrl: "https://lake")], typed: "") == nil)
        #expect(haDiscoveryFill(found: [], typed: "") == nil)
    }

    @Test("timing: stop at 5 s, or 1.5 s in once something answered")
    func timing() {
        #expect(!HaDiscoveryTiming.shouldStop(elapsed: 1, foundCount: 0))
        #expect(!HaDiscoveryTiming.shouldStop(elapsed: 1, foundCount: 1))
        #expect(HaDiscoveryTiming.shouldStop(elapsed: 1.5, foundCount: 1))
        #expect(!HaDiscoveryTiming.shouldStop(elapsed: 4.9, foundCount: 0))
        #expect(HaDiscoveryTiming.shouldStop(elapsed: 5, foundCount: 0))
        #expect(HaDiscoveryTiming.outcome([]) == .none)
        #expect(HaDiscoveryTiming.outcome([both]) == .found([both]))
    }

    @Test("words: one by name, several by count, hosts without scheme")
    func words() {
        let cabin = FoundHa(name: "Cabin", internalUrl: "http://cabin.local:8123")
        #expect(HaDiscoveryText.found([both]) == "Found Our Home")
        let lake = FoundHa(name: "Lake", internalUrl: "https://lake.example.net")
        #expect(HaDiscoveryText.found([both, lake]) == "Found 2 Home Assistants · tap yours to sign in")
        // a home-Wi-Fi-only one isn't counted as a choice
        #expect(HaDiscoveryText.found([both, cabin]) == "Found Our Home")
        #expect(HaDiscoveryText.deniedDetail.contains("Local Network → Hearth"))
        #expect(haAddressHost("https://home.example.com/") == "home.example.com")
        #expect(haAddressHost("http://192.168.1.20:8123") == "192.168.1.20:8123")
    }
}
